import Foundation
import PeopleKit

/// Copies Signal messages and calls into the app: new ones from signal-cli, and
/// older ones from the file Signal Desktop can export. Both describe a message
/// by who sent it and when, and a call by its number, so one that comes from
/// both is kept once.
///
/// The released signal-cli passes on only the calls that people make to you.
/// Yours need the one that `Scripts/signal-cli/install.sh` builds, or an export.
/// Group calls are left out.
///
/// Disappearing and view-once messages are never saved.
public struct SignalImporter: Sendable {
    public struct HistoryReport: Sendable, Equatable {
        /// How many messages.
        public var added = 0
        public var calls = 0
        /// Messages and calls that were already here.
        public var known = 0
        /// Lines that couldn't be understood.
        public var unreadable = 0
        public init(added: Int = 0, calls: Int = 0, known: Int = 0, unreadable: Int = 0) {
            (self.added, self.calls, self.known, self.unreadable) = (added, calls, known, unreadable)
        }
    }

    /// What was learned about someone's account. People can hide their number, and it
    /// can turn up later.
    struct Known: Codable, Equatable {
        var number: String?
        var name: String?
    }

    /// Where an edit's own time leads, because the next edit may refer to it.
    struct Edit: Codable, Equatable {
        var item: String
        var at: Date
    }

    static let batchSize = 2000
    /// Signal accepts edits and deletions for two days at most.
    static let editsLast: TimeInterval = 4 * 86400

    let store: PeopleStore
    /// The folder signal-cli keeps its keys in.
    let dataFolder: URL
    let findTool: @Sendable () -> URL?

    init(store: PeopleStore, dataFolder: URL, findTool: @escaping @Sendable () -> URL?) {
        (self.store, self.dataFolder, self.findTool) = (store, dataFolder, findTool)
    }

    public func account() throws -> SignalAccount? { try store.setting("signal.account") }

    public func summary() throws -> SignalSummary {
        func count(_ channel: Channel) throws -> (Int, oldest: Double?) {
            try store.db.query("SELECT COUNT(*), MIN(at) FROM items WHERE channel = ?", [.text(channel.rawValue)]) { ($0.int(0), $0.optionalDouble(1)) }.first ?? (0, nil)
        }
        let messages = try count(.signal), calls = try count(.signalCall)
        let oldest = [messages.oldest, calls.oldest].compactMap { $0 }.min()
        return SignalSummary(count: messages.0, calls: calls.0, oldest: oldest.map(Date.init(timeIntervalSince1970:)), linkedAt: try store.setting("signal.linkedAt"),
                             updatedAt: try store.setting("signal.updatedAt"), unlinkedAt: try store.setting("signal.unlinkedAt"))
    }

    private func known() throws -> [String: Known] { try store.setting("signal.known") ?? [:] }

    // MARK: What both sources share

    enum Author: Equatable {
        case me
        case account(String)
        /// Only in old exports, from before accounts had identifiers.
        case number(String)

        fileprivate var key: String {
            switch self {
            case .me: "me"
            case let .account(id): id
            case let .number(number): number
            }
        }
    }

