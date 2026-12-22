import Foundation
import Testing
@testable import PeopleImport
@testable import PeopleKit

/// A mail server in memory, with only what the app asks of one.
final class FakeMailServer: @unchecked Sendable {
    struct Folder {
        var flags = "", validity = 1
        var emails: [Int: String] = [:]
    }

    private let lock = NSLock()
    var password = "s3cret \"ü\\"
    var capabilities = "IMAP4rev1 AUTH=PLAIN SPECIAL-USE LIST-EXTENDED"
    var folders: [String: Folder] = ["INBOX": Folder(), "Sent": Folder(flags: "\\Sent"), "Junk": Folder(flags: "\\Junk")]
    /// Numbers of emails the server fails to describe.
    var damaged: Set<Int> = []
    private(set) var log: [String] = []

    func add(_ folder: String, _ number: Int, from: String, to: String, subject: String = "Hello", id: String? = nil, headers: String = "", flags: String = "", labels: String? = nil, extra: String = "NIL") {
        func address(_ text: String) -> String {
            let list = text.split(separator: ",").map { entry in
                let parts = entry.split(separator: "@")
                return "(\"\(parts[0].capitalized) Example\" NIL \"\(parts[0])\" \"\(parts[1])\")"
            }
            return list.isEmpty ? "NIL" : "(\(list.joined()))"
        }
        let date = "\"Tue, 1 Dec 2026 10:\(number < 10 ? "0" : "")\(number):00 +0100\""
        let title = "{\(subject.utf8.count)}\r\n\(subject)"
        let envelope = "(\(date) \(title) \(address(from)) \(address(from)) NIL \(address(to)) \(extra) NIL NIL \"<\(id ?? "\(folder)-\(number)")@example.com>\")"
        folders[folder]!.emails[number] = "UID \(number) FLAGS (\(flags)) INTERNALDATE \" 1-Dec-2026 12:00:00 +0100\"\(labels.map { " X-GM-LABELS (\($0))" } ?? "") ENVELOPE \(envelope) BODY[HEADER.FIELDS (LIST-ID PRECEDENCE)] {\(headers.utf8.count + 2)}\r\n\(headers)\r\n"
    }

    final class Connection: MailTransport, @unchecked Sendable {
        let server: FakeMailServer
        var pending = Data("* OK Hello (:\r\n".utf8), folder = "", waiting: String?
        init(_ server: FakeMailServer) { self.server = server }
        func open() async throws {}
        func close() {}
        func send(_ data: Data) async throws { server.lock.withLock { answer(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)) } }
        func receive() async throws -> Data? {
            // A few bytes at a time, so lines and literals arrive in pieces.
            server.lock.withLock {
                let part = pending.prefix(700)
                pending = Data(pending.dropFirst(700))
                return part.isEmpty ? nil : Data(part)
            }
        }
        private func say(_ lines: String...) { for line in lines { pending += Data("\(line)\r\n".utf8) } }

        private func answer(_ line: String) {
            if let tag = waiting {
                waiting = nil
                let parts = Data(base64Encoded: line).map { String(decoding: $0, as: UTF8.self) }?.split(separator: "\0").map(String.init)
                return say(parts == ["me@example.com", server.password] ? "\(tag) OK Welcome" : "\(tag) NO [AUTHENTICATIONFAILED] Wrong password")
            }
            server.log.append(line)
            let words = line.split(separator: " ", maxSplits: 2).map(String.init), tag = words[0], rest = words.count > 2 ? words[2] : ""
            switch words[1] {
            case "CAPABILITY": say("* CAPABILITY \(server.capabilities)", "\(tag) OK done")
            case "AUTHENTICATE":
                waiting = tag
                say("+ ")
            case "LIST":
                for (name, folder) in server.folders { say("* LIST (\(folder.flags)) \"/\" \"\(name)\"") }
                say("\(tag) OK done")
            case "EXAMINE":
                folder = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let state = server.folders[folder]!
                say("* 3 EXISTS", "* OK [UIDVALIDITY \(state.validity)] ok", "* OK [UIDNEXT \((state.emails.keys.max() ?? 0) + 1)] ok", "\(tag) OK [READ-ONLY] done")
            case "UID" where rest.hasPrefix("SEARCH"):
                let numbers = server.folders[folder]!.emails.keys.sorted()
                let start = rest.hasPrefix("SEARCH UID ") ? Int(rest.dropFirst(11).prefix(while: \.isNumber))! : 0
                let found = numbers.filter { $0 >= start }
                // The highest number always matches "n:*".
                say("* SEARCH " + (found.isEmpty ? Array(numbers.suffix(1)) : found).map(String.init).joined(separator: " "), "\(tag) OK done")
            case "UID":
                let set = rest.split(separator: " ")[1].split(separator: ",").flatMap { part in
                    let ends = part.split(separator: ":").map { Int($0)! }
                    return Array(ends[0]...ends[ends.count - 1])
                }
                if !server.damaged.isDisjoint(with: set) { return say("\(tag) NO Internal error") }
                for number in set { if let email = server.folders[folder]!.emails[number] { say("* \(number) FETCH (\(email))") } }
                say("* 4 EXISTS", "\(tag) OK done")
            case "LOGOUT": say("* BYE", "\(tag) OK done")
            default: say("\(tag) BAD Unknown")
            }
        }
    }
}

