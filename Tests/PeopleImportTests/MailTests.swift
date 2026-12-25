import Foundation
import Testing
@testable import PeopleImport
@testable import PeopleKit

/// A mail server in memory, with only what the app asks of one.
final class FakeMailServer: @unchecked Sendable {
    struct Folder {
        var flags = "", validity = 1
        var emails: [Int: String] = [:]
        /// What they say. The others are nothing but a picture.
        var texts: [Int: String] = [:]
    }

    private let lock = NSLock()
    var password = "s3cret \"ü\\"
    var capabilities = "IMAP4rev1 AUTH=PLAIN SPECIAL-USE LIST-EXTENDED"
    var folders: [String: Folder] = ["INBOX": Folder(), "Sent": Folder(flags: "\\Sent"), "Junk": Folder(flags: "\\Junk")]
    /// Numbers of emails the server fails to describe.
    var damaged: Set<Int> = []
    var certificate: String?
    /// Hangs up instead of answering, once this many batches were read.
    var batchesLeft = Int.max
    private(set) var log: [String] = []

    func add(_ folder: String, _ number: Int, from: String, to: String, subject: String = "Hello", id: String? = nil, headers: String = "", flags: String = "", labels: String? = nil, extra: String = "NIL", year: Int = 2026, text: String? = nil) {
        folders[folder]!.texts[number] = text
        func address(_ text: String) -> String {
            let list = text.split(separator: ",").map { entry in
                let parts = entry.split(separator: "@")
                return "(\"\(parts[0].capitalized) Example\" NIL \"\(parts[0])\" \"\(parts[1])\")"
            }
            return list.isEmpty ? "NIL" : "(\(list.joined()))"
        }
        let date = "\"1 Dec \(year) 10:\(number < 10 ? "0" : "")\(number):00 +0100\""
        let title = "{\(subject.utf8.count)}\r\n\(subject)"
        let envelope = "(\(date) \(title) \(address(from)) \(address(from)) NIL \(address(to)) \(extra) NIL NIL \"<\(id ?? "\(folder)-\(number)")@example.com>\")"
        folders[folder]!.emails[number] = "UID \(number) FLAGS (\(flags)) INTERNALDATE \" 1-Dec-\(year) 12:00:00 +0100\"\(labels.map { " X-GM-LABELS (\($0))" } ?? "") ENVELOPE \(envelope) BODY[HEADER.FIELDS (LIST-ID PRECEDENCE)] {\(headers.utf8.count + 2)}\r\n\(headers)\r\n"
    }