    static func id(_ author: Author, _ sentAt: Int) -> String { StableID.make("signal", author.key, "\(sentAt)") }
    static func date(_ milliseconds: Int) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }

    /// A call with one person. `startedAt` stands in for a number that is missing.
    private static func call(_ id: SignalCallID?, with author: Author, _ identity: Identity, _ direction: HistoryItem.Direction, startedAt: Int, missed: Bool) -> HistoryItem {
        let number = id.flatMap { $0.value == 0 ? nil : "\($0.value)" }
        return HistoryItem(id: number.map { StableID.make("signal call", $0) } ?? StableID.make("signal call", author.key, "\(startedAt)"),
                           channel: .signalCall, direction: direction, date: date(startedAt), participants: [identity], missed: missed)
    }

    /// Returns whether it's new. One that is here as missed may turn out to
    /// have been answered, but never the other way round.
    private func save(_ call: HistoryItem, excluding exclusions: Set<String>) throws -> Bool {
        if var old = try store.history.item(call.id) {
            if old.missed, !call.missed {
                old.missed = false
                try store.history.save([old])
            }
            return false
        }
        return try !store.isExcluded(call, by: exclusions) && store.history.save([call]) > 0
    }

    private static func identity(_ account: String?, number: String?, _ known: [String: Known]) -> Identity? {
        // The number is what Contacts has, so it goes first.
        if let number = number ?? account.flatMap({ known[$0]?.number }), let identity = Identity(number, region: "DE"), identity.kind == .phone { return identity }
        return account.map { Identity(.signal, $0) }
    }

    /// Signal leaves a placeholder where someone is mentioned.
    static func fill(_ text: String, mentions: [(start: Int, length: Int, name: String)]) -> String {
        let result = NSMutableString(string: text)
        for mention in mentions.sorted(by: { $0.start > $1.start }) where mention.start >= 0 && mention.length >= 0 && mention.start + mention.length <= result.length {
            result.replaceCharacters(in: NSRange(location: mention.start, length: mention.length), with: "@\(mention.name)")
        }
        return result as String
    }

    private static func trimmed(_ text: String?) -> String? {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// Remembers names and numbers. Once a number turns up for someone, their
    /// earlier messages move to it.
    private func learn(_ found: [String: Known], _ known: inout [String: Known]) throws {
        var names: [Identity: String] = [:]
        for (account, new) in found {
            let old = known[account]
            let merged = Known(number: new.number ?? old?.number, name: Self.trimmed(new.name) ?? old?.name)
            guard merged != old else { continue }
            known[account] = merged
            guard let identity = Self.identity(account, number: nil, known) else { continue }
            if let name = merged.name { names[identity] = name }
            if let old, old.number == nil, identity.kind == .phone { try store.replace(Identity(.signal, account), with: identity) }
        }
        try store.history.saveNames(names)
    }

    // MARK: Older messages

    /// Adds what an export has and the app doesn't. Can be repeated.
    @discardableResult
    public func importHistory(from export: SignalExportFolder, progress: (@Sendable (Int) -> Void)? = nil) throws -> HistoryReport {
        guard let file = try? FileHandle(forReadingFrom: export.messages) else { throw SignalError.notAnExport }
        defer {
            try? file.close()
            store.didChange()
        }
        var reader = ExportReader(known: try known(), groups: try store.setting("signal.groups") ?? [], me: try account()?.aci)
        var report = HistoryReport(), lines = LineSplitter(), isFirst = true
        let decoder = JSONDecoder()

        func read(_ line: Data) throws {
            let frame = try? decoder.decode(SignalFrame.self, from: line)
            if isFirst {
                guard frame?.version != nil else { throw SignalError.notAnExport }
                isFirst = false
            }
            if let frame { reader.add(frame) } else { report.unreadable += 1 }
            if reader.found.count >= Self.batchSize {
                try save(&reader, &report)
                progress?(report.added + report.calls)
            }
        }
        func readNext() throws -> Bool {
            guard let data = try file.read(upToCount: 1 << 20), !data.isEmpty else { return false }
            try lines.add(data, read)
            return true
        }
        #if canImport(ObjectiveC)
        while try autoreleasepool(invoking: readNext) {}
        #else
        while try readNext() {}
        #endif
        try lines.finish(read)
        guard !isFirst else { throw SignalError.notAnExport }
        try save(&reader, &report)
        return report
    }

    private func save(_ reader: inout ExportReader, _ report: inout HistoryReport) throws {
        try store.db.transaction {
            var known = try known()
            try learn(reader.learned, &known)
            try store.setSetting("signal.known", to: known)
            let exclusions = try store.graph().exclusions
            for found in reader.found {
                switch found {
                case let .deleted(id): try store.history.delete([id])
                case let .call(call):
                    if try save(call, excluding: exclusions) { report.calls += 1 } else if try store.history.item(call.id) != nil { report.known += 1 }
                case .message(var item, let chat, let wasEdited):
                    let old = try store.history.item(item.id)
                    // An export has no identifier for a group. One that isn't
                    // known goes by its first message, which stays the same.
                    if let chat { item.group = reader.name(chat, old?.group ?? "signal:\(item.id)") }
                    if var old {
                        report.known += 1
                        guard wasEdited, let text = item.text, text != old.text else { continue }
                        old.text = text
                        try store.history.save([old])
                    } else if !store.isExcluded(item, by: exclusions) {
                        report.added += try store.history.save([item])
                    }
                }
            }
        }
        reader.found = []
        reader.learned = [:]
    }

    /// Turns the lines of an export into items.
    private struct ExportReader {
        enum Found {
            /// `chat` is set in groups.
            case message(HistoryItem, chat: Int?, wasEdited: Bool)
            case call(HistoryItem)
            case deleted(String)
        }
        private enum Recipient {
            case person(Author, Identity)
            case group(title: String?, id: String?)
        }

        private var known: [String: Known]
        private let groups: [KnownGroup]
        private let me: String?
        private var recipients: [Int: Recipient] = [:]
        private var chats: [Int: Int] = [:]
        private var groupNames: [Int: String] = [:]
        var learned: [String: Known] = [:]
        var found: [Found] = []

        init(known: [String: Known], groups: [KnownGroup], me: String?) { (self.known, self.groups, self.me) = (known, groups, me) }

        mutating func name(_ chat: Int, _ fallback: String) -> String {
            if let name = groupNames[chat] { return name }
            groupNames[chat] = fallback
            return fallback
        }

        mutating func add(_ frame: SignalFrame) {
            if let recipient = frame.recipient { add(recipient) }
            if let chat = frame.chat {
                chats[chat.id.value] = chat.recipientId.value
                if case let .group(_, id?) = recipients[chat.recipientId.value] { groupNames[chat.id.value] = "signal:\(id)" }
            }
            if let item = frame.chatItem { add(item) }
        }

        private mutating func add(_ recipient: SignalFrame.Recipient) {
            if let contact = recipient.contact {
                let account = SignalFrame.account(contact.aci), number = contact.e164.map { "+\($0.value)" }
                if let account {
                    let new = Known(number: number ?? known[account]?.number, name: contact.displayName ?? known[account]?.name)
                    known[account] = new
                    learned[account] = new
                }
                guard let identity = SignalImporter.identity(account, number: number, known) else { return }
                recipients[recipient.id.value] = .person(account.map(Author.account) ?? .number(identity.value), identity)
            } else if let group = recipient.group {
                let title = SignalImporter.trimmed(group.snapshot?.title?.title)
                let members = Set((group.snapshot?.members ?? []).compactMap { SignalFrame.account($0.userId) })
                let sameTitle = groups.filter { $0.name == title && title != nil }
                let match = sameTitle.max { $0.members.intersection(members).count < $1.members.intersection(members).count }
                recipients[recipient.id.value] = .group(title: title, id: match?.id)
            }
        }

        private mutating func add(_ item: SignalFrame.Item) {
            if let call = item.updateMessage?.individualCall { return add(call, item) }
            // Exports leave disappearing messages out already. A text message
            // that Signal once handled on Android isn't Signal.
            guard item.expiresInMs?.value ?? 0 == 0, item.sms != true, item.incoming != nil || item.outgoing != nil,
                  let chat = chats[item.chatId.value], let recipient = recipients[chat], let latest = item.dateSent?.value else { return }
            let author: Author, sender: Identity?
            if item.outgoing != nil {
                (author, sender) = (.me, nil)
            } else if let id = item.authorId?.value, case let .person(who, identity) = recipients[id] {
                (author, sender) = (who, identity)
            } else { return }
            // An edited message still goes by when it was first sent.
            let sentAt = item.revisions?.first?.dateSent?.value ?? latest
            let id = SignalImporter.id(author, sentAt)
            if item.remoteDeletedMessage != nil || item.adminDeletedMessage != nil { return found.append(.deleted(id)) }
            guard let (text, title) = content(item) else { return }
            var result = HistoryItem(id: id, channel: .signal, direction: author == .me ? .outgoing : .incoming, date: SignalImporter.date(sentAt),
                                     participants: sender.map { [$0] } ?? [], title: title, text: text)
            switch recipient {
            case let .person(_, identity):
                result.participants = [identity]
                found.append(.message(result, chat: nil, wasEdited: item.revisions?.isEmpty == false))
            case let .group(title, _):
                result.title = title
                found.append(.message(result, chat: item.chatId.value, wasEdited: item.revisions?.isEmpty == false))
            }
        }

        private mutating func add(_ call: SignalFrame.Call, _ item: SignalFrame.Item) {
            guard item.expiresInMs?.value ?? 0 == 0, let chat = chats[item.chatId.value], case let .person(author, identity) = recipients[chat],
                  let startedAt = call.startedCallTimestamp?.value ?? item.dateSent?.value else { return }
            found.append(.call(SignalImporter.call(call.callId, with: author, identity, call.direction == "OUTGOING" ? .outgoing : .incoming,
                                                   startedAt: startedAt, missed: call.state.map { $0 != "ACCEPTED" } ?? false)))
        }

        private func content(_ item: SignalFrame.Item) -> (text: String?, title: String?)? {
            if let message = item.standardMessage {
                if let text = body(message.text) { return (text, nil) }
                guard let attachments = message.attachments, !attachments.isEmpty else { return nil }
                return (nil, attachments.contains { $0.flag == "VOICE_MESSAGE" } ? "Voice message" : "Attachment")
            }
            if let reply = item.directStoryReplyMessage { return (body(reply.textReply?.text) ?? SignalImporter.trimmed(reply.emoji)).map { ($0, nil) } }
            if let question = SignalImporter.trimmed(item.poll?.question) { return (question, nil) }
            if item.stickerMessage != nil { return (nil, "Sticker") }
            if item.contactMessage != nil { return (nil, "Contact") }
            if item.paymentNotification != nil { return (nil, "Payment") }
            // View-once messages, group calls, and notices such as a changed name.
            return nil
        }

        private func body(_ text: SignalFrame.Text?) -> String? {
            guard let text, let body = text.body else { return nil }
            let mentions = (text.bodyRanges ?? []).compactMap { range in
                SignalFrame.account(range.mentionAci).map { (range.start ?? 0, range.length ?? 0, $0 == me ? "you" : known[$0]?.name ?? "someone") }
            }
            return SignalImporter.trimmed(SignalImporter.fill(body, mentions: mentions))
        }
    }

    struct KnownGroup: Codable, Equatable {
        var id: String
        var name: String?
        var members: Set<String>
    }

    // MARK: New messages

    /// Saves one message or call, or carries out an edit or deletion. Returns
    /// how many were added.
    func save(_ envelope: SignalEnvelope, me: SignalAccount, now: Date) throws -> Int {
        try store.db.transaction {
            let source = envelope.sourceUuid?.lowercased()
            var known = try known()
            var found: [String: Known] = [:]
            if let source, source != me.aci?.lowercased(), envelope.syncMessage == nil { found[source] = Known(number: envelope.sourceNumber, name: envelope.sourceName) }
            let sent = envelope.syncMessage?.sentMessage
            let call = envelope.syncMessage?.callEvent
            let other = (sent?.destinationUuid ?? call?.recipientUuid)?.lowercased(), number = sent?.destinationNumber ?? call?.recipientNumber
            if let other, other != source { found[other] = Known(number: number) }
            let before = known
            try learn(found, &known)
            if known != before { try store.setSetting("signal.known", to: known) }

            if let sent {
                // Notes to yourself aren't contact with anyone.
                if let other, other == source { return 0 }
                if let edit = sent.editMessage { return try apply(edit, by: .me, me: me, known, now: now) }
                return try save(sent.content, by: .me, with: Self.identity(other, number: number, known), me: me, known)
            }
            if let call {
                guard other == nil || other != source, let event = call.event, ["ACCEPTED", "NOT_ACCEPTED"].contains(event), let identity = Self.identity(other, number: number, known) else { return 0 }
                let new = Self.call(call.id, with: other.map(Author.account) ?? .number(identity.value), identity, call.direction == "OUTGOING" ? .outgoing : .incoming,
                                    startedAt: call.timestamp, missed: event != "ACCEPTED")
                return try save(new, excluding: try store.graph().exclusions) ? 1 : 0
            }
            guard let author = source.map(Author.account) ?? envelope.sourceNumber.map(Author.number) else { return 0 }
            if let edit = envelope.editMessage { return try apply(edit, by: author, me: me, known, now: now) }
            if let call = envelope.callMessage {
                guard source == nil || source != me.aci?.lowercased(), let identity = Self.identity(source, number: envelope.sourceNumber, known) else { return 0 }
                return try save(call, by: author, identity, at: envelope.timestamp)
            }
            guard let content = envelope.dataMessage else { return 0 }
            return try save(content, by: author, with: Self.identity(source, number: envelope.sourceNumber, known), me: me, known)
        }
    }

    /// Someone calls you. It counts as missed until they say that you picked up.
    private func save(_ call: SignalEnvelope.Call, by author: Author, _ identity: Identity, at sentAt: Int?) throws -> Int {
        if let offer = call.offerMessage, let sentAt {
            let new = Self.call(offer.id, with: author, identity, .incoming, startedAt: sentAt, missed: true)
            return try save(new, excluding: try store.graph().exclusions) ? 1 : 0
        }
        // This goes to a call that is here, or to none.
        if let hangup = call.hangupMessage, hangup.type == "ACCEPTED", let sentAt,
           var old = try store.history.item(Self.call(hangup.id, with: author, identity, .incoming, startedAt: sentAt, missed: false).id), old.participants == [identity] {
            old.missed = false
            try store.history.save([old])
        }
        return 0
    }

    private func save(_ content: SignalEnvelope.Content, by author: Author, with other: Identity?, me: SignalAccount, _ known: [String: Known]) throws -> Int {
        if let deletion = content.remoteDelete {
            try store.history.delete([try original(author, deletion.targetTimestamp)])
            return 0
        }
        if let deletion = content.adminDelete {
            guard let target = deletion.targetAuthorUuid?.lowercased() else { return 0 }
            try store.history.delete([try original(target == me.aci?.lowercased() ? .me : .account(target), deletion.targetTimestamp)])
            return 0
        }
        // Replies to a story in a group disappear with the story.
        guard !content.isFleeting, let sentAt = content.timestamp, content.storyContext == nil || content.groupInfo == nil,
              let (text, title) = Self.describe(content, me: me, known) else { return 0 }
        let item: HistoryItem
        if let group = content.groupInfo {
            item = HistoryItem(id: Self.id(author, sentAt), channel: .signal, direction: author == .me ? .outgoing : .incoming, date: Self.date(sentAt),
                               participants: author == .me ? [] : other.map { [$0] } ?? [], group: "signal:\(group.groupId)", title: Self.trimmed(group.groupName), text: text)
        } else {
            guard let other else { return 0 }
            item = HistoryItem(id: Self.id(author, sentAt), channel: .signal, direction: author == .me ? .outgoing : .incoming, date: Self.date(sentAt),
                               participants: [other], title: title, text: text)
        }
        guard try store.history.item(item.id) == nil, !store.isExcluded(item, by: try store.graph().exclusions) else { return 0 }
        return try store.history.save([item])
    }

    /// Changes the text of a message that is here. One that isn't was left out
    /// for a reason, or comes with the next export.
    private func apply(_ edit: SignalEnvelope.Edit, by author: Author, me: SignalAccount, _ known: [String: Known], now: Date) throws -> Int {
        let id = try original(author, edit.targetSentTimestamp)
        guard var item = try store.history.item(id), !edit.dataMessage.isFleeting, let (text, _) = Self.describe(edit.dataMessage, me: me, known) else { return 0 }
        item.text = text
        try store.history.save([item])
        if let sentAt = edit.dataMessage.timestamp {
            var edits: [String: Edit] = try store.setting("signal.edits") ?? [:]
            edits = edits.filter { now.timeIntervalSince($0.value.at) < Self.editsLast }
            edits[Self.id(author, sentAt)] = Edit(item: id, at: now)
            try store.setSetting("signal.edits", to: edits)
        }
        return 0
    }

    /// The item for a message, or for an edit of it.
    private func original(_ author: Author, _ sentAt: Int) throws -> String {
        let id = Self.id(author, sentAt)
        return try store.setting("signal.edits", as: [String: Edit].self)?[id]?.item ?? id
    }

    private static func describe(_ content: SignalEnvelope.Content, me: SignalAccount, _ known: [String: Known]) -> (text: String?, title: String?)? {
        if let message = content.message {
            let mentions = (content.mentions ?? []).map { mention in
                let account = mention.uuid?.lowercased()
                let isMe = account != nil && account == me.aci?.lowercased()
                return (mention.start, mention.length, isMe ? "you" : account.flatMap { known[$0]?.name } ?? mention.number ?? "someone")
            }
            if let text = trimmed(fill(message, mentions: mentions)) { return (text, nil) }
        }
        if let question = trimmed(content.pollCreate?.question) { return (question, nil) }
        if let attachments = content.attachments, !attachments.isEmpty { return (nil, attachments.contains { $0.isVoiceNote == true } ? "Voice message" : "Attachment") }
        if content.sticker != nil { return (nil, "Sticker") }
        if content.contacts?.isEmpty == false { return (nil, "Contact") }
        if content.payment != nil { return (nil, "Payment") }
        // Reactions, votes, and changes to a group or its timer.
        return nil
    }
}