final class Secrets: SecretStore, @unchecked Sendable {
    var values: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { values[name] }
    func write(_ name: String, _ data: Data) throws { values[name] = data }
    func remove(_ name: String) throws { values[name] = nil }
}

struct MailImporterTests {
    let server = FakeMailServer()
    let store: PeopleStore
    let importer: MailImporter
    let secrets = Secrets()
    let now = Date(timeIntervalSince1970: 1_797_930_000)
    let owen = Identity(.email, "owen@example.com")

    init() throws {
        store = try PeopleStore(path: ":memory:", key: nil)
        importer = try MailImporter(store: store, secrets: secrets) { [server] _, _ in FakeMailServer.Connection(server) }
    }

    func signIn() async throws -> MailAccount { try await importer.signIn(address: "me@example.com", password: server.password, server: "imap.example.com") }
    func items() throws -> [HistoryItem] {
        var result: [HistoryItem] = []
        try store.history.forEach { result.append($0) }
        return result
    }

    @Test func readsBothDirections() async throws {
        server.add("INBOX", 1, from: "owen@example.com", to: "me@example.com", subject: "=?utf-8?B?R3LDvMOfZQ==?=")
        server.add("Sent", 2, from: "me@example.com", to: "owen@example.com,me@example.com", subject: "A (strange \"one\"")
        server.add("Junk", 3, from: "spam@example.com", to: "me@example.com")
        let account = try await signIn()
        #expect(try await importer.update(account, now: now) == 2)
        let items = try items()
        #expect(items.map(\.title) == ["Grüße", "A (strange \"one\""])
        #expect(items.map(\.direction) == [.incoming, .outgoing])
        #expect(items.allSatisfy { $0.participants == [owen] && $0.isDirect && $0.text == nil })
        #expect(items[0].date == Date(timeIntervalSince1970: 1_796_115_660))
        #expect(try store.history.names()[owen] == "Owen Example")
        #expect(!server.log.contains { $0.contains("SELECT") || $0.contains("STORE") || $0.contains("BODY[") }, "nothing may change in the mailbox")
        #expect(try store.setting("mail.accounts", as: [MailAccount].self) == [account])
    }

    @Test func onlyAsksForWhatIsNew() async throws {
        for number in 1...600 { server.add("INBOX", number, from: "owen@example.com", to: "me@example.com") }
        let account = try await signIn()
        #expect(try await importer.update(account, now: now) == 600)
        let asked = server.log.count { $0.contains("FETCH") }
        #expect(asked == 3)
        #expect(try await importer.update(account, now: now) == 0)
        server.add("INBOX", 601, from: "owen@example.com", to: "me@example.com")
        #expect(try await importer.update(account, now: now) == 1)
        #expect(server.log.count { $0.contains("FETCH") } == asked + 1)
        // The server numbers everything again. Nothing appears twice.
        server.folders["INBOX"]!.validity = 2
        #expect(try await importer.update(account, now: now) == 0)
        #expect(try store.history.count == 601)
    }

    @Test func leavesOutNewslettersAndMachines() async throws {
        server.add("INBOX", 1, from: "shop@example.com", to: "me@example.com", headers: "List-Unsubscribe:\r\n <https://example.com>\r\n")
        server.add("INBOX", 2, from: "list@example.com", to: "me@example.com", headers: "List-Id: <a.example.com>\r\n")
        server.add("INBOX", 3, from: "no-reply@example.com", to: "me@example.com")
        server.add("INBOX", 4, from: "bank@example.com", to: "me@example.com", headers: "Auto-Submitted: auto-generated\r\n")
        server.add("INBOX", 5, from: "me@example.com", to: "owen@example.com", flags: "\\Draft")
        server.add("INBOX", 6, from: "owen@example.com", to: "me@example.com", headers: "Auto-Submitted: no\r\n")
        #expect(try await importer.update(signIn(), now: now) == 1)
        #expect(try items().map(\.participants) == [[owen]])
    }

