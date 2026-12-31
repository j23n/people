import Foundation
import Testing
@testable import PeopleImport
@testable import PeopleKit

/// A made-up Messages database with the tables and columns the reader uses.
final class FakeMessages {
    let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).db").path
    let db: Database

    init() throws {
        db = try Database(path: path)
        try db.executeScript("""
        CREATE TABLE message(ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, handle_id INTEGER, date INTEGER, is_from_me INTEGER,
            cache_has_attachments INTEGER DEFAULT 0, item_type INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0, date_edited INTEGER DEFAULT 0, date_retracted INTEGER DEFAULT 0);
        CREATE TABLE handle(ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat(ROWID INTEGER PRIMARY KEY, guid TEXT, style INTEGER, chat_identifier TEXT, display_name TEXT);
        CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
        CREATE TABLE chat_recoverable_message_join(chat_id INTEGER, message_id INTEGER);
        INSERT INTO handle VALUES(1, '+491712345678'), (2, 'hanna@example.com');
        INSERT INTO chat VALUES(1, 'iMessage;-;+491712345678', 45, '+491712345678', ''), (2, 'iMessage;+;chat99', 43, 'chat99', 'Hiking');
        """)
    }

    deinit { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }

    func add(_ row: Int, _ text: String?, body: Data? = nil, chat: Int = 1, handle: Int = 1, fromMe: Bool = false, at date: Date, extra: String = "") throws {
        try db.execute("INSERT INTO message(ROWID, guid, text, attributedBody, handle_id, date, is_from_me) VALUES(?, ?, ?, ?, ?, ?, ?)", [
            SQLValue(row), .text("guid-\(row)"), SQLValue(text), SQLValue(body), SQLValue(handle), .integer(MessagesReader.stamp(date)), SQLValue(fromMe),
        ])
        try db.execute("INSERT INTO chat_message_join VALUES(?, ?)", [SQLValue(chat), SQLValue(row)])
        if !extra.isEmpty { try db.executeScript("UPDATE message SET \(extra) WHERE ROWID = \(row)") }
    }
}

/// The start of a real archive of an attributed string, then the text.
func archived(_ text: String) -> Data {
    var data = Data([0x04, 0x0B]) + Data("streamtyped".utf8) + Data([0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84, 0x12]) + Data("NSAttributedString".utf8)
    data += Data([0x00, 0x84, 0x84, 0x08]) + Data("NSObject".utf8) + Data([0x00, 0x85, 0x92, 0x84, 0x84, 0x84, 0x08]) + Data("NSString".utf8)
    data += Data([0x01, 0x94, 0x84, 0x01, 0x2B])
    let count = text.utf8.count
    data += count < 0x80 ? Data([UInt8(count)]) : Data([0x81, UInt8(count & 0xFF), UInt8(count >> 8)])
    return data + Data(text.utf8) + Data([0x86, 0x84, 0x02, 0x69, 0x49, 0x01, 0x05])
}

struct TypedStreamTests {
    @Test(arguments: ["Hi", "Grüße 👋", String(repeating: "long ", count: 100)]) func readsText(text: String) {
        #expect(TypedStream.text(in: archived(text)) == text)
    }

    @Test func survivesDamage() {
        let good = archived("Hello there")
        for length in 0..<good.count { _ = TypedStream.text(in: good.prefix(length)) }
        #expect(TypedStream.text(in: Data("streamtyped NSString".utf8)) == nil)
        #expect(TypedStream.text(in: Data()) == nil)
    }

    #if os(macOS)
    /// Checks against an archive written by macOS itself. Messages still uses
    /// this old class, which Swift would warn about by name.
    @Test(arguments: ["Hi", "Grüße 👋", String(repeating: "long ", count: 100), String(repeating: "x", count: 70_000)])
    func readsWhatMacOSWrites(text: String) throws {
        let archiver = try #require(NSClassFromString("NSArchiver") as AnyObject?)
        for string in [NSAttributedString(string: text), NSMutableAttributedString(string: text)] {
            let archive = try #require(archiver.perform(NSSelectorFromString("archivedDataWithRootObject:"), with: string)?.takeUnretainedValue() as? Data)
            #expect(TypedStream.text(in: archive) == text)
        }
    }
    #endif
}

