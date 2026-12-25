import Foundation
import PeopleKit

/// Copies emails from mailboxes: who wrote to whom, when, and the text.
/// Attachments are never asked for.
public struct MailImporter: Sendable {
    /// More other recipients than this makes it an announcement, not contact.
    static let largeEmail = 6
    /// Emails from the last years come first, and then the older ones.
    static let recentYears = 4
    static let batchSize = 250
    /// An address you often send from is yours, even if it isn't the account's.
    static let ownAfterSending = 3

    let store: PeopleStore
    let secrets: any SecretStore
    let connect: @Sendable (MailServer) -> any MailTransport

    init(store: PeopleStore, secrets: any SecretStore, connect: @escaping @Sendable (MailServer) -> any MailTransport) throws {
        self.store = store
        self.secrets = secrets
        self.connect = connect
        // Says which emails go when an account is removed.
        try store.db.executeScript("""
        CREATE TABLE IF NOT EXISTS mail_items(account TEXT NOT NULL, item TEXT NOT NULL, PRIMARY KEY(account, item)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS mail_items_item ON mail_items(item);
        """)
    }

    #if canImport(Network)
    public init(store: PeopleStore, secrets: any SecretStore) throws {
        try self.init(store: store, secrets: secrets) { NetworkTransport($0) }
    }
    #endif

    // MARK: Accounts

    /// How far each folder has been read, and what was learned on the way.
    struct Progress: Codable, Equatable {
        struct Folder: Codable, Equatable {
            /// Changes when the server numbers its emails anew.
            var validity: Int
            var last: Int
            /// Emails from before `recentYears` are read from the highest
            /// number down. This is the lowest one so far, and 0 once all are
            /// in. Versions that left them out never set it.
            var older: Int?
            /// Emails that came in without their text get it from the highest
            /// number down, like the older ones. 0 once all have it. Versions
            /// that left out the text never set it.
            var text: Int?
        }
        var folders: [String: Folder] = [:]
        var sentFrom: [String: Int] = [:]
        var updatedAt: Date?
        /// Set once a password stops working. Trying again with the same one
        /// could lock the mailbox.
        var refusal: String?
    }

    private static func secret(_ account: MailAccount) -> String { "mail-\(account.id)" }
    private static func progressKey(_ account: MailAccount) -> String { "mail.progress.\(account.id)" }

    func progress(_ account: MailAccount) throws -> Progress { try store.setting(Self.progressKey(account)) ?? Progress() }
    private func save(_ progress: Progress, for account: MailAccount) throws { try store.setSetting(Self.progressKey(account), to: progress) }

    public func accounts() throws -> [MailAccount] { try store.setting("mail.accounts") ?? [] }
    public func summary(_ account: MailAccount) throws -> MailSummary {
        let progress = try progress(account)
        let (count, oldest) = try store.db.query("SELECT COUNT(*), MIN(i.at) FROM mail_items m JOIN items i ON i.id = m.item WHERE m.account = ?", [.text(account.id)]) {
            ($0.int(0), $0.optionalDouble(1))
        }.first ?? (0, nil)
        return MailSummary(count: count, oldest: oldest.map(Date.init(timeIntervalSince1970:)), updatedAt: progress.updatedAt, needsSignIn: progress.refusal != nil)
    }