    final class Connection: MailTransport, @unchecked Sendable {
        let server: FakeMailServer
        var pending = Data("* OK Hello (:\r\n".utf8), folder = "", waiting: String?
        let wanted: String?
        init(_ server: FakeMailServer, wants certificate: String?) { (self.server, wanted) = (server, certificate) }
        var certificate: String? { server.certificate }
        func open() async throws { if wanted != nil, wanted != certificate { throw MailError.certificateChanged } }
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
                let emails = server.folders[folder]!.emails, numbers = emails.keys.sorted()
                let condition = rest.split(separator: " ")
                let found: [Int]
                if condition[1] == "UID" {
                    let ends = condition[2].split(separator: ":").map { Int($0) }
                    // The highest number always matches "n:*".
                    found = numbers.filter { ends[0]! <= $0 && $0 <= ends[1] ?? .max || ends[1] == nil && $0 == numbers.last }
                } else {
                    // Every email is from the 1st, and the tests search for the 22nd.
                    let year = Int(condition[2].suffix(4))!
                    found = numbers.filter { number in
                        let isRecent = Int(emails[number]!.split(separator: "1-Dec-", maxSplits: 1)[1].prefix(4))! > year
                        return isRecent == (condition[1] == "SINCE")
                    }
                }
                say("* SEARCH " + found.map(String.init).joined(separator: " "), "\(tag) OK done")
            case "UID":
                let set = rest.split(separator: " ")[1].split(separator: ",").flatMap { part in
                    let ends = part.split(separator: ":").map { Int($0)! }
                    return Array(ends[0]...ends[ends.count - 1])
                }
                if rest.contains("ENVELOPE") {
                    if server.batchesLeft == 0 { return }
                    server.batchesLeft -= 1
                }
                if !server.damaged.isDisjoint(with: set) { return say("\(tag) NO Internal error") }
                for number in set {
                    guard let email = server.folders[folder]!.emails[number] else { continue }
                    let text = server.folders[folder]!.texts[number]
                    if rest.contains("ENVELOPE") {
                        say("* \(number) FETCH (\(email))")
                    } else if rest.contains("BODYSTRUCTURE") {
                        let picture = "(\"IMAGE\" \"PNG\" NIL NIL NIL \"BASE64\" 90000 NIL (\"ATTACHMENT\" NIL) NIL)"
                        let part = text.map { "(\"TEXT\" \"PLAIN\" (\"CHARSET\" \"utf-8\") NIL NIL \"8BIT\" \($0.utf8.count) 1 NIL NIL NIL)" }
                        say("* \(number) FETCH (UID \(number) BODYSTRUCTURE (\(part ?? "")\(picture) \"MIXED\" NIL NIL NIL))")
                    } else if rest.contains("BODY.PEEK[1]<0.65536>"), let text {
                        say("* \(number) FETCH (UID \(number) BODY[1]<0> {\(text.utf8.count)}\r\n\(text))")
                    }
                }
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
        importer = try MailImporter(store: store, secrets: secrets) { [server] in FakeMailServer.Connection(server, wants: $0.certificate) }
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
        let asked = server.log.count { $0.contains("ENVELOPE") }
        #expect(asked == 3)
        #expect(try await importer.update(account, now: now) == 0)
        server.add("INBOX", 601, from: "owen@example.com", to: "me@example.com")
        #expect(try await importer.update(account, now: now) == 1)
        #expect(server.log.count { $0.contains("ENVELOPE") } == asked + 1)
        // The server numbers everything again. Nothing appears twice.
        server.folders["INBOX"]!.validity = 2
        #expect(try await importer.update(account, now: now) == 0)
        #expect(try store.history.count == 601)
    }

    @Test func readsOlderEmailsAfterTheRecentOnes() async throws {
        for number in 1...600 { server.add("INBOX", number, from: "owen@example.com", to: "me@example.com", year: 2009) }
        server.add("INBOX", 601, from: "mara@example.com", to: "me@example.com")
        server.add("INBOX", 602, from: "mara@example.com", to: "me@example.com", year: 1999)
        try store.history.saveNames([owen: "Owen Newname"])
        let account = try await signIn()
        // The connection breaks after the recent ones and two batches.
        server.batchesLeft = 3
        await #expect(throws: MailError.lost) { try await importer.update(account, now: now) }
        #expect(try store.history.count == 501)
        #expect(try importer.summary(account).updatedAt == now)
        server.batchesLeft = .max
        server.add("INBOX", 603, from: "mara@example.com", to: "me@example.com")
        #expect(try await importer.update(account, now: now) == 102)
        func fetched() -> [String] { server.log.filter { $0.contains("ENVELOPE") }.map { String($0.split(separator: " ")[3]) } }
        #expect(fetched() == ["601", "352:600,602", "102:351", "1:101", "603", "1:101"])
        #expect(try store.history.names()[owen] == "Owen Newname", "an old name must not replace a newer one")
        #expect(try await importer.update(account, now: now) == 0)
        #expect(fetched().count == 6)
        #expect(try store.history.count == 603)
    }

    @Test func readsWhatEarlierVersionsLeftOut() async throws {
        server.add("INBOX", 1, from: "owen@example.com", to: "me@example.com", year: 2012)
        server.add("INBOX", 2, from: "owen@example.com", to: "me@example.com")
        let account = try await signIn()
        try store.setSetting("mail.progress.\(account.id)", to: MailImporter.Progress(folders: ["INBOX": .init(validity: 1, last: 2)]))
        #expect(try await importer.update(account, now: now) == 1)
        #expect(server.log.filter { $0.contains("ENVELOPE") }.map { $0.split(separator: " ")[3] } == ["1", "1:2"], "the second time for the text")
        #expect(try await importer.update(account, now: now) == 0)
        #expect(server.log.count { $0.contains("ENVELOPE") } == 2)
    }