struct ImporterTests {
    let messages: FakeMessages
    let callsPath = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).db").path
    let store: PeopleStore
    let now = Date(timeIntervalSince1970: 1_797_930_000)
    let owen = Identity("+491712345678", region: "DE")!

    init() throws {
        messages = try FakeMessages()
        store = try PeopleStore(path: ":memory:", key: nil)
        let calls = try Database(path: callsPath)
        try calls.executeScript("""
        CREATE TABLE ZCALLRECORD(ZUNIQUE_ID TEXT, ZDATE REAL, ZDURATION REAL, ZADDRESS BLOB, ZORIGINATED INTEGER, ZANSWERED INTEGER, ZCALLTYPE INTEGER, ZSERVICE_PROVIDER TEXT);
        INSERT INTO ZCALLRECORD VALUES
            ('a', 800000000, 840, CAST('+491712345678' AS BLOB), 1, 0, 1, 'com.apple.Telephony'),
            ('b', 800001000, 0, '0171 2345678', 0, 0, 1, 'com.apple.Telephony'),
            ('c', 800002000, 60, '+491712345678', 0, 1, 16, 'com.apple.FaceTime'),
            ('d', 800003000, 60, '+491712345678', 0, 1, 1, 'org.example.other');
        """)
    }

    func importer(meetings: [HistoryItem] = []) -> Importer {
        Importer(store: store, region: "DE", messagesPath: messages.path, callsPath: callsPath,
                 contacts: { [ImportedContact(name: "Owen Achebe", identities: [(Identity("0171 2345678", region: "DE")!, "mobile")])] },
                 meetings: { _, _ in ImportedMeetings(items: meetings, names: [:]) })
    }

    @Test func readsDirectAndGroupMessages() throws {
        try messages.add(1, "Hello", at: now - 500)
        try messages.add(2, nil, body: archived("From the archive"), handle: 0, fromMe: true, at: now - 400)
        try messages.add(3, "Hi all", chat: 2, handle: 2, at: now - 300)
        try messages.add(4, "Liked “Hello”", at: now - 200, extra: "associated_message_type = 2001")
        try messages.add(5, nil, at: now - 100, extra: "item_type = 2")
        try messages.add(6, "\u{FFFC}", at: now - 50, extra: "cache_has_attachments = 1")
        let batch = try MessagesReader(path: messages.path, region: "DE").batch(after: 0)
        #expect(batch.cursor == 6)
        #expect(batch.items.map(\.text) == ["Hello", "From the archive", "Hi all", nil])
        #expect(batch.items.map(\.title) == [nil, nil, "Hiking", "Attachment"])
        #expect(batch.items[1].participants == [owen])
        #expect(batch.items[1].direction == .outgoing)
        #expect(batch.items[2].group == "chat99")
        #expect(abs(batch.items[0].date.timeIntervalSince(now - 500)) < 0.001)
    }

    @Test func importingTwiceAddsNothing() throws {
        for row in 1...12 { try messages.add(row, "Message \(row)", at: now - Double(row)) }
        let first = importer().run(now: now)
        #expect(first.newItems == 15, "12 messages and 3 calls")
        #expect(first.problems.isEmpty)
        #expect(importer().run(now: now).newItems == 0)
        try store.setSetting("import.messages", to: 0)
        #expect(importer().run(now: now).newItems == 0, "even when read from the start")
        #expect(try store.people(now: now).map(\.name) == ["Owen Achebe"])
    }

    @Test func followsEditsAndDeletions() throws {
        try messages.add(1, "Meet at six", at: now - 500)
        try messages.add(2, "Delete me", at: now - 400)
        try messages.add(3, "Unsend me", at: now - 300)
        try messages.add(4, "Removed by macOS to save space", at: now - 200)
        _ = importer().run(now: now)
        try messages.db.executeScript("""
        UPDATE message SET text = 'Meet at seven', date_edited = \(MessagesReader.stamp(now + 10)) WHERE ROWID = 1;
        DELETE FROM chat_message_join WHERE message_id IN (2, 4);
        INSERT INTO chat_recoverable_message_join VALUES(1, 2);
        UPDATE message SET date_retracted = 1 WHERE ROWID = 3;
        DELETE FROM message WHERE ROWID = 4;
        """)
        _ = importer().run(now: now + 60)
        #expect(try store.history.search("seven").count == 1)
        #expect(try store.history.search("six").isEmpty)
        #expect(try store.history.search("delete").isEmpty && store.history.search("unsend").isEmpty)
        #expect(try store.history.search("space").count == 1)
    }

    /// Versions of the app before this one didn't keep events without guests.
    @Test func readsTheWholeCalendarAgainAfterAnUpdate() throws {
        final class Starts: @unchecked Sendable { var dates: [Date] = [] }
        let starts = Starts()
        let importer = Importer(store: store, region: "DE", messagesPath: messages.path, callsPath: callsPath, contacts: { [] },
                                meetings: { start, _ in starts.dates.append(start); return ImportedMeetings(items: [], names: [:]) })
        try store.setSetting("import.calendarAt", to: now)
        for _ in 1...2 { _ = importer.run(now: now) }
        #expect(starts.dates.map { now.timeIntervalSince($0) > 3 * 365 * 86400 } == [true, false])
    }

    @Test func readsCalls() throws {
        let calls = try CallsReader(path: callsPath, region: "DE").calls()
        #expect(calls.map(\.channel) == [.phone, .phone, .facetimeAudio])
        #expect(calls.map(\.missed) == [false, true, false])
        #expect(calls.map(\.direction) == [.outgoing, .incoming, .incoming])
        #expect(calls.allSatisfy { $0.participants == [owen] })
    }

    @Test func cancelledMeetingsDisappear() throws {
        let meeting = HistoryItem(id: "m", channel: .meeting, direction: .none, date: now - 3600, participants: [owen], title: "Budget review", duration: 1800)
        _ = importer(meetings: [meeting]).run(now: now)
        #expect(try store.history.search("budget").count == 1)
        _ = importer().run(now: now)
        #expect(try store.history.search("budget").isEmpty)
    }

    @Test func cancelledEventsAheadDisappear() throws {
        let event = HistoryItem(id: "e", channel: .meeting, direction: .none, date: now + 86400, participants: [], title: "Dentist", duration: 1800)
        _ = importer(meetings: [event]).run(now: now)
        #expect(try store.agenda(now: now).events.map(\.title) == ["Dentist"])
        _ = importer().run(now: now)
        #expect(try store.agenda(now: now).events.isEmpty)
    }

    /// They were never in Apple's calendar.
    @Test func eventsFromDaysStay() throws {
        let series = StableID.make("calendar", "a@days")
        func event(_ id: String) -> HistoryItem { HistoryItem(id: id, channel: .meeting, direction: .none, date: now - 3600, participants: [], title: "Dinner", duration: 1800, series: series) }
        try store.history.save([event("days:event:a")])
        _ = importer(meetings: [event("apple")]).run(now: now)
        #expect(try store.history.search("dinner").map(\.id) == ["days:event:a"])
    }

    @Test func excludedPeopleAreNeverRead() throws {
        try messages.add(1, "Hello", at: now)
        try store.exclude(owen)
        #expect(importer().run(now: now).newItems == 0)
    }

    @Test func missingAccessIsReportedPerSource() throws {
        var importer = importer()
        importer.messagesPath = "/nowhere/chat.db"
        let report = importer.run(now: now)
        #expect(report.problems == [.messages: .notAllowed])
        #expect(report.newItems == 3)
    }

    @Test func coverageCountsMatchedAndReadable() throws {
        try messages.add(1, "Hello", at: now)
        try messages.add(2, nil, at: now)
        _ = importer().run(now: now)
        let coverage = try Coverage(store: store, since: now - 86400)
        #expect(coverage.total == 2 && coverage.matched == 2 && coverage.both == 1)
        #expect(coverage.percent(coverage.both) == "50%")
    }
}

