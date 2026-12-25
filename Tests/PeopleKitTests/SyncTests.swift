import Foundation
import Testing
@testable import PeopleKit

struct SyncTests {
    @Test func editsShowAtOnceAndReachTheOtherDevice() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        let hanna = try mac.addPerson(named: "Hanna Virtanen", identities: [phone("0171 2345678")])
        #expect(try mac.graph().person(hanna)?.name == "Hanna Virtanen")
        #expect(try mac.entities.waitingEdits == 2)
        try await vault.mac.sync.handOver()
        #expect(try mac.entities.waitingEdits == 2, "no other device can have them yet")
        try await vault.exchange()
        #expect(try mac.entities.waitingEdits == 0)
        #expect(try vault.iphone.store.graph().owner(of: phone("0171 2345678")) == hanna)
        try vault.expectSame()
    }

    @Test func offlineEditsWait() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        await vault.objects.setFailAfter(0)
        let hanna = try mac.addPerson(named: "Hanna Virtanen")
        await #expect(throws: (any Error).self) { try await vault.mac.sync.syncWithFiles() }
        #expect(try mac.entities.waitingEdits == 1)
        await vault.objects.setFailAfter(nil)
        try await vault.exchange()
        #expect(try mac.entities.waitingEdits == 0)
        #expect(try vault.iphone.store.graph().person(hanna) != nil)
    }

    /// The app can stop after SyncKit saved the edits and before the store
    /// knows. They're made again then.
    @Test func handingOverTwiceChangesNothing() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        let hanna = try mac.addPerson(named: "Hanna Virtanen"), note = try mac.addNote("Allergic to nuts.", about: hanna)
        try mac.setNote(note, text: "Allergic to nuts. Moving to Turku.")
        let batch = try #require(try mac.entities.nextBatch())
        try await vault.mac.sync.make(batch)
        try mac.setNote(note, text: "Allergic to nuts. Moving to Turku soon.")
        try await vault.exchange()
        #expect(try vault.iphone.store.graph().notes[hanna]?.map(\.text) == ["Allergic to nuts. Moving to Turku soon."])
        try vault.expectSame()
    }

    @Test func circlesAndSharedNotesReachTheOtherDevice() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let ines = try mac.addPerson(named: "Ines Cardoso"), jonas = try mac.addPerson(named: "Jonas Meier"), mara = try mac.addPerson(named: "Mara Lindqvist")
        try mac.setCircle(.close, of: ines)
        try mac.setGoodToKnow("Vegetarian.", from: "", of: ines)
        let id = try mac.addNote("Lunch with Ines", about: ines, on: vault.clock.now, channel: .inPerson)
        try await vault.exchange()
        // Each adds someone else at the same time.
        let note = try #require(try mac.graph().allNotes.first)
        try mac.setNote(note, text: note.text, on: note.date, channel: note.channel, people: [(ines, true), (jonas, false)])
        try iphone.setNote(note, text: note.text, on: note.date, channel: note.channel, people: [(ines, true), (mara, true)])
        try mac.setGoodToKnow("Vegetarian. Bad left knee.", from: "Vegetarian.", of: ines)
        try iphone.setGoodToKnow("Strictly vegetarian.", from: "Vegetarian.", of: ines)
        try await vault.exchange()
        for store in [mac, iphone] {
            #expect(try store.graph().allNotes.map(\.id) == [id] && store.graph().allNotes.first?.others == [jonas: false, mara: true])
            #expect(try store.graph().person(ines)?.circle == .close)
        }
        let known = try #require(try mac.graph().person(ines)?.goodToKnow)
        #expect(known.contains("knee") && known.contains("Strictly"))
        try vault.expectSame()
    }

    /// A note can be open in the editor while another device's edit arrives.
    @Test func savingANoteKeepsWhatArrivedMeanwhile() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let hanna = try mac.addPerson(named: "Hanna Virtanen")
        let day = vault.clock.now.addingTimeInterval(-3 * 86400), other = day.addingTimeInterval(86400)
        try mac.addNote("Allergic to nuts.", about: hanna, on: day)
        try await vault.exchange()
        let opened = try #require(try mac.graph().notes[hanna]?.first)
        try iphone.setNote(opened, text: "Very allergic to nuts.", on: other, channel: .inPerson)
        try await vault.exchange()

        try mac.setNote(opened, text: opened.text, on: opened.date, channel: .phone)
        try mac.setNote(opened, text: "Allergic to nuts. Moving to Turku.", on: opened.date, channel: opened.channel)
        try await vault.exchange()
        let note = try #require(try iphone.graph().notes[hanna]?.first)
        #expect(note.text == "Very allergic to nuts. Moving to Turku." && note.channel == .phone)
        #expect(abs(note.date.timeIntervalSince(other)) < 0.001)
        try vault.expectSame()
    }

    @Test func editsMadeWhileOthersArriveStay() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let hanna = try mac.addPerson(named: "Hanna Virtanen"), note = try mac.addNote("Allergic to nuts.", about: hanna)
        try await vault.exchange()
        try iphone.setNote(note, text: "Very allergic to nuts.")
        try iphone.edit(hanna) { $0.set(Field.address, "8 Mill Lane") }
        try await vault.iphone.sync.syncWithFiles()
        // SyncKit has the other device's edit before this one's.
        try mac.setNote(note, text: "Allergic to nuts. Moving to Turku.")
        try mac.edit(hanna) { $0.set(Field.howMet, "Hiking group") }
        try await vault.mac.sync.engine.sync()
        #expect(try mac.graph().notes[hanna]?.first?.text == "Allergic to nuts. Moving to Turku.")
        try await vault.exchange()
        #expect(try mac.graph().notes[hanna]?.first?.text == "Very allergic to nuts. Moving to Turku.")
        #expect(try mac.graph().person(hanna)?.address == "8 Mill Lane" && mac.graph().person(hanna)?.howMet == "Hiking group")
        try vault.expectSame()
    }

    @Test func anEditToWhatIsGoneIsDropped() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let hanna = try mac.addPerson(named: "Hanna Virtanen"), note = try mac.addNote("Allergic to nuts.", about: hanna)
        try await vault.exchange()
        try iphone.delete(note)
        try await vault.iphone.sync.syncWithFiles()
        try mac.setNote(note, text: "Too late.")
        let other = try mac.addNote("Another", about: hanna)
        try await vault.mac.sync.engine.sync()
        try await vault.exchange()
        #expect(try mac.graph().notes[hanna]?.map(\.id) == [other])
        #expect(try mac.entities.waitingEdits == 0)
        try vault.expectSame()
    }

    @Test func whatWasDeletedCanComeBack() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        let number = phone("0171 2345678"), hanna = try mac.addPerson(named: "Hanna Virtanen", identities: [number]), note = try mac.addNote("Allergic to nuts.", about: hanna)
        try await vault.exchange()
        for id in [note, hanna] {
            let record = try #require(try mac.entities.record(id))
            try mac.delete(id)
            #expect(throws: DeletedError.self) { try mac.edit(id) { $0.set(Field.name, "x") } }
            try await vault.exchange()
            #expect(try vault.iphone.store.entities.record(id) == nil)
            try mac.restore(record)
            try await vault.exchange()
        }
        let person = try #require(try vault.iphone.store.graph().owner(of: number))
        #expect(try vault.iphone.store.graph().person(person)?.name == "Hanna Virtanen")
        #expect(try vault.iphone.store.graph().notes[person]?.map(\.text) == ["Allergic to nuts."])
        try vault.expectSame()
    }

    /// Dismissals and exclusions have names that aren't random, and come and go.
    @Test func predictableNamesCanBeMadeAgain() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store, number = phone("0171 2345678")
        for round in 0..<3 {
            try mac.exclude(number)
            // Both do the same offline.
            try iphone.exclude(number)
            try await vault.exchange()
            #expect(try iphone.graph().exclusions == [number.key], "\(round)")
            try iphone.include(number)
            try await vault.exchange()
            #expect(try mac.graph().exclusions.isEmpty, "\(round)")
        }
        #expect(try mac.reviewItems().isEmpty)
        try vault.expectSame()
    }

    @Test func recoveryCodeRestoresEverything() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        let hanna = try mac.addPerson(named: "Hanna Virtanen", identities: [phone("0171 2345678")])
        try mac.addNote("Allergic to nuts.", about: hanna)
        try await vault.exchange()
        let new = try TestDevice("New", vault.objects, clock: vault.clock)
        let own = try new.store.addPerson(named: "Owen Achebe")
        try await new.sync.handOver()
        try await new.sync.engine.recover(with: vault.code, keepingEdits: true)
        try await vault.exchange([new])
        #expect(try new.store.graph().people.keys.sorted() == [hanna, own].sorted())
        #expect(try new.store.graph().notes[hanna]?.count == 1)
    }

    /// The version before kept documents of its own.
    @Test func olderDatabasesMoveOver() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).db").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let hanna = PeopleKit.EntityID.new(.person), note = PeopleKit.EntityID.new(.note), number = phone("0171 2345678")
        do {
            let old = try PeopleStore(path: path, key: nil)
            try old.db.executeScript("""
            DROP TABLE records; DROP TABLE edits;
            CREATE TABLE entities(id TEXT PRIMARY KEY, kind TEXT NOT NULL, doc BLOB NOT NULL, record BLOB NOT NULL, live INTEGER NOT NULL);
            CREATE TABLE tombstones(id TEXT PRIMARY KEY); CREATE TABLE outbox(seq INTEGER PRIMARY KEY); CREATE TABLE erased(entity TEXT PRIMARY KEY);
            """)
            let records = [
                EntityRecord(id: hanna, fields: [Field.name: .string("Hanna Virtanen"), "acknowledged.x": .bool(true)], conflicts: [:], dispute: nil),
                EntityRecord(id: note, fields: [Field.person: .string(hanna.rawValue), Field.text: .string("Allergic to nuts."), Field.date: .number(0)], conflicts: [:], dispute: nil),
                EntityRecord(id: number.linkID, fields: [Field.person: .string(hanna.rawValue)], conflicts: [:], dispute: nil),
            ]
            for record in records {
                try old.db.execute("INSERT INTO entities VALUES(?, ?, X'', ?, 1)", [.text(record.id.rawValue), .text(record.id.kind!.rawValue), .blob(try Wire.encode(record))])
            }
            try old.db.execute("INSERT INTO entities VALUES('note:gone', 'note', X'', X'', 0)")
        }
        _ = try PeopleStore(path: path, key: nil)
        // Only once.
        let store = try PeopleStore(path: path, key: nil)
        #expect(try store.entities.waitingEdits == 3)
        #expect(try store.entities.records(.person).first?.fields == [Field.name: .string("Hanna Virtanen")])
        let vault = try await TestVault(mac: store)
        try await vault.exchange()
        #expect(try vault.iphone.store.graph().owner(of: number) == hanna)
        #expect(try vault.iphone.store.graph().notes[hanna]?.map(\.text) == ["Allergic to nuts."])
    }

    @Test(arguments: [
        ("nuts", "very nuts", "nuts", "very nuts"), ("a b c", "a x c", "0 a b c", "0 a x c"), ("a b c", "a b c d", "a b", "a b d"),
        ("a b c", "a c", "a b c b", "a c b"), ("", "new", "other", "newother"), ("one", "", "one two", " two"), ("gone", "here", "else", "elsehere"),
    ]) func mergingText(was: String, now: String, current: String, expected: String) {
        #expect(EntityDocument.merge(now, into: current, from: was) == expected)
    }

    /// Set PEOPLE_SEEDS to run more sessions than the usual few.
    static let seeds = UInt64(ProcessInfo.processInfo.environment["PEOPLE_SEEDS"] ?? "") ?? 12

    @Test(arguments: 0..<seeds) func randomOfflineSessionsAlwaysConverge(seed: UInt64) async throws {
        var random = SeededGenerator(seed: seed)
        let vault = try await TestVault(), ipad = try TestDevice("iPad", vault.objects, clock: vault.clock)
        try await vault.mac.add(ipad)
        var devices = [vault.mac, vault.iphone, ipad]
        for step in 0..<120 {
            let device = devices.randomElement(using: &random)!, store = device.store
            vault.clock.advance(3600)
            let graph = try store.graph()
            let people = graph.people.keys.sorted(), notes = graph.notes.values.joined().map(\.id).sorted()
            let one = people.randomElement(using: &random), note = notes.randomElement(using: &random)
            switch Int.random(in: 0..<15, using: &random) {
            case 0, 1: try store.addPerson(named: "Person \(step)")
            case 2: if let one { try store.edit(one) { $0.set(Field.address, "Street \(step)") } }
            case 3: if let one { try store.setMember(one, of: ["work", "Climbing"].randomElement(using: &random)!, to: .random(using: &random)) }
            case 4, 5: if let one { try store.addNote("Note \(step)", about: one) }
            case 6: if let note { try store.setNote(note, text: "Edited \(step)") }
            case 7: if let note { try store.delete(note) }
            case 8: if let one { try store.link(phone("0171 555000\(step % 10)"), to: one) }
            case 9: if let one, let other = people.randomElement(using: &random) { try store.merge(one, into: other) }
            case 10: if case let .deletion(id, _, _, _, _) = try store.reviewItems().last { try store.keep(id) }
            case 11: try await device.sync.handOver()
            case 12:
                await vault.objects.setFailAfter(Int.random(in: 0..<20, using: &random))
                _ = try? await device.sync.syncWithFiles()
                await vault.objects.setFailAfter(nil)
            default: try await device.sync.syncWithFiles()
            }
            if step == 80 {
                // Lose one while others still have its edits in different states.
                try await vault.mac.sync.engine.remove(ipad.id)
                devices = [vault.mac, vault.iphone]
            }
        }
        try await vault.exchange(rounds: 4)
        try vault.expectSame()
        #expect(try vault.iphone.store.reviewItems().map(\.id) == vault.mac.store.reviewItems().map(\.id))
        for device in devices {
            #expect(try device.store.entities.waitingEdits == 0)
            // The records say what SyncKit has.
            #expect(try await device.sync.engine.entities().count == device.shown().count)
        }
        // A device that starts from what is stored sees the same.
        let late = try TestDevice("Late", vault.objects, clock: vault.clock)
        try await vault.iphone.add(late)
        try await vault.exchange(devices + [late])
        try vault.expectSame(devices + [late])
    }
}
