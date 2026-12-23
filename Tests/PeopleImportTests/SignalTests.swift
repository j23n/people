import Foundation
import Testing
@testable import PeopleImport
@testable import PeopleKit

private let myAccount = "00000000-0000-4000-8000-000000000001"
private let maraAccount = "0a1b2c3d-0000-4000-8000-0000000000aa"
private let ownerAccount = "0a1b2c3d-0000-4000-8000-0000000000bb"
private let me = SignalAccount(number: "+12025550100", aci: myAccount)
private let mara = Identity(.phone, "+12025550101"), hidden = Identity(.signal, ownerAccount)
private let now = Date(timeIntervalSince1970: 1_798_000_000)
/// When the made-up messages were sent, in milliseconds.
private let start = 1_797_900_000_000

private let picture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

/// The app, with a shell script in place of signal-cli.
private final class SignalSetup {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("signal-\(UUID().uuidString)")
    let store: PeopleStore
    let importer: SignalImporter
    var dataFolder: URL { folder.appendingPathComponent("keys") }
    private var release: URL { folder.appendingPathComponent("Cellar/signal-cli/1.0") }
    private var script: URL { release.appendingPathComponent("bin/signal-cli") }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try PeopleStore(path: folder.appendingPathComponent("people.db").path, key: nil)
        let script = folder.appendingPathComponent("Cellar/signal-cli/1.0/bin/signal-cli")
        importer = SignalImporter(store: store, dataFolder: folder.appendingPathComponent("keys")) {
            FileManager.default.isExecutableFile(atPath: script.path) ? script : nil
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// `cases` are what the script does for each command.
    func install(_ cases: [String: String]) throws {
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body = """
        #!/bin/sh
        echo "$@" >> "\(folder.path)/log"
        data="$2"
        for word in "$@"; do case "$word" in
        \(cases.map { "\($0.key)) \($0.value)\nexit ;;" }.sorted().joined(separator: "\n"))
        esac; done
        exit 9
        """
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    /// What the script prints. A file, so nothing in it has to be escaped.
    func printing(_ text: String) throws -> String {
        let file = folder.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: file)
        return "cat '\(file.path)'"
    }

    var log: String { (try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? "" }

    @discardableResult
    func receive(_ envelope: String, at time: Date = now) throws -> Int {
        try importer.save(try #require(JSONDecoder().decode(SignalReceived.self, from: Data("{\"envelope\":{\(envelope)}}".utf8)).envelope), me: me, now: time)
    }

    var items: [HistoryItem] {
        get throws { try store.db.query("SELECT \(HistoryStore.columns) FROM items ORDER BY at, id") { HistoryStore.item($0) } }
    }

    func export(_ lines: [String], name: String = "signal-export-2026-12-22", first: String = #"{"version":"1","backupTimeMs":"1797900000000"}"#) throws -> SignalExportFolder {
        let export = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: export, withIntermediateDirectories: true)
        try Data(([first] + lines).joined(separator: "\n").utf8).write(to: export.appendingPathComponent("main.jsonl"))
        try Data("{}".utf8).write(to: export.appendingPathComponent("metadata.json"))
        return try SignalExportFolder(export)
    }
}

// What signal-cli prints for a message from Mara, one from me to Mara, and one
// from someone who hides their number.
private let fromMara = #""sourceNumber":"+12025550101","sourceUuid":"\#(maraAccount)","sourceName":"Mara""#
private let fromHidden = #""sourceNumber":null,"sourceUuid":"\#(ownerAccount)","sourceName":"Noa""#
private func message(_ from: String, _ offset: Int, _ text: String, _ extra: String = "") -> String {
    #"\#(from),"dataMessage":{"timestamp":\#(start + offset),"message":"\#(text)","expiresInSeconds":0,"viewOnce":false\#(extra)}"#
}
private func sent(_ offset: Int, _ text: String, to: String = maraAccount, number: String = #""+12025550101""#, _ extra: String = "") -> String {
    #""sourceNumber":"+12025550100","sourceUuid":"\#(myAccount)","syncMessage":{"sentMessage":{"destinationNumber":\#(number),"destinationUuid":"\#(to)","timestamp":\#(start + offset),"message":"\#(text)"\#(extra)}}"#
}
private let hiking = #","groupInfo":{"groupId":"R1==","groupName":"Hiking","type":"DELIVER"}"#

/// More than fits an `Int`, as about half of them are.
private let callID = "18446744073709551611"
private func offer(_ from: String, _ offset: Int, _ id: String = callID) -> String {
    #"\#(from),"timestamp":\#(start + offset),"callMessage":{"offerMessage":{"id":\#(id),"type":"AUDIO_CALL","opaque":"AA=="},"iceUpdateMessages":[]}"#
}
private func hangup(_ from: String, _ offset: Int, _ type: String, _ id: String = callID) -> String {
    #"\#(from),"timestamp":\#(start + offset),"callMessage":{"hangupMessage":{"id":\#(id),"type":"\#(type)","deviceId":1}}"#
}
/// What the patched signal-cli prints.
private func callEvent(_ offset: Int, _ direction: String, _ event: String, _ id: String = callID, to: String = #","recipientNumber":"+12025550101","recipientUuid":"\#(maraAccount)""#) -> String {
    #""sourceNumber":"+12025550100","sourceUuid":"\#(myAccount)","timestamp":\#(start + offset),"syncMessage":{"callEvent":{"id":\#(id),"timestamp":\#(start + offset),"type":"AUDIO_CALL","direction":"\#(direction)","event":"\#(event)"\#(to)}}"#
}

struct SignalReceiveTests {
    private let signal: SignalSetup
    init() throws { signal = try SignalSetup() }

    @Test func savesBothSides() throws {
        #expect(try signal.receive(message(fromMara, 0, "Dinner on Friday?")) == 1)
        #expect(try signal.receive(sent(1000, "Yes!")) == 1)
        let items = try signal.items
        #expect(items.map(\.text) == ["Dinner on Friday?", "Yes!"])
        #expect(items.map(\.direction) == [.incoming, .outgoing])
        #expect(items.allSatisfy { $0.participants == [mara] && $0.channel == .signal && $0.group == nil })
        #expect(items[0].date == Date(timeIntervalSince1970: Double(start) / 1000))
        // Handed over again, for example because the app was stopped.
        #expect(try signal.receive(message(fromMara, 0, "Dinner on Friday?")) == 0)
        #expect(try signal.items.count == 2)
    }

    @Test func neverSavesWhatShouldNotLast() throws {
        try signal.receive(#"\#(fromMara),"dataMessage":{"timestamp":\#(start),"message":"Gone soon","expiresInSeconds":3600}"#)
        try signal.receive(#"\#(fromMara),"dataMessage":{"timestamp":\#(start),"message":null,"viewOnce":true,"attachments":[{"contentType":"image/jpeg"}]}"#)
        try signal.receive(sent(1, "Gone soon", #","expiresInSeconds":60"#))
        try signal.receive(#"\#(fromMara),"dataMessage":{"timestamp":\#(start + 2),"message":"In a group","expiresInSeconds":5\#(hiking)}"#)
        // An edit must not bring one back either.
        try signal.receive(#"\#(fromMara),"editMessage":{"targetSentTimestamp":\#(start),"dataMessage":{"timestamp":\#(start + 9),"message":"Gone later","expiresInSeconds":3600}}"#)
        #expect(try signal.items.isEmpty)
    }

    @Test func leavesOutWhatIsNoMessage() throws {
        try signal.receive(#"\#(fromMara),"dataMessage":{"timestamp":\#(start),"message":null,"reaction":{"emoji":"👍"}}"#)
        try signal.receive(#"\#(fromMara),"typingMessage":{"action":"STARTED"}"#)
        try signal.receive(#"\#(fromMara),"receiptMessage":{"when":\#(start)}"#)
        try signal.receive(#""sourceNumber":"+12025550100","sourceUuid":"\#(myAccount)","syncMessage":{}"#)
        try signal.receive(sent(5, "Buy milk", to: myAccount, number: #""+12025550100""#))
        #expect(try signal.items.isEmpty)
    }

    @Test func namesWhatHasNoText() throws {
        try signal.receive(#"\#(fromMara),"dataMessage":{"timestamp":\#(start),"message":null,"attachments":[{"contentType":"image/jpeg"}]}"#)
        try signal.receive(#"\#(fromMara),"dataMessage":{"timestamp":\#(start + 1),"attachments":[{"contentType":"audio/aac","isVoiceNote":true}]}"#)
        try signal.receive(#"\#(fromMara),"dataMessage":{"timestamp":\#(start + 2),"sticker":{"packId":"a","stickerId":1}}"#)
        #expect(try signal.items.map(\.title) == ["Attachment", "Voice message", "Sticker"])
    }

    @Test func groupsAreNotDirectContact() throws {
        try signal.receive(message(fromMara, 0, "Who brings snacks?", hiking))
        try signal.receive(#""sourceUuid":"\#(myAccount)","syncMessage":{"sentMessage":{"timestamp":\#(start + 1),"message":"Me"\#(hiking)}}"#)
        let items = try signal.items
        #expect(items.map(\.group) == ["signal:R1==", "signal:R1=="])
        #expect(items.map(\.title) == ["Hiking", "Hiking"])
        #expect(items.map(\.participants) == [[mara], []])
        #expect(try signal.store.history.latestDirect().isEmpty)
    }

    @Test func followsEditsAndDeletions() throws {
        func edit(_ target: Int, _ time: Int, _ text: String) -> String {
            #"\#(fromMara),"editMessage":{"targetSentTimestamp":\#(start + target),"dataMessage":{"timestamp":\#(start + time),"message":"\#(text)"}}"#
        }
        try signal.receive(message(fromMara, 0, "At 6"))
        try signal.receive(edit(0, 100, "At 7"))
        // The next edit refers to the one before it.
        try signal.receive(edit(100, 200, "At 8"))
        #expect(try signal.items.map(\.text) == ["At 8"])
        #expect(try signal.items[0].date == SignalImporter.date(start))
        // Nobody else's message has the same time by accident.
        try signal.receive(#"\#(fromHidden),"dataMessage":{"timestamp":\#(start + 300),"remoteDelete":{"targetTimestamp":\#(start)}}"#)
        #expect(try signal.items.count == 1)
        try signal.receive(#"\#(fromMara),"dataMessage":{"timestamp":\#(start + 300),"remoteDelete":{"targetTimestamp":\#(start + 200)}}"#)
        #expect(try signal.items.isEmpty)
        // An edit of a message that isn't here doesn't add it.
        try signal.receive(edit(50, 400, "Late"))
        #expect(try signal.items.isEmpty)
    }

    @Test func groupAdminsCanDelete() throws {
        try signal.receive(message(fromMara, 0, "Spam", hiking))
        try signal.receive(#"\#(fromHidden),"dataMessage":{"timestamp":\#(start + 1),"adminDelete":{"targetAuthorUuid":"\#(maraAccount)","targetTimestamp":\#(start)}\#(hiking)}"#)
        #expect(try signal.items.isEmpty)
    }

    @Test func fillsInMentions() throws {
        try signal.receive(message(fromHidden, 0, "Hi"))
        try signal.receive(message(fromMara, 1, "👋 \u{FFFC} and \u{FFFC}, ask \u{FFFC}", #","mentions":[{"uuid":"\#(ownerAccount)","start":3,"length":1},{"uuid":"\#(myAccount)","start":9,"length":1},{"number":"+12025550177","start":16,"length":1}]"#))
        #expect(try signal.items.last?.text == "👋 @Noa and @you, ask @+12025550177")
        #expect(SignalImporter.fill("x", mentions: [(5, 1, "A"), (0, 9, "B"), (-1, 1, "C")]) == "x")
    }

    @Test func hiddenNumbersMoveOnceKnown() throws {
        try signal.receive(message(fromHidden, 0, "It’s Noa"))
        #expect(try signal.items[0].participants == [hidden])
        signal.store.didChange()
        #expect(try signal.store.graph().name(of: hidden) == "Noa")
        let person = try signal.store.addPerson(named: "Noa Levi", identities: [hidden])
        try signal.receive(#""sourceNumber":"+12025550123","sourceUuid":"\#(ownerAccount)","sourceName":"Noa","dataMessage":{"timestamp":\#(start + 1),"message":"New phone"}"#)
        let number = Identity(.phone, "+12025550123")
        #expect(try signal.items.map(\.participants) == [[number], [number]])
        #expect(try signal.store.graph().owner(of: number) == person)
        // Hidden again. It is still the same person.
        try signal.receive(message(fromHidden, 2, "Hi"))
        #expect(try signal.items.last?.participants == [number])
    }

    @Test func callsAreMissedUntilAnswered() throws {
        #expect(try signal.receive(offer(fromMara, 0)) == 1)
        let missed = try #require(try signal.items.first)
        #expect(missed.channel == .signalCall && missed.direction == .incoming && missed.missed && missed.participants == [mara])
        #expect(missed.date == SignalImporter.date(start))
        #expect(try signal.store.history.latestDirect().isEmpty)
        // They gave up, or someone else claims to know about it.
        try signal.receive(hangup(fromMara, 10, "NORMAL"))
        try signal.receive(hangup(fromHidden, 10, "ACCEPTED"))
        #expect(try signal.items == [missed])
        #expect(try signal.receive(hangup(fromMara, 20, "ACCEPTED")) == 0)
        #expect(try signal.items.map(\.missed) == [false])
        #expect(try signal.store.history.latestDirect()[mara]?.channel == .signalCall)
        // The end of the call, and the start handed over again.
        try signal.receive(hangup(fromMara, 9000, "NORMAL"))
        #expect(try signal.receive(offer(fromMara, 0)) == 0)
        #expect(try signal.items.map(\.missed) == [false])
        #expect(try signal.items[0].date == missed.date)
        // One that isn't here isn't made up.
        try signal.receive(hangup(fromMara, 9000, "ACCEPTED", "5"))
        #expect(try signal.items.count == 1)
    }

    @Test func readsCallsYouMake() throws {
        #expect(try signal.receive(callEvent(0, "OUTGOING", "ACCEPTED")) == 1)
        #expect(try signal.receive(callEvent(1000, "OUTGOING", "NOT_ACCEPTED", "7")) == 1)
        let items = try signal.items
        #expect(items.map(\.direction) == [.outgoing, .outgoing] && items.map(\.missed) == [false, true])
        #expect(items.allSatisfy { $0.channel == .signalCall && $0.participants == [mara] })
        // The phone reports calls to you as well.
        try signal.receive(offer(fromMara, 2000, "8"))
        #expect(try signal.receive(callEvent(2500, "INCOMING", "ACCEPTED", "8")) == 0)
        #expect(try signal.items.last?.missed == false)
        #expect(try signal.items.last?.date == SignalImporter.date(start + 2000))
        // Group calls, and what isn't about answering.
        try signal.receive(callEvent(3000, "OUTGOING", "ACCEPTED", "9", to: #","groupId":"R1==""#))
        try signal.receive(callEvent(3000, "OUTGOING", "DELETE", "7"))
        try signal.receive(callEvent(3000, "INCOMING", "OBSERVED", "10"))
        #expect(try signal.items.count == 3)
    }

    @Test func leavesOutPeopleWhoAreExcluded() throws {
        try signal.store.exclude(mara)
        #expect(try signal.receive(offer(fromMara, 0)) == 0)
        #expect(try signal.receive(callEvent(0, "OUTGOING", "ACCEPTED")) == 0)
        #expect(try signal.receive(message(fromMara, 0, "Hello")) == 0)
        #expect(try signal.items.isEmpty)
    }
}

// Lines of an export. Accounts are 16 bytes in base64 there.
private func bytes(_ account: String) -> String { withUnsafeBytes(of: UUID(uuidString: account)!.uuid) { Data($0).base64EncodedString() } }
private let people = [
    #"{"account":{"givenName":"Me"}}"#,
    #"{"recipient":{"id":"1","self":{}}}"#,
    #"{"recipient":{"id":"2","contact":{"aci":"\#(bytes(maraAccount))","e164":"12025550101","profileGivenName":"Mara"}}}"#,
    #"{"recipient":{"id":"3","contact":{"aci":"\#(bytes(ownerAccount))","profileGivenName":"Noa","profileFamilyName":"L"}}}"#,
    #"{"recipient":{"id":"4","group":{"snapshot":{"title":{"title":"Hiking"},"members":[{"userId":"\#(bytes(maraAccount))"},{"userId":"\#(bytes(myAccount))"}]}}}}"#,
    #"{"chat":{"id":"12","recipientId":"2"}}"#, #"{"chat":{"id":"13","recipientId":"3"}}"#, #"{"chat":{"id":"14","recipientId":"4"}}"#,
]
private func line(_ chat: Int, _ author: Int, _ offset: Int, _ content: String, _ extra: String = "") -> String {
    #"{"chatItem":{"chatId":"\#(chat)","authorId":"\#(author)","dateSent":"\#(start + offset)","\#(author == 1 ? "outgoing" : "incoming")":{},\#(content)\#(extra)}}"#
}
private func text(_ text: String) -> String { #""standardMessage":{"text":{"body":"\#(text)"}}"# }

private func call(_ chat: Int, _ offset: Int, _ state: String, _ direction: String = "INCOMING", id: String? = callID) -> String {
    let id = id.map { #""callId":"\#($0)","# } ?? ""
    return #"{"chatItem":{"chatId":"\#(chat)","authorId":"2","dateSent":"\#(start + offset)","directionless":{},"updateMessage":{"individualCall":{\#(id)"type":"AUDIO_CALL","direction":"\#(direction)","state":"\#(state)","startedCallTimestamp":"\#(start + offset)"}}}}"#
}

struct SignalExportTests {
    private let signal: SignalSetup
    init() throws { signal = try SignalSetup() }

    @Test func addsHistoryOnce() throws {
        let export = try signal.export(people + [
            line(12, 2, 0, text("Dinner on Friday?")), line(12, 1, 1000, text("Yes!")), line(13, 3, 2000, text("Hello")),
            line(14, 2, 3000, text("Snacks?")), line(14, 1, 4000, #""standardMessage":{"attachments":[{"pointer":{}}]}"#),
            line(12, 2, 5000, #""standardMessage":{"attachments":[{"flag":"VOICE_MESSAGE"}]}"#),
        ])
        #expect(try signal.importer.importHistory(from: export).added == 6)
        let items = try signal.items
        #expect(items.map(\.text) == ["Dinner on Friday?", "Yes!", "Hello", "Snacks?", nil, nil])
        #expect(items.map(\.participants) == [[mara], [mara], [hidden], [mara], [], [mara]])
        #expect(items.map(\.title) == [nil, nil, nil, "Hiking", "Hiking", "Voice message"])
        #expect(items[3].group != nil && items[3].group == items[4].group)
        let again = try signal.importer.importHistory(from: export)
        #expect(again == .init(added: 0, known: 6, unreadable: 0))
        #expect(try signal.items == items)
        #expect(try signal.importer.summary() == SignalSummary(count: 6, oldest: SignalImporter.date(start)))
    }

    @Test func overlapsWithReceivedMessages() throws {
        try signal.receive(message(fromMara, 0, "Dinner on Friday?"))
        try signal.receive(sent(1000, "Yes!"))
        try signal.receive(message(fromMara, 3000, "Snacks?", hiking))
        try signal.store.setSetting("signal.groups", to: [
            SignalImporter.KnownGroup(id: "OLD=", name: "Hiking", members: [ownerAccount]),
            SignalImporter.KnownGroup(id: "R1==", name: "Hiking", members: [maraAccount, myAccount]),
        ])
        let export = try signal.export(people + [
            line(12, 2, 0, text("Dinner on Friday?")), line(12, 1, 1000, text("Yes!")), line(14, 2, 2000, text("Older")), line(14, 2, 3000, text("Snacks?")),
        ])
        #expect(try signal.importer.importHistory(from: export) == .init(added: 1, known: 3, unreadable: 0))
        #expect(try signal.items.compactMap(\.group) == ["signal:R1==", "signal:R1=="])
        // And the other way round.
        #expect(try signal.receive(message(fromMara, 2000, "Older", hiking)) == 0)
    }

    @Test func addsCallsOnce() throws {
        let export = try signal.export(people + [
            call(12, 0, "ACCEPTED", "OUTGOING"), call(12, 1000, "NOT_ACCEPTED", "OUTGOING", id: "7"), call(13, 2000, "MISSED", id: nil), call(13, 3000, "ACCEPTED", id: "0"),
            line(12, 2, 4000, text("Sorry, I was out")), #"{"chatItem":{"chatId":"14","dateSent":"\#(start)","directionless":{},"updateMessage":{"groupCall":{"callId":"9","state":"JOINED"}}}}"#,
        ])
        #expect(try signal.importer.importHistory(from: export) == .init(added: 1, calls: 4))
        let items = try signal.items.filter { $0.channel == .signalCall }
        #expect(items.map(\.direction) == [.outgoing, .outgoing, .incoming, .incoming])
        #expect(items.map(\.missed) == [false, true, true, false])
        #expect(items.map(\.participants) == [[mara], [mara], [hidden], [hidden]])
        #expect(try signal.importer.summary() == SignalSummary(count: 1, calls: 4, oldest: SignalImporter.date(start)))
        #expect(try signal.importer.importHistory(from: export) == .init(known: 5))
        // Neither do they arrive a second time.
        #expect(try signal.receive(callEvent(0, "OUTGOING", "ACCEPTED")) == 0)
        try signal.importer.unlink(deletingMessages: true)
        #expect(try signal.items.isEmpty)
    }

    @Test func callsOverlapWithReceivedOnes() throws {
        try signal.receive(offer(fromMara, 0))
        try signal.receive(offer(fromMara, 5000, "8"))
        try signal.receive(hangup(fromMara, 5100, "ACCEPTED", "8"))
        let export = try signal.export(people + [call(12, 300, "ACCEPTED"), call(12, 5000, "MISSED", id: "8")])
        #expect(try signal.importer.importHistory(from: export) == .init(known: 2))
        #expect(try signal.items.map(\.missed) == [false, false])
        #expect(try signal.items[0].date == SignalImporter.date(start))
    }

    @Test func leavesOutExcludedCalls() throws {
        try signal.store.exclude(mara)
        #expect(try signal.importer.importHistory(from: signal.export(people + [call(12, 0, "ACCEPTED")])) == .init())
    }

    @Test func leavesOutWhatShouldNotLast() throws {
        let export = try signal.export(people + [
            line(12, 2, 0, text("Gone soon"), #","expiresInMs":"60000""#), line(12, 2, 1, #""viewOnceMessage":{}"#),
            line(12, 2, 2, #""updateMessage":{"simpleUpdate":{"type":"JOINED_SIGNAL"}}"#), line(12, 2, 3, text("An old text"), #","sms":true"#),
            #"{"chatItem":{"chatId":"12","authorId":"2","dateSent":"\#(start)","directionless":{},"updateMessage":{}}}"#,
        ])
        #expect(try signal.importer.importHistory(from: export) == .init())
    }

    @Test func readsEditsDeletionsAndMentions() throws {
        try signal.receive(message(fromMara, 0, "At 6"))
        try signal.receive(message(fromMara, 9000, "Deleted since"))
        let edited = line(12, 2, 500, text("At 7"), #","revisions":[\#(line(12, 2, 0, text("At 6")).dropFirst(12).dropLast(1))]"#)
        let export = try signal.export(people + [
            edited, line(12, 2, 9000, #""remoteDeletedMessage":{}"#),
            line(14, 2, 10_000, #""standardMessage":{"text":{"body":"Hi \#u{FFFC}!","bodyRanges":[{"start":3,"length":1,"mentionAci":"\#(bytes(ownerAccount))"}]}}"#),
        ])
        try signal.importer.importHistory(from: export)
        #expect(try signal.items.map(\.text) == ["At 7", "Hi @Noa L!"])
    }

    @Test func skipsWhatItCannotRead() throws {
        let export = try signal.export(people + ["not json", #"{"chatItem":{"chatId":{}}}"#, #"{"somethingNew":{"a":1}}"#, line(12, 2, 0, text("Still here"))])
        #expect(try signal.importer.importHistory(from: export) == .init(added: 1, known: 0, unreadable: 2))
    }

    @Test func rejectsOtherFiles() throws {
        #expect(throws: SignalError.notAnExport) { try SignalExportFolder(signal.folder) }
        let other = try signal.export([], name: "other", first: #"{"a":1}"#), empty = try signal.export([], name: "empty", first: "")
        #expect(throws: SignalError.notAnExport) { try signal.importer.importHistory(from: other) }
        #expect(throws: SignalError.notAnExport) { try signal.importer.importHistory(from: empty) }
    }

    @Test func deletesOnlyWhatSignalWrote() throws {
        let files = FileManager.default, export = try signal.export([])
        // Choosing the folder it was saved in works too.
        #expect(try SignalExportFolder(signal.folder).folder.lastPathComponent == export.folder.lastPathComponent)
        let mine = export.folder.appendingPathComponent("mine.txt")
        try Data("a".utf8).write(to: mine)
        try export.delete()
        #expect(try files.contentsOfDirectory(atPath: export.folder.path) == ["mine.txt"])
        try files.removeItem(at: mine)
        try export.delete()
        #expect(!files.fileExists(atPath: export.folder.path))
    }

    @Test func putsLinesBackTogether() {
        var lines = LineSplitter(), found: [String] = []
        for part in ["a", "b\nc", "\n\n", "é\nlast"] { lines.add(Data(part.utf8)) { found.append(String(decoding: $0, as: UTF8.self)) } }
        lines.finish { found.append(String(decoding: $0, as: UTF8.self)) }
        #expect(found == ["ab", "c", "é", "last"])
    }
}

struct SignalToolTests {
    private let signal: SignalSetup
    init() throws { signal = try SignalSetup() }

    private func link() async throws {
        try signal.install([
            "link": "mkdir -p \"$data/data\"; echo 'sgnl://linkdevice?uuid=a&pub_key=b'; echo 'Associated with: +12025550100'",
            "listAccounts": try signal.printing(#"[{"number":"+12025550100","aci":"\#(myAccount)"}]"#),
        ])
        #expect(try await signal.importer.link(name: "Mac", now: now) { _ in } == me)
    }

    @Test func linksAndReads() async throws {
        #expect(!signal.importer.isInstalled)
        await #expect(throws: SignalError.notInstalled) { try await signal.importer.update() }
        let shown = Lines()
        try signal.install([
            "link": "mkdir -p \"$data/data\"; echo 'sgnl://linkdevice?uuid=a&pub_key=b'; echo 'Associated with: +12025550100'",
            "listAccounts": try signal.printing(#"[{"number":"+12025550100","aci":"\#(myAccount)"}]"#),
        ])
        #expect(try await signal.importer.link(name: "Mac", now: now) { shown.add($0) } == me)
        #expect(shown.all == ["sgnl://linkdevice?uuid=a&pub_key=b"])
        #expect(FileManager.default.fileExists(atPath: signal.dataFolder.appendingPathComponent("data").path))

        let lines = [message(fromMara, 0, "Hi"), "", sent(1, "Hello")].map { $0.isEmpty ? "not json" : "{\"envelope\":{\($0)},\"account\":\"+12025550100\"}" }
        try signal.install([
            "receive": try signal.printing(lines.joined(separator: "\n") + "\n"),
            "listContacts": try signal.printing(#"[{"number":null,"uuid":"\#(ownerAccount)","name":"","profile":{"givenName":"Noa","familyName":null}}]"#),
            "listGroups": try signal.printing(#"[{"id":"R1==","name":"Hiking","members":[{"uuid":"\#(maraAccount)"}]}]"#),
        ])
        #expect(try await signal.importer.update(now: now) == 2)
        #expect(try signal.items.map(\.text) == ["Hi", "Hello"])
        #expect(try signal.store.setting("signal.groups") == [SignalImporter.KnownGroup(id: "R1==", name: "Hiking", members: [maraAccount])])
        #expect(try signal.store.history.names()[hidden] == "Noa")
        #expect(try await signal.importer.update(now: now) == 0)
        #expect(try signal.importer.summary() == SignalSummary(count: 2, oldest: SignalImporter.date(start), linkedAt: now, updatedAt: now))
        #expect(!signal.log.contains("send"))
        #expect(signal.log.contains("--ignore-attachments"))
    }

    @Test func readsThePhotosOfPeopleYouKnow() async throws {
        try await link()
        let stranger = "0a1b2c3d-0000-4000-8000-0000000000cc", avatars = signal.dataFolder.appendingPathComponent("avatars")
        try FileManager.default.createDirectory(at: avatars, withIntermediateDirectories: true)
        for name in ["contact-+12025550101", "profile-+12025550101", "profile-\(stranger)"] { try picture.write(to: avatars.appendingPathComponent(name)) }
        let line = message(fromMara, 0, "Hi")
        try signal.install([
            "receive": try signal.printing("{\"envelope\":{\(line)}}\n"), "listGroups": "echo '[]'",
            "listContacts": try signal.printing(#"[{"number":"+12025550101","uuid":"\#(maraAccount)","name":"Mara"},{"number":null,"uuid":"\#(stranger)","name":"Someone"}]"#),
        ])
        try await signal.importer.update(now: now)
        #expect(try signal.store.photos.all().map(\.identity) == [mara])
        // signal-cli not having it says nothing.
        try FileManager.default.removeItem(at: avatars)
        try await signal.importer.update(now: now)
        #expect(try signal.store.photos.all().count == 1)
        try signal.importer.unlink(deletingMessages: true)
        #expect(try signal.store.photos.all().isEmpty)
    }

    @Test func remembersBeingUnlinked() async throws {
        try await link()
        try signal.install(["receive": "echo 'User +12025550100 is not registered.' >&2; exit 1"])
        await #expect(throws: SignalError.notLinked) { try await signal.importer.update(now: now) }
        await #expect(throws: SignalError.notLinked) { try await signal.importer.update(now: now.addingTimeInterval(900)) }
        #expect(try signal.importer.summary().unlinkedAt == now)
        #expect(try signal.importer.account() == me)
        // Giving up on the new code leaves everything as it was.
        try signal.install(["link": "echo 'Link request timed out, please try again.' >&2; exit 3"])
        await #expect(throws: SignalError.codeExpired) { try await signal.importer.link(name: "Mac") { _ in } }
        #expect(try signal.importer.summary().unlinkedAt == now)
        #expect(FileManager.default.fileExists(atPath: signal.dataFolder.path))
        try await link()
        #expect(try signal.importer.summary().unlinkedAt == nil)
    }

    @Test func unlinksWithAndWithoutMessages() async throws {
        try await link()
        try signal.receive(message(fromMara, 0, "Hi"))
        try signal.store.history.save([HistoryItem(id: "text", channel: .message, direction: .incoming, date: now, participants: [mara], text: "A text")])
        try signal.importer.unlink(deletingMessages: false)
        #expect(try signal.importer.account() == nil)
        #expect(!FileManager.default.fileExists(atPath: signal.dataFolder.path))
        #expect(try signal.items.count == 2)
        try signal.importer.unlink(deletingMessages: true)
        #expect(try signal.items.map(\.id) == ["text"])
    }

    @Test func stopsWhenCancelled() async throws {
        try signal.install(["link": "echo 'sgnl://linkdevice?uuid=a'; exec sleep 60"])
        let importer = signal.importer, shown = Lines()
        let task = Task { try await importer.link(name: "Mac") { shown.add($0) } }
        while shown.all.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let began = Date()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(began) < 10)
    }

    @Test func explainsWhatWentWrong() {
        #expect(SignalCLI.problem(1, "INFO x\nsignal-cli version is too old for the Signal-Server, please update.") == .outdated)
        #expect(SignalCLI.problem(1, "No local users found, you first need to register or link an account") == .notLinked)
        #expect(SignalCLI.problem(2, "Error: Authorization failed!") == .notLinked)
        #expect(SignalCLI.problem(3, "Something new") == .unreachable)
        #expect(SignalCLI.problem(2, "One\nTwo\n") == .failed("Two"))
        #expect(SignalCLI.problem(2, "") == .failed("It stopped with code 2"))
    }

    @Test func warnsBeforeItIsTooOld() throws {
        try signal.install([:])
        #expect(!signal.importer.needsUpdate(now: now))
        let receipt = signal.folder.appendingPathComponent("Cellar/signal-cli/1.0/INSTALL_RECEIPT.json")
        try Data(#"{"source_modified_time":\#(Int(now.timeIntervalSince1970) - 70 * 86400)}"#.utf8).write(to: receipt)
        #expect(!signal.importer.needsUpdate(now: now))
        #expect(signal.importer.needsUpdate(now: now.addingTimeInterval(20 * 86400)))
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        var all: [String] { lock.withLock { lines } }
        func add(_ line: String) { lock.withLock { lines.append(line) } }
    }
}