struct ReachingTests {
    @Test func linksNeverCarryText() throws {
        let store = try PeopleStore(path: ":memory:", key: nil)
        let id = try store.addPerson(named: "Owen Achebe", identities: [Identity("+491712345678", region: "DE")!, Identity(.email, "owen@example.com"), Identity(.linkedin, "owen-achebe")])
        let person = try #require(try store.graph().person(id))
        let options = Reaching.messageOptions(for: person, lastUsed: .signal)
        #expect(options.map(\.channel) == [.signal, .message, .email, .linkedin])
        #expect(options.compactMap(\.url?.absoluteString) == ["sgnl://signal.me/#p/+491712345678", "https://www.linkedin.com/in/owen-achebe/"])
        #expect(Reaching.callOptions(for: person, lastUsed: nil).compactMap(\.url?.absoluteString) == ["tel:+491712345678", "facetime://+491712345678", "facetime-audio://+491712345678"])
    }

    @Test func eachAccountOpensInItsOwnApps() {
        func links(_ identity: Identity) -> [String] { Reaching.options(for: identity).compactMap(\.link?.absoluteString) }
        #expect(links(Identity(.phone, "+491712345678")) == ["sms:+491712345678", "tel:+491712345678"])
        #expect(links(Identity(.phone, "110")) == ["tel:110"])
        #expect(links(Identity(.email, "owen@example.com")) == ["mailto:owen@example.com"])
        #expect(links(Identity(.linkedin, "owen-achebe")) == ["https://www.linkedin.com/in/owen-achebe/"])
        #expect(links(Identity(.signal, "5d0a2c1e-7f43-4b7e-9a51-3c8e6f20b914")).isEmpty)
    }