    @Test func readsWhatEmailsSay() async throws {
        server.add("Sent", 1, from: "me@example.com", to: "owen@example.com", text: "Shall we?\r\n-- \r\nMe\r\n")
        server.add("INBOX", 1, from: "owen@example.com", to: "me@example.com", text: "Grüße, yes!\r\n\r\nOn 1 Dec 2026, me@example.com wrote:\r\n> Shall we?\r\n")
        server.add("INBOX", 2, from: "owen@example.com", to: "me@example.com")
        server.add("INBOX", 3, from: "shop@example.com", to: "me@example.com", headers: "List-Id: <a.example.com>\r\n", text: "Sale")
        let account = try await signIn()
        #expect(try await importer.update(account, now: now) == 3)
        #expect(try Set(items().map(\.text)) == ["Shall we?", "Grüße, yes!", nil])
        #expect(server.log.filter { $0.contains("BODYSTRUCTURE") }.map { $0.split(separator: " ")[3] } == ["1", "1:2"], "a newsletter isn't read")
        #expect(try store.history.search("yes").count == 1)
        // A copy that the server can't read any more doesn't take the text away.
        server.folders["Copies"] = .init()
        server.add("Copies", 1, from: "owen@example.com", to: "me@example.com", id: "INBOX-1")
        #expect(try await importer.update(account, now: now) == 0)
        #expect(try items().compactMap(\.text).count == 2)
    }