    @Test func manyRecipientsAreNotContact() async throws {
        let crowd = (1...7).map { "p\($0)@example.com" }.joined(separator: ",")
        server.add("Sent", 1, from: "me@example.com", to: crowd)
        server.add("INBOX", 2, from: "owen@example.com", to: crowd + ",me@example.com")
        _ = try await importer.update(signIn(), now: now)
        #expect(try items().allSatisfy { !$0.isDirect })
        #expect(try items().map(\.participants.count) == [7, 1])
    }

    @Test func learnsYourOtherAddresses() async throws {
        for number in 1...3 { server.add("Sent", number, from: "alias@example.com", to: "owen@example.com") }
        server.folders["Projects"] = .init()
        server.add("Projects", 1, from: "alias@example.com", to: "owen@example.com", id: "Sent-1")
        server.add("Projects", 5, from: "alias@example.com", to: "owen@example.com")
        #expect(try await importer.update(signIn(), now: now) == 4)
        #expect(try items().allSatisfy { $0.direction == .outgoing && $0.participants == [owen] })
    }

    @Test func readsGmailOnce() async throws {
        server.capabilities += " X-GM-EXT-1"
        server.folders["[Gmail]"] = .init(flags: "\\Noselect")
        server.folders["[Gmail]/All Mail"] = .init(flags: "\\All")
        server.add("[Gmail]/All Mail", 1, from: "work@example.com", to: "owen@example.com", labels: "\"\\\\Sent\" Trips")
        server.add("[Gmail]/All Mail", 2, from: "owen@example.com", to: "me@example.com", labels: "\"\\\\Inbox\"")
        #expect(try await importer.update(signIn(), now: now) == 2)
        #expect(try items().map(\.direction) == [.outgoing, .incoming])
        #expect(server.log.count { $0.contains("EXAMINE") } == 1)
    }

    @Test func oneDamagedEmailIsSkipped() async throws {
        for number in 1...9 { server.add("INBOX", number, from: "owen@example.com", to: "me@example.com") }
        server.damaged = [4]
        #expect(try await importer.update(signIn(), now: now) == 8)
        #expect(try await importer.update(signIn(), now: now) == 0)
    }

    @Test func aRefusedPasswordIsNotTriedAgain() async throws {
        await #expect(throws: MailError.signInRefused("Wrong password")) { try await importer.signIn(address: "me@example.com", password: "no", server: "imap.example.com") }
        #expect(try importer.accounts().isEmpty && secrets.values.isEmpty)
        let account = try await signIn()
        server.password = "changed"
        await #expect(throws: MailError.signInRefused("Wrong password")) { try await importer.update(account, now: now) }
        let asked = server.log.count
        await #expect(throws: MailError.signInRefused("Wrong password")) { try await importer.update(account, now: now) }
        #expect(server.log.count == asked)
        #expect(try await signIn().id == account.id)
        #expect(try await importer.update(account, now: now) == 0)
    }

    @Test func removingAnAccountDeletesItsEmails() async throws {
        server.add("INBOX", 1, from: "owen@example.com", to: "me@example.com")
        let account = try await signIn()
        try await importer.update(account, now: now)
        #expect(try importer.summary(account) == MailSummary(count: 1, oldest: items()[0].date, updatedAt: now))
        // Another account that got one of the same emails.
        try store.history.save([HistoryItem(id: "other", channel: .email, direction: .incoming, date: now, participants: [owen])])
        try store.db.execute("INSERT INTO mail_items(account, item) VALUES('b', 'other')")
        try importer.remove(account)
        #expect(try items().map(\.id) == ["other"])
        #expect(try importer.accounts().isEmpty && secrets.values.isEmpty)
        #expect(try importer.progress(account) == .init())
    }

    @Test func strangersOnlyShowOnceYouAnswered() async throws {
        server.add("INBOX", 1, from: "shop@example.com", to: "me@example.com")
        server.add("INBOX", 2, from: "owen@example.com", to: "me@example.com")
        server.add("Sent", 3, from: "me@example.com", to: "owen@example.com", subject: "Yes, gladly")
        _ = try await importer.update(signIn(), now: now)
        let people = try store.unnamed(now: now)
        #expect(people.map(\.name) == ["owen@example.com"])
        let timeline = try store.timeline(.unnamed(owen), now: now)
        #expect(timeline.entries.map { [$0.amount, $0.detail] } == [["2 emails", "Yes, gladly"]])
        #expect(try store.messages(in: #require(timeline.entries.first?.conversation)).map(\.text) == ["Hello", "Yes, gladly"])
    }

    @Test func leavesOutExcludedPeople() async throws {
        server.add("INBOX", 1, from: "owen@example.com", to: "me@example.com")
        try store.exclude(owen)
        #expect(try await importer.update(signIn(), now: now) == 0)
    }
}