    /// Checks the password with the server and keeps the account if it works.
    /// An account that is already there gets the new password.
    public func signIn(address: String, password: String, server: String, port: Int = 993, encryption: MailEncryption? = nil, username: String? = nil) async throws -> MailAccount {
        var refusal: any Error = MailError.unexpected
        for name in username.map({ [$0] }) ?? MailProvider.usernames(for: address, server: server) {
            let transport = connect(MailServer(host: server, port: port, encryption: encryption))
            let client = IMAPClient(transport)
            do {
                try await client.signIn(username: name, password: password)
                await client.signOut()
            } catch {
                client.hangUp()
                guard case MailError.signInRefused = error else { throw error }
                refusal = error
                continue
            }
            var all = try accounts()
            let known = all.firstIndex { $0.address.lowercased() == address.lowercased() && $0.server.lowercased() == server.lowercased() }
            let account = MailAccount(id: known.map { all[$0].id } ?? UUID().uuidString, address: address, server: server, port: port, username: name, encryption: encryption, certificate: transport.certificate)
            if let known { all[known] = account } else { all.append(account) }
            var progress = try progress(account)
            progress.refusal = nil
            try secrets.write(Self.secret(account), Data(password.utf8))
            try save(progress, for: account)
            try store.setSetting("mail.accounts", to: all)
            return account
        }
        throw refusal
    }

    /// Forgets the account and deletes the emails that came from it alone. The
    /// mailbox stays as it is.
    public func remove(_ account: MailAccount) throws {
        try secrets.remove(Self.secret(account))
        try store.db.transaction {
            let items = try store.db.query("""
            SELECT item FROM mail_items WHERE account = ?1 AND item NOT IN (SELECT item FROM mail_items WHERE account != ?1)
            """, [.text(account.id)]) { $0.string(0) }
            try store.history.delete(items)
            try store.db.execute("DELETE FROM mail_items WHERE account = ?", [.text(account.id)])
            try store.setSetting(Self.progressKey(account), to: nil as Progress?)
            try store.setSetting("mail.accounts", to: accounts().filter { $0.id != account.id })
        }
        store.didChange()
    }

    // MARK: Reading