#if os(macOS) || os(Linux)
extension SignalImporter {
    /// `folder` is the app's own, for signal-cli's keys.
    public init(store: PeopleStore, folder: URL) {
        self.init(store: store, dataFolder: folder.appendingPathComponent("signal"), findTool: { SignalCLI.find() })
    }

    private func tool() throws -> SignalCLI {
        guard let executable = findTool() else { throw SignalError.notInstalled }
        return SignalCLI(executable: executable, dataFolder: dataFolder)
    }

    public var isInstalled: Bool { findTool() != nil }

    /// What to run in Terminal for a newer signal-cli.
    public var updateCommand: String {
        findTool() == SignalCLI.ownBuild ? "~/.local/opt/people-signal-cli/install.sh" : "brew upgrade signal-cli"
    }

    /// Whether signal-cli should be updated before Signal turns it away.
    public func needsUpdate(now: Date = Date()) -> Bool {
        guard let released = try? tool().releasedAt else { return false }
        return now.timeIntervalSince(released) > SignalCLI.goodFor
    }

    /// Makes this Mac a linked device. `show` gets the content of the code to
    /// scan. Returns once the phone has approved it.
    public func link(name: String, now: Date = Date(), show: @escaping @Sendable (String) -> Void) async throws -> SignalAccount {
        // Its own folder until it works, so that giving up changes nothing.
        let new = dataFolder.appendingPathExtension("new"), tool = SignalCLI(executable: try tool().executable, dataFolder: new)
        try Self.remove(new)
        defer { try? Self.remove(new) }
        try await tool.link(name: name, show: show)
        guard let account = try await tool.accounts().first else { throw SignalError.notLinked }
        try forget()
        try FileManager.default.moveItem(at: new, to: dataFolder)
        try store.setSetting("signal.account", to: account)
        try store.setSetting("signal.linkedAt", to: now)
        return account
    }