struct MailFormatTests {
    @Test(arguments: [
        ("Tue, 22 Dec 2026 13:35:00 +0100 (CET)", 1_797_942_900), ("22-Dec-2026 13:35:00 +0100", 1_797_942_900), (" 2-Dec-2026 00:00:00 -0530", 1_796_189_400),
        ("22 Dec 26 12:35 GMT", 1_797_942_900), ("Tue, 22 Dec 2026 07:35:00 EST", 1_797_942_900),
    ]) func readsDates(text: String, seconds: Int) { #expect(MailText.date(text) == Date(timeIntervalSince1970: Double(seconds))) }

    @Test(arguments: ["", "yesterday", "Tue, 40 Dec 2026 10:00:00", "22 Foo 2026 10:00", "22 Dec 2026", "-", "--- 1"]) func survivesOddDates(text: String) { #expect(MailText.date(text) == nil) }

    @Test(arguments: [
        ("Plain", "Plain"), ("=?UTF-8?Q?Gr=C3=BC=C3=9Fe_aus?= Kiel", "Grüße aus Kiel"), ("Re: =?iso-8859-1?q?caf=E9?=", "Re: café"),
        ("=?utf-8?B?8J+R?= =?utf-8?B?iyBIaQ==?=", "👋 Hi"), ("=?utf-8*de?Q?Ja?=\r\n =?windows-1252?Q?=80?=", "Ja€"),
        ("=?broken", "=?broken"), ("=?utf-8?X?abc?= x", "=?utf-8?X?abc?= x"), ("a=?=?utf-8?Q?b?=", "a=?b"), ("100 %=? really?", "100 %=? really?"),
    ]) func decodesSubjects(text: String, expected: String) { #expect(MailText.decode(text) == expected) }

    @Test func readsFolderNames() {
        #expect(MailText.folderName("Entw&APw-rfe") == "Entwürfe")
        #expect(MailText.folderName("Tom &- Co") == "Tom & Co")
    }

    @Test func picksFolders() {
        func folder(_ name: String, _ flags: Set<String> = []) -> MailFolder { MailFolder(name: name, delimiter: "/", flags: flags) }
        let picked = MailImporter.folders(toRead: [
            folder("INBOX"), folder("Entw&APw-rfe"), folder("Gesendet"), folder("Papierkorb/Alt"), folder("Weg", ["\\trash"]), folder("Weg/2020"), folder("Wegen"),
        ], hasLabels: false)
        #expect(picked.map(\.folder.name) == ["Gesendet", "INBOX", "Wegen"])
        #expect(picked.map(\.isSent) == [true, false, false])
    }

    @Test func survivesDamagedAnswers() {
        let good = Array("* 1 FETCH (UID 5 ENVELOPE (NIL \"a\\\"b\" {3}\r\nabc) BODY[X (Y)] NIL)".utf8)
        #expect((try? IMAPParser.values(in: good))?.count == 4)
        for length in 0..<good.count { _ = try? IMAPParser.values(in: Array(good.prefix(length))) }
        #expect(throws: MailError.unexpected) { try IMAPParser.values(in: Array(repeating: UInt8(ascii: "("), count: 100_000)) }
        #expect(throws: MailError.unexpected) { try IMAPParser.values(in: Array("{99999999999}\r\n".utf8)) }
    }

    @Test func shortensNumbers() { #expect(IMAPClient.ranges([1, 2, 3, 7, 9, 10][...]) == "1:3,7,9:10") }

    @Test func suggestsServers() {
        #expect(MailProvider.server(for: "a@gmail.com") == "imap.gmail.com")
        #expect(MailProvider.server(for: "a@example.org") == "imap.example.org")
        #expect(MailProvider.server(for: "a@exa") == nil)
        #expect(MailProvider.usernames(for: "a@me.com", server: "imap.mail.me.com") == ["a", "a@me.com"])
    }
}

#if canImport(Network)
import Network

/// The real connection, against a server on this Mac.
struct NetworkTransportTests {
    @Test func carriesBytesAndNoticesTheEnd() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 100) { data, _, _, _ in
                connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        let port = await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            listener.stateUpdateHandler = { [weak listener] state in
                guard case .ready = state else { return }
                listener?.stateUpdateHandler = nil
                continuation.resume(returning: Int(listener?.port?.rawValue ?? 0))
            }
            listener.start(queue: .global())
        }
        defer { listener.cancel() }
        let transport = NetworkTransport(host: "127.0.0.1", port: port, using: .tcp)
        try await transport.open()
        try await transport.send(Data("hello".utf8))
        #expect(try await transport.receive() == Data("hello".utf8))
        #expect(try await transport.receive() == nil)
        transport.close()
    }

    @Test func refusesAServerWithoutEncryption() async throws {
        let transport = NetworkTransport(host: "127.0.0.1", port: 1)
        await #expect(throws: MailError.self) { try await transport.open() }
    }
}
#endif