    /// Reads what is new in a mailbox. `report` gets the number of new emails
    /// so far. Returns how many there were.
    @discardableResult
    public func update(_ account: MailAccount, now: Date = Date(), report: (@Sendable (Int) -> Void)? = nil) async throws -> Int {
        var progress = try progress(account)
        if let refusal = progress.refusal { throw MailError.signInRefused(refusal) }
        guard let password = try secrets.read(Self.secret(account)) else { throw MailError.signInRefused("") }
        let client = IMAPClient(connect(MailServer(host: account.server, port: account.port, encryption: account.encryption, certificate: account.certificate)))
        defer {
            client.hangUp()
            store.didChange()
        }
        do {
            try await client.signIn(username: account.username, password: String(decoding: password, as: UTF8.self))
        } catch let MailError.signInRefused(text) {
            progress.refusal = text
            try save(progress, for: account)
            throw MailError.signInRefused(text)
        }

        let start = Calendar.current.date(byAdding: .year, value: -Self.recentYears, to: now) ?? now
        let folders = Self.folders(toRead: try await client.folders(), hasLabels: await client.hasLabels)
        var added = 0, batches = 0

        /// Reads one batch. The folder's new position is saved with the emails,
        /// so stopping halfway neither skips nor repeats any.
        func read(_ batch: ArraySlice<Int>, of folder: MailFolder, isSent: Bool, isOlder: Bool, upTo position: Progress.Folder) async throws {
            try Task.checkCancellation()
            let (emails, names) = try emails(from: await client.headers(batch), isSent: isSent, account: account, progress: &progress)
            let texts = try await client.texts(emails.filter { try store.history.item($0.item.id)?.text == nil }.map(\.number))
            added += try store.db.transaction {
                try store.history.saveNames(names, replacing: !isOlder)
                let count = try save(emails, texts, account: account)
                progress.folders[folder.name] = position
                try save(progress, for: account)
                return count
            }
            report?(added)
            batches += 1
            if batches % 10 == 0 { store.didChange() }
        }

        /// Adds the text to emails that are here without it.
        func readTexts(_ batch: ArraySlice<Int>, of folder: MailFolder, upTo position: Progress.Folder) async throws {
            try Task.checkCancellation()
            let known = try await client.headers(batch).filter { header in
                try !header.isDraft && store.history.item(header.itemID).map { $0.text == nil } ?? false
            }
            let texts = try await client.texts(known.map(\.number))
            try store.db.transaction {
                for header in known {
                    // It may have been deleted in the meantime.
                    guard let text = texts[header.number], var item = try store.history.item(header.itemID) else { continue }
                    item.text = text
                    try store.history.save([item])
                }
                progress.folders[folder.name] = position
                try save(progress, for: account)
            }
            batches += 1
            if batches % 10 == 0 { store.didChange() }
        }

        for (folder, isSent) in folders {
            let opened: (validity: Int, next: Int?)
            // Shared folders can be listed and still be closed to you.
            do { opened = try await client.open(folder) } catch MailError.refused { continue }
            let known = progress.folders[folder.name].flatMap { $0.validity == opened.validity ? $0 : nil }
            if let known, let next = opened.next, next <= known.last + 1 { continue }
            // Asking for everything after the last one always includes the last one.
            let numbers = if let last = known?.last { try await client.search("UID \(last + 1):*").filter { $0 > last } } else { try await client.search("SINCE \(MailText.day(start))") }

            var position = known ?? .init(validity: opened.validity, last: 0, text: 0)
            for first in stride(from: 0, to: numbers.count, by: Self.batchSize) {
                let batch = numbers[first..<min(first + Self.batchSize, numbers.count)]
                position.last = batch[batch.endIndex - 1]
                try await read(batch, of: folder, isSent: isSent, isOlder: false, upTo: position)
            }
            // The first search left out older emails. Those have their own turn.
            if let next = opened.next { position.last = max(position.last, next - 1) }
            progress.folders[folder.name] = position
            try save(progress, for: account)
        }
        progress.updatedAt = now
        try save(progress, for: account)

        for (folder, isSent) in folders {
            guard var position = progress.folders[folder.name], position.older != 0 else { continue }
            do { guard try await client.open(folder).validity == position.validity else { continue } } catch MailError.refused { continue }
            var numbers = try await client.search("BEFORE \(MailText.day(start))")[...]
            if let older = position.older { numbers = numbers.prefix { $0 < older } }
            while !numbers.isEmpty {
                let batch = numbers.suffix(Self.batchSize)
                position.older = batch[batch.startIndex]
                try await read(batch, of: folder, isSent: isSent, isOlder: true, upTo: position)
                numbers = numbers.dropLast(batch.count)
            }
            position.older = 0
            progress.folders[folder.name] = position
            try save(progress, for: account)
        }

        for (folder, _) in folders {
            guard var position = progress.folders[folder.name], position.text != 0 else { continue }
            do { guard try await client.open(folder).validity == position.validity else { continue } } catch MailError.refused { continue }
            var numbers = position.last > 0 ? try await client.search("UID 1:\(position.last)")[...] : []
            if let text = position.text { numbers = numbers.prefix { $0 < text } }
            while !numbers.isEmpty {
                let batch = numbers.suffix(Self.batchSize)
                position.text = batch[batch.startIndex]
                try await readTexts(batch, of: folder, upTo: position)
                numbers = numbers.dropLast(batch.count)
            }
            position.text = 0
            progress.folders[folder.name] = position
            try save(progress, for: account)
        }
        await client.signOut()
        return added
    }

    private typealias Email = (number: Int, item: HistoryItem)

    /// The emails that are worth keeping, and the names in them.
    private func emails(from headers: [MailHeader], isSent: Bool, account: MailAccount, progress: inout Progress) throws -> ([Email], [Identity: String]) {
        if isSent {
            for sender in headers.compactMap(\.from) { progress.sentFrom[sender.identity.value, default: 0] += 1 }
        }
        var own = Self.own(account, progress)
        for other in try accounts() where other.id != account.id { own.formUnion(Self.own(other, try self.progress(other))) }
        let exclusions = try store.graph().exclusions
        var emails: [Email] = [], names: [Identity: String] = [:]
        for header in headers where !header.isDraft {
            let isOutgoing = isSent || header.isSent || header.from.map { own.contains($0.identity) } ?? false
            guard isOutgoing || !header.isAutomatic, let item = header.item(isOutgoing: isOutgoing, own: own), !store.isExcluded(item, by: exclusions) else { continue }
            // A copy of a sent email in another folder can look like it came
            // from someone else, if it was sent from another address.
            if !isOutgoing, try store.db.query("SELECT direction FROM items WHERE id = ?", [.text(item.id)], { $0.string(0) }).first == HistoryItem.Direction.outgoing.rawValue { continue }
            emails.append((header.number, item))
            for address in header.recipients + [header.from].compactMap({ $0 }) where item.participants.contains(address.identity) {
                if let name = address.name { names[address.identity] = name }
            }
        }
        return (emails, names)
    }