    /// Stops reading. The phone lists this Mac until it is removed there,
    /// because signal-cli can't do that from here.
    public func unlink(deletingMessages: Bool) throws {
        try forget()
        guard deletingMessages else { return }
        try store.db.transaction {
            try store.history.delete(try store.db.query("SELECT id FROM items WHERE channel IN (?, ?)", [.text(Channel.signal.rawValue), .text(Channel.signalCall.rawValue)]) { $0.string(0) })
            try store.photos.remove(.signal)
            for key in ["signal.known", "signal.edits"] { try store.setSetting(key, to: nil as Date?) }
        }
        store.didChange()
    }

    private static func remove(_ folder: URL) throws {
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private func forget() throws {
        try Self.remove(dataFolder)
        for key in ["account", "linkedAt", "updatedAt", "unlinkedAt", "groups", "peopleAt"] { try store.setSetting("signal.\(key)", to: nil as Date?) }
    }

    /// Reads what is new. `progress` gets the number of new messages and calls so far.
    @discardableResult
    public func update(now: Date = Date(), progress: (@Sendable (Int) -> Void)? = nil) async throws -> Int {
        let tool = try tool()
        guard let account = try account() else { throw SignalError.notLinked }
        defer { store.didChange() }
        let counter = Counter()
        do {
            try await receive(tool, account, now: now) {
                let total = counter.add($0)
                progress?(total)
            }
        } catch SignalError.notLinked {
            if try summary().unlinkedAt == nil { try store.setSetting("signal.unlinkedAt", to: now) }
            throw SignalError.notLinked
        }
        let lastRead: Date? = try store.setting("signal.peopleAt")
        if counter.total > 0 || lastRead.map({ now.timeIntervalSince($0) > 86400 }) ?? true { try await readPeople(tool, now: now) }
        try readPhotos()
        try store.setSetting("signal.updatedAt", to: now)
        try store.setSetting("signal.unlinkedAt", to: nil as Date?)
        return counter.total
    }

    private func receive(_ tool: SignalCLI, _ account: SignalAccount, now: Date, added: @escaping @Sendable (Int) -> Void) async throws {
        try await tool.receive { received in
            guard let envelope = received.envelope else { return }
            // Each one is saved before the next is read, because Signal hands
            // a message out only once.
            let count = try save(envelope, me: account, now: now)
            if count > 0 { added(count) }
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var total: Int { lock.withLock { count } }
        func add(_ more: Int) -> Int { lock.withLock { count += more; return count } }
    }

    /// Takes over the pictures that signal-cli has loaded. It loads them when it
    /// lists people, but only of those whose profile it may read, so one that
    /// isn't there says nothing.
    private func readPhotos() throws {
        guard try store.usesPhotos else { return }
        let wants = try store.wantsPhoto()
        let known = try known()
        for (account, person) in known {
            guard let identity = Self.identity(account, number: nil, known), wants(identity), let file = photo(of: account, person.number) else { continue }
            let facts = try FileManager.default.attributesOfItem(atPath: file.path)
            let version = "\((facts[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(facts[.size] ?? 0)"
            try store.photos.save(.signal, of: identity, version: version) { try? Data(contentsOf: file) }
        }
    }

    /// The one they chose, before the one your phone has for them.
    private func photo(of account: String, _ number: String?) -> URL? {
        let folder = dataFolder.appendingPathComponent("avatars")
        return ["profile", "contact"].flatMap { kind in [number, account].compactMap { $0 }.map { folder.appendingPathComponent("\(kind)-\($0)") } }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func readPeople(_ tool: SignalCLI, now: Date) async throws {
        let contacts = try await tool.contacts(), groups = try await tool.groups(), me = try account()?.aci?.lowercased()
        try store.db.transaction {
            var known = try known()
            let found = contacts.compactMap { contact in
                contact.uuid.map { ($0.lowercased(), Known(number: contact.number, name: contact.displayName)) }
            }.filter { $0.0 != me }
            try learn(Dictionary(found) { $1 }, &known)
            try store.setSetting("signal.known", to: known)
            try store.setSetting("signal.groups", to: groups.map { KnownGroup(id: $0.id, name: Self.trimmed($0.name), members: Set(($0.members ?? []).compactMap { $0.uuid?.lowercased() })) })
            if !contacts.isEmpty { try store.setSetting("signal.peopleAt", to: now) }
        }
    }
}
#endif