    @Test func iconsShowOneWayPerApp() throws {
        let store = try PeopleStore(path: ":memory:", key: nil)
        let old = Identity("+491712345678", region: "DE")!, new = Identity("+491719999999", region: "DE")!, email = Identity(.email, "owen@example.com")
        let owen = try store.addPerson(named: "Owen Achebe", identities: [old, new, email, Identity(.linkedin, "owen-achebe")])
        let writer = try store.addPerson(named: "Only Email", identities: [Identity(.email, "only@example.com")])
        func ways(_ person: EntityID) throws -> [String] { try store.ways(now: Date(timeIntervalSince1970: 1000))[person]?.compactMap(\.link?.absoluteString) ?? [] }
        #expect(try ways(owen) == ["sms:+491712345678", "tel:+491712345678", "mailto:owen@example.com", "https://www.linkedin.com/in/owen-achebe/"])
        #expect(try ways(writer) == ["mailto:only@example.com"])

        func item(_ id: String, _ channel: Channel, _ who: Identity, at: Double, group: String? = nil) -> HistoryItem {
            HistoryItem(id: id, channel: channel, direction: .incoming, date: Date(timeIntervalSince1970: at), participants: [who], group: group)
        }
        try store.history.save([item("1", .message, old, at: 100), item("2", .message, new, at: 200), item("3", .phone, old, at: 300), item("4", .facetimeAudio, email, at: 400),
                                item("5", .signal, new, at: 500, group: "hiking"), item("6", .phone, new, at: 2000)])
        store.didChange()
        #expect(try ways(owen) == ["sms:+491719999999", "tel:+491712345678", "facetime://owen@example.com", "mailto:owen@example.com", "https://www.linkedin.com/in/owen-achebe/"])
        try store.history.save([item("7", .signal, new, at: 600)])
        store.didChange()
        #expect(try ways(owen).contains("sgnl://signal.me/#p/+491719999999"))
    }

    @Test func findsLinkedInNames() {
        #expect(Reaching.linkedInProfile("https://www.linkedin.com/in/Owen-Achebe/?x=1") == "owen-achebe")
        #expect(Reaching.linkedInProfile("https://example.com") == nil)
    }
}