    private func save(_ emails: [Email], _ texts: [Int: String], account: MailAccount) throws -> Int {
        // Someone may have been excluded while the texts were read.
        let exclusions = try store.graph().exclusions
        let items = try emails.filter { !store.isExcluded($0.item, by: exclusions) }.map { number, item in
            var item = item
            item.text = try texts[number] ?? store.history.item(item.id)?.text
            return item
        }
        for item in items { try store.db.execute("INSERT OR IGNORE INTO mail_items(account, item) VALUES(?, ?)", [.text(account.id), .text(item.id)]) }
        return try store.history.save(items)
    }

    private static func own(_ account: MailAccount, _ progress: Progress) -> Set<Identity> {
        Set(([account.address] + progress.sentFrom.filter { $0.value >= ownAfterSending }.map(\.key)).map { Identity(.email, $0.lowercased()) })
    }

    // MARK: Folders

    private static let sentNames: Set = ["sent", "sent items", "sent messages", "sent mail", "gesendet", "gesendete objekte", "gesendete elemente", "envoyés", "messages envoyés"]
    private static let skippedNames: Set = [
        "drafts", "entwürfe", "brouillons", "outbox", "postausgang",
        "junk", "junk e-mail", "junk-e-mail", "junk email", "spam", "spamverdacht", "bulk mail", "indésirables",
        "trash", "bin", "deleted", "deleted items", "deleted messages", "papierkorb", "gelöscht", "gelöschte objekte", "gelöschte elemente", "corbeille",
    ]

    /// Every folder but drafts, spam and deleted emails. Sent ones come first,
    /// because they show which addresses are yours.
    static func folders(toRead all: [MailFolder], hasLabels: Bool) -> [(folder: MailFolder, isSent: Bool)] {
        func path(_ folder: MailFolder) -> [String] {
            let name = MailText.folderName(folder.name).lowercased()
            return folder.delimiter.map { name.components(separatedBy: $0) } ?? [name]
        }
        // Folders inside the trash are trash too.
        let closed = all.filter { !$0.flags.isDisjoint(with: ["\\junk", "\\trash", "\\drafts"]) }
        func isClosed(_ folder: MailFolder) -> Bool {
            closed.contains { $0.name == folder.name || $0.delimiter != nil && folder.name.hasPrefix($0.name + ($0.delimiter ?? "")) }
        }
        let open = all.filter {
            $0.flags.isDisjoint(with: ["\\noselect", "\\nonexistent"]) && skippedNames.isDisjoint(with: path($0)) && !isClosed($0)
        }
        let marked = open.contains { $0.flags.contains("\\sent") }
        func isSent(_ folder: MailFolder) -> Bool { marked ? folder.flags.contains("\\sent") : sentNames.contains(path(folder).last ?? "") }
        // Gmail has one folder with everything but spam and the trash, and says
        // there what was sent. Elsewhere such a folder can hold those too.
        if hasLabels, let everything = open.first(where: { $0.flags.contains("\\all") }) { return [(everything, false)] }
        return open.filter { $0.flags.isDisjoint(with: ["\\all", "\\flagged"]) }.map { (folder: $0, isSent: isSent($0)) }.sorted { $0.isSent && !$1.isSent }
    }
}