    @Test func addsTheTextThatEarlierVersionsLeftOut() async throws {
        for number in 1...600 { server.add("INBOX", number, from: "owen@example.com", to: "me@example.com", year: number < 300 ? 2010 : 2026) }
        let account = try await signIn()
        #expect(try await importer.update(account, now: now) == 600)
        for number in 1...600 { server.folders["INBOX"]!.texts[number] = "Text \(number)" }
        try store.setSetting("mail.progress.\(account.id)", to: MailImporter.Progress(folders: ["INBOX": .init(validity: 1, last: 600, older: 0)]))
        let deleted = try items()[599].id
        try store.history.delete([deleted])
        // The connection breaks after two batches.
        server.batchesLeft = 2
        await #expect(throws: MailError.lost) { try await importer.update(account, now: now) }
        #expect(try items().compactMap(\.text).count == 499)
        server.batchesLeft = .max
        #expect(try await importer.update(account, now: now) == 0)
        #expect(try items().compactMap(\.text).count == 599)
        #expect(try store.history.item(deleted) == nil)
        let asked = server.log.count { $0.contains("ENVELOPE") }
        #expect(try await importer.update(account, now: now) == 0)
        #expect(server.log.count { $0.contains("ENVELOPE") } == asked)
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
        #expect(server.log.filter { $0.contains("EXAMINE") }.allSatisfy { $0.hasSuffix("\"[Gmail]/All Mail\"") })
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

    @Test func remembersTheCertificateOfALocalServer() async throws {
        server.certificate = "a"
        let account = try await signIn()
        #expect(account.certificate == "a")
        #expect(try await importer.update(account, now: now) == 0)
        server.certificate = "b"
        let said = server.log.count
        await #expect(throws: MailError.certificateChanged) { try await importer.update(account, now: now) }
        #expect(server.log.count == said, "the password must not be sent")
        #expect(try await importer.update(signIn(), now: now) == 0)
    }

    @Test func remembersTheEncryption() async throws {
        let chosen = try await importer.signIn(address: "me@example.com", password: server.password, server: "imap.example.com", encryption: .startTLS)
        #expect(try importer.accounts().map(\.encryption) == [.startTLS])
        #expect(chosen.encryption == .startTLS)
        // Accounts from before there was a choice.
        let old = Data(#"{"id":"1","address":"a@b.c","server":"b.c","port":993,"username":"a@b.c"}"#.utf8)
        #expect(try JSONDecoder().decode(MailAccount.self, from: old) == MailAccount(id: "1", address: "a@b.c", server: "b.c", username: "a@b.c"))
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
    private func part(_ text: String) throws -> MailPart? { try MailPart(#require(IMAPParser.values(in: Array(text.utf8)).first)) }

    @Test func findsTheText() throws {
        let plain = #"("text" "plain" ("charset" "ISO-8859-1" "format" "flowed") NIL NIL "QUOTED-PRINTABLE" 40 2 NIL NIL NIL)"#
        let html = #"("TEXT" "HTML" ("CHARSET" "utf-8") NIL NIL "BASE64" 900 12)"#
        let file = #"("TEXT" "PLAIN" ("NAME" "a.txt") NIL NIL "BASE64" 90 2 NIL ("ATTACHMENT" ("FILENAME" "a.txt")) NIL)"#
        let picture = #"("IMAGE" "PNG" NIL "<1>" NIL "BASE64" 9000)"#
        #expect(try part(plain)?.section == "1")
        #expect(try part("(\(html)\(plain) \"ALTERNATIVE\")")?.section == "2")
        #expect(try part("(\(file)(\(plain)(\(html)\(picture) \"RELATED\") \"ALTERNATIVE\" (\"BOUNDARY\" \"x\"))\(file) \"MIXED\")")?.section == "2.1")
        #expect(try part("((\(html)\(picture) \"RELATED\")\(plain) \"MIXED\")")?.section == "1.1")
        #expect(try part("(\(plain.replacingOccurrences(of: " 40 ", with: " 2 "))\(html) \"ALTERNATIVE\")")?.isHTML == true, "an empty text says nothing")
        #expect(try part("(\(file)\(picture) \"MIXED\")") == nil)
        #expect(try part(#"("MESSAGE" "RFC822" NIL NIL NIL "7BIT" 90 NIL NIL 3)"#) == nil)
        #expect(try part(plain)?.text(Array("Gr=FC=DFe aus =\r\nBerlin, \r\nbis bald=\r\n!".utf8)) == "Grüße aus Berlin, bis bald!")
        #expect(try part(html)?.text(Array(Data("<p>Grüße</p>".utf8).base64EncodedString().prefix(13).utf8)) == "Grüß")
    }

    @Test(arguments: [
        ("<html><head><title>No</title><style>p { a: b > c }</style></head><body><p>Hi&nbsp;Owen,</p>\n<p>See\n you <b>soon</b>&#8230; 1 &lt; 2 &amp; Gr&uuml;&#xDF;e<br>Me</p></body></html>", "Hi Owen,\n\nSee you soon… 1 < 2 & Grüße\nMe"),
        ("<div>Yes</div><div><br></div><div class=\"gmail_quote\"><div>On Tue, 1 Dec 2026 at 10:00, Owen &lt;owen@example.com&gt; wrote:<br></div><blockquote>Shall <blockquote>older</blockquote> we?</blockquote></div>", "Yes"),
        ("<p class=MsoNormal>One</p><p class=MsoNormal>Two</p><div><b>From:</b> Owen<br><b>Sent:</b> Tuesday<br><b>To:</b> Me<br><b>Subject:</b> Hi</div><p>Old</p>", "One\nTwo"),
        ("<ul><li>Milk</li><li>Bread</li></ul><table><tr><td>a</td><td>b</td></tr></table>", "- Milk\n- Bread\na b"),
        ("a <!-- <p>no</p> --> b <script>if (a < b) {}</script> 1 < 2 <a href=\"https://example.com", "a b 1 < 2"),
        ("&unknown; &#99999999; & &", "&unknown; &#99999999; & &"),
        ("<style>never closed", nil),
    ] as [(String, String?)])
    func readsHTML(html: String, expected: String?) { #expect(MailBody.written(MailBody.plain(html: html)) == expected) }

    @Test(arguments: [
        ("Yes.\r\n\r\nOn Tue, 1 Dec 2026 at 10:00, Owen Example <owen@\r\nexample.com> wrote:\r\n> Shall we?\r\n>\r\n>> older\r\n", "Yes."),
        ("Am 1.12.2026 um 10:00 schrieb Owen:\n> Kommst du?\nJa.\n> Und Mara?\nAuch.\n\n\n\nBis dann\n-- \nMe\nStreet 1", "Ja.\nAuch.\n\nBis dann"),
        ("I have two questions:\n> quoted\nAnswer", "I have two questions:\nAnswer"),
        ("Passt\n\n-----Ursprüngliche Nachricht-----\nVon: Owen\nAlt", "Passt"),
        ("Fine\n\n________________________________\nFrom: Owen\nSent: Tuesday\nOld", "Fine"),
        ("From: my point of view it works", "From: my point of view it works"),
        ("---------- Forwarded message ---------\nFrom: Owen\nDate: Tue\nSubject: Hut\n\nIt has 8 beds", "---------- Forwarded message ---------\nFrom: Owen\nDate: Tue\nSubject: Hut\n\nIt has 8 beds"),
        ("-- \nMe", "--\nMe"), ("", nil), (" \n\n", nil), (">\n", nil),
    ] as [(String, String?)])
    func keepsWhatIsNew(text: String, expected: String?) { #expect(MailBody.written(text) == expected) }

    @Test func cutsOffLongTexts() throws {
        let text = try #require(MailBody.written(String(repeating: "word ", count: 9000)))
        #expect(text.count == MailBody.longest + 1 && text.hasSuffix("…"))
        // None of these may take long.
        for piece in ["<!--", "<", "&", "<blockquote>", "</", "<style>", ">\n", "On 1:\n"] { _ = MailBody.written(MailBody.plain(html: String(repeating: piece, count: 100_000))) }
        for encoding in ["base64", "quoted-printable"] { _ = MailBody.decode(Array(repeating: UInt8(ascii: "="), count: 200_000), encoding) }
    }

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
        // Proton's folder with everything includes spam and the trash.
        let proton = [folder("INBOX"), folder("All Mail", ["\\all"]), folder("Starred", ["\\flagged"]), folder("Sent", ["\\sent"]), folder("Folders", ["\\noselect"]), folder("Folders/Trips")]
        #expect(MailImporter.folders(toRead: proton, hasLabels: false).map(\.folder.name) == ["Sent", "INBOX", "Folders/Trips"])
        #expect(MailImporter.folders(toRead: proton, hasLabels: true).map(\.folder.name) == ["All Mail"])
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

    @Test func knowsWhatIsOnThisComputer() {
        for host in ["127.0.0.1", "127.1.2.3", "localhost", "LocalHost", "::1"] { #expect(MailServer(host: host, port: 1143).isOnThisComputer) }
        for host in ["127.0.0.1.example.com", "128.0.0.1", "127.0.0", "127.0.0.x", "127.0.0.256", "localhost.example.com", "", "10.0.0.1"] { #expect(!MailServer(host: host, port: 1143).isOnThisComputer) }
    }

    @Test func suggestsServers() {
        #expect(MailProvider.server(for: "a@gmail.com") == "imap.gmail.com")
        #expect(MailProvider.server(for: "a@example.org") == "imap.example.org")
        #expect(MailProvider.server(for: "a@exa") == nil)
        #expect(MailProvider.usernames(for: "a@me.com", server: "imap.mail.me.com") == ["a", "a@me.com"])
    }
}

#if os(macOS)
/// The real connection, against small servers on this Mac.
struct NetworkTransportTests {
    @Test(arguments: [LocalMailServer.Encryption.immediate, .onRequest])
    func remembersAServerOnThisMac(encryption: LocalMailServer.Encryption) async throws {
        let server = try LocalMailServer(encryption)
        defer { server.stop() }
        let first = NetworkTransport(MailServer(host: "127.0.0.1", port: server.port))
        try await first.open()
        #expect(try await first.receive()?.starts(with: Data("* OK".utf8)) == true)
        try await first.send(Data("A1 NOOP\r\n".utf8))
        #expect(try await first.receive() == Data("A1 OK encrypted\r\n".utf8))
        try await first.send(Data("A2 LOGOUT\r\n".utf8))
        #expect(try await first.receive() == nil)
        let certificate = try #require(first.certificate)

        let again = NetworkTransport(MailServer(host: "127.0.0.1", port: server.port, certificate: certificate))
        try await again.open()
        again.close()

        let other = NetworkTransport(MailServer(host: "127.0.0.1", port: server.port, certificate: "another"))
        await #expect(throws: MailError.certificateChanged) { try await other.open() }
    }

    @Test(arguments: [LocalMailServer.Encryption.immediate, .onRequest])
    func distrustsAHomemadeCertificateElsewhere(encryption: LocalMailServer.Encryption) async throws {
        let server = try LocalMailServer(encryption)
        defer { server.stop() }
        let transport = NetworkTransport(MailServer(host: "127.0.0.1", port: server.port), isLocal: false)
        await #expect(throws: MailError.untrustedCertificate) { try await transport.open() }
        #expect(transport.certificate == nil)
    }

    @Test func refusesAServerWithoutEncryption() async throws {
        let server = try LocalMailServer(.none)
        defer { server.stop() }
        let transport = NetworkTransport(MailServer(host: "127.0.0.1", port: server.port))
        await #expect(throws: MailError.notEncrypted) { try await transport.open() }
    }

    @Test func keepsToTheChosenEncryption() async throws {
        let immediate = try LocalMailServer(.immediate), onRequest = try LocalMailServer(.onRequest)
        defer {
            immediate.stop()
            onRequest.stop()
        }
        for (server, right, wrong) in [(immediate, MailEncryption.tls, MailEncryption.startTLS), (onRequest, .startTLS, .tls)] {
            let good = NetworkTransport(MailServer(host: "127.0.0.1", port: server.port, encryption: right))
            try await good.open()
            good.close()
            let bad = NetworkTransport(MailServer(host: "127.0.0.1", port: server.port, encryption: wrong))
            await #expect(throws: MailError.notEncrypted) { try await bad.open() }
        }
    }

    @Test func noticesThatNothingIsThere() async throws {
        let transport = NetworkTransport(MailServer(host: "127.0.0.1", port: 1))
        await #expect(throws: MailError.noAnswer) { try await transport.open() }
    }
}

/// Behaves like Proton Mail Bridge as far as encryption goes, with a
/// certificate of its own making.
final class LocalMailServer {
    enum Encryption: String { case immediate, onRequest, none }

    let port: Int
    private let process = Process()
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    init(_ encryption: Encryption) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pem = folder.appending(path: "server.pem").path
        let openssl = Process()
        openssl.executableURL = URL(filePath: "/usr/bin/openssl")
        openssl.arguments = ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-subj", "/CN=127.0.0.1", "-keyout", pem, "-out", pem + ".crt"]
        openssl.standardError = FileHandle.nullDevice
        try openssl.run()
        openssl.waitUntilExit()

        let output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = ["-c", Self.script, encryption.rawValue, pem + ".crt", pem]
        process.standardOutput = output
        try process.run()
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        port = try #require(Int(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func stop() {
        process.terminate()
        try? FileManager.default.removeItem(at: folder)
    }

    private static let script = """
    import socketserver, ssl, sys
    encryption, certificate, key = sys.argv[1:]
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)

    class Client(socketserver.BaseRequestHandler):
        def handle(self):
            try: self.talk()
            except OSError: pass

        def talk(self):
            socket, encrypted = self.request, encryption == "immediate"
            if encrypted: socket = context.wrap_socket(socket, server_side=True)
            socket.sendall(b"* OK ready\\r\\n")
            while True:
                line = b""
                while not line.endswith(b"\\n"):
                    byte = socket.recv(1)
                    if not byte: return
                    line += byte
                tag, command = (line.split() + [b"", b""])[:2]
                if command == b"LOGOUT":
                    if encrypted: socket.unwrap()
                    return
                if command == b"STARTTLS" and encryption == "onRequest":
                    socket.sendall(tag + b" OK Begin TLS negotiation now\\r\\n")
                    socket, encrypted = context.wrap_socket(socket, server_side=True), True
                elif command == b"NOOP":
                    socket.sendall(tag + (b" OK encrypted" if encrypted else b" OK plain") + b"\\r\\n")
                else:
                    socket.sendall(tag + b" BAD what\\r\\n")

    socketserver.ThreadingTCPServer.daemon_threads = True
    server = socketserver.ThreadingTCPServer(("127.0.0.1", 0), Client)
    print(server.server_address[1], flush=True)
    server.serve_forever()
    """
}
#endif
