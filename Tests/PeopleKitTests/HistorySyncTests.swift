import Foundation
import Testing
@testable import PeopleKit

struct HistorySyncTests {
    private let owen = phone("0171 2345678"), hanna = phone("0171 9999999")

    /// What each device has, apart from which pack it's in.
    private func expectSameHistory(_ devices: [TestDevice], sourceLocation: SourceLocation = #_sourceLocation) throws {
        func items(_ device: TestDevice) throws -> [HistoryItem] {
            var items: [HistoryItem] = []
            try device.store.history.forEach { items.append($0) }
            return items
        }
        let first = try items(devices[0]), names = try devices[0].store.history.names()
        for device in devices.dropFirst() {
            #expect(try items(device) == first, "\(device.name)", sourceLocation: sourceLocation)
            #expect(try device.store.history.names() == names, "\(device.name)", sourceLocation: sourceLocation)
        }
    }

    private func packs(_ device: TestDevice) async throws -> [String] { try await device.sync.engine.entities(kind: "pack").map(\.name) }

    @Test func historyReachesTheOtherDevice() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let id = try mac.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.history.save([text("1", owen, "Lunch in January?", at: date(2026, 12, 1)), text("2", owen, "Hello", at: date(2026, 10, 1))])
        try mac.history.saveNames([hanna: "Hanna Virtanen"])
        try await vault.exchange()
        #expect(try iphone.timeline(.person(id), now: vault.clock.now).entries.map(\.detail) == ["Lunch in January?", "Hello"])
        #expect(try iphone.search("lunch").messages.count == 1)
        #expect(try await vault.iphone.sync.historyProgress().months.map(\.id) == ["2026-12", "2026-10"])
        #expect(try iphone.history.names() == [hanna: "Hanna Virtanen"])
        #expect(try await vault.mac.sync.importsHistory)
        #expect(try await !vault.iphone.sync.importsHistory)
        try expectSameHistory([vault.mac, vault.iphone])

        let before = await vault.objects.all
        for device in [vault.mac, vault.iphone] { try await device.sync.syncWithFiles() }
        #expect(await vault.objects.all == before, "a quiet sync sends nothing")
    }

    @Test func nothingReadableLeavesTheDevice() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        let id = try mac.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.addNote("Allergic to nuts", about: id)
        try mac.history.save([text("1", owen, "Lunch in January?", at: date(2026, 12, 1))])
        try await vault.exchange()
        var places = await vault.objects.all
        for device in [vault.mac, vault.iphone] {
            for file in try FileManager.default.subpathsOfDirectory(atPath: device.folder.path) {
                places[file] = try? Data(contentsOf: device.folder.appending(path: file))
            }
        }
        for (name, data) in places {
            for secret in ["Owen", "Achebe", "nuts", "Lunch", "491712345678", "iPhone"] {
                #expect(data.range(of: Data(secret.utf8)) == nil && !name.contains(secret), "\(secret) is readable in \(name)")
            }
        }
    }

    @Test func deletedAndExcludedMessagesLeaveEverywhere() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 12, 2)), text("3", hanna, "Three", at: date(2026, 12, 3))])
        try await vault.exchange()
        let old = try await packs(vault.mac)
        // Both at once: what one leaves out must not keep the other's.
        try iphone.exclude(hanna)
        try mac.history.delete(["1"])
        try await vault.exchange(rounds: 3)
        #expect(try mac.history.count == 1 && iphone.history.count == 1)
        #expect(try await Set(packs(vault.iphone)).isDisjoint(with: old))

        try mac.history.delete(["2"])
        try await vault.exchange()
        #expect(try iphone.history.count == 0)
        #expect(try await packs(vault.iphone).isEmpty)
    }

    @Test func smallPacksBecomeOneWhenTheMonthEnds() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        for day in 1...5 {
            try mac.history.save([text("\(day)", owen, "Day \(day)", at: date(2026, 12, day))])
            try await vault.exchange(rounds: 1)
        }
        #expect(try await packs(vault.iphone).count == 5)
        vault.clock.advance(20 * 86400)
        try await vault.exchange()
        #expect(try await packs(vault.iphone).count == 1)
        #expect(try vault.iphone.store.history.count == 5)
        #expect(try await vault.iphone.sync.historyProgress().isReady)
    }

    @Test func anItemThatChangesWhileItsPackIsWrittenGoesOutAgain() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, packs = PackStore(store: mac)
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 12, 2))])
        let (pack, items) = try #require(try packs.begin(month: "2026-12"))
        #expect(items.count == 2)
        try mac.history.save([text("2", owen, "Two, edited", at: date(2026, 12, 2))])
        // The app stops here, before SyncKit has the pack.
        #expect(try packs.unfinished().map(\.name) == [pack.name])
        try await vault.exchange()
        #expect(try vault.iphone.store.history.item("2")?.text == "Two, edited")
        try expectSameHistory([vault.mac, vault.iphone])
    }

    /// The connection breaks after every number of calls once.
    @Test func anInterruptedSyncGoesOn() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        for calls in 0..<40 {
            let day = calls % 28 + 1
            try mac.history.save([text("\(calls)", owen, "Message \(calls)", at: date(2026, 11, day)), text("last", owen, "Seen \(calls)", at: date(2026, 12, 1))])
            for device in [vault.mac, vault.iphone] {
                await vault.objects.setFailAfter(calls)
                _ = try? await device.sync.syncWithFiles()
            }
            await vault.objects.setFailAfter(nil)
        }
        try await vault.exchange()
        #expect(try mac.history.count == 41)
        try expectSameHistory([vault.mac, vault.iphone])
    }

    @Test func anotherMacTakesOver() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 12, 2))])
        try mac.history.saveNames([owen: "Owen Achebe"])
        try await vault.exchange()
        let new = try TestDevice("Mac", vault.objects, clock: vault.clock)
        // It has imported some already, one of them in a newer version.
        try new.store.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two, edited", at: date(2026, 12, 2))])
        try await vault.mac.add(new)
        #expect(try await !new.sync.importsHistory)
        #expect(try new.store.history.item("2")?.text == "Two")

        let everyone = [vault.mac, vault.iphone, new]
        try await vault.exchange(everyone)
        try await vault.iphone.sync.makeImporter(new.id)
        try await vault.exchange(everyone)
        #expect(try await new.sync.importsHistory)
        #expect(try await !vault.mac.sync.importsHistory)
        try new.store.history.save([text("2", owen, "Two, edited", at: date(2026, 12, 2)), text("3", owen, "Three", at: date(2026, 12, 3))])
        try new.store.history.saveNames([hanna: "Hanna Virtanen"])
        try await vault.exchange(everyone)
        #expect(try mac.history.item("2")?.text == "Two, edited")
        #expect(try mac.history.names() == [owen: "Owen Achebe", hanna: "Hanna Virtanen"])
        try expectSameHistory(everyone)
    }

    @Test func aMacTakesOverFromOneThatIsGone() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        let new = try TestDevice("Mac", vault.objects, clock: vault.clock)
        try await vault.exchange()
        try await vault.mac.add(new)
        try await vault.exchange([vault.mac, vault.iphone, new])
        // It stops before its last pack is in the store.
        try mac.history.save([text("2", owen, "Two", at: date(2026, 12, 2))])
        _ = try await vault.mac.sync.writeHistory()
        try await vault.mac.sync.engine.sync()
        try await new.sync.engine.remove(vault.mac.id)
        try await vault.exchange([new, vault.iphone])
        #expect(try await new.sync.importsHistory)
        #expect(try await vault.iphone.sync.historyProgress().isReady)
        try new.store.history.save([text("2", owen, "Two", at: date(2026, 12, 2))])
        try await vault.exchange([new, vault.iphone])
        #expect(try vault.iphone.store.history.count == 2)
        try expectSameHistory([new, vault.iphone])
    }

    /// Two Macs that both think they import settle on one.
    @Test func twoImportersBecomeOne() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        let new = try TestDevice("Mac", vault.objects, clock: vault.clock)
        try await vault.mac.add(new)
        let everyone = [vault.mac, vault.iphone, new]
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        try new.store.history.save([text("1", owen, "One, edited", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 12, 2))])
        try await vault.mac.sync.makeImporter(vault.mac.id)
        try await new.sync.makeImporter(new.id)
        try await vault.exchange(everyone, rounds: 4)
        var importers = 0
        for device in everyone where try await device.sync.importsHistory { importers += 1 }
        #expect(importers == 1)
        try expectSameHistory([vault.mac, vault.iphone])
    }

    @Test func randomHistoriesEndUpTheSame() async throws {
        let seeds = Int(ProcessInfo.processInfo.environment["PEOPLE_SEEDS"] ?? "") ?? 5
        for seed in 0..<seeds {
            var random = SeededGenerator(seed: UInt64(seed) + 9000)
            let vault = try await TestVault(), mac = vault.mac.store
            for step in 0..<40 {
                let id = "\(Int.random(in: 0..<20, using: &random))", who = [owen, hanna].randomElement(using: &random)!
                switch Int.random(in: 0..<10, using: &random) {
                case 0..<4: try mac.history.save([text(id, who, "Step \(step)", at: date(2026, Int.random(in: 9...12, using: &random), 5))])
                case 4: try mac.history.delete([id])
                case 5: try mac.history.saveNames([who: "Name \(step)"])
                case 6: try step % 2 == 0 ? vault.iphone.store.exclude(hanna) : vault.iphone.store.include(hanna)
                case 7: vault.clock.advance(5 * 86400)
                default:
                    let device = Bool.random(using: &random) ? vault.mac : vault.iphone
                    if Bool.random(using: &random) { await vault.objects.setFailAfter(Int.random(in: 0..<25, using: &random)) }
                    _ = try? await device.sync.syncWithFiles()
                    await vault.objects.setFailAfter(nil)
                }
            }
            try await vault.exchange(rounds: 3)
            #expect(try PackStore(store: mac).unfinished().isEmpty, "seed \(seed)")
            #expect(try await vault.iphone.sync.historyProgress().isReady, "seed \(seed)")
            try expectSameHistory([vault.mac, vault.iphone])
        }
    }

    /// Prints how long a large history takes: `PEOPLE_HISTORY=300000`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PEOPLE_HISTORY"] != nil))
    func largeHistory() async throws {
        let count = try #require(Int(ProcessInfo.processInfo.environment["PEOPLE_HISTORY"] ?? ""))
        let vault = try await TestVault(), mac = vault.mac.store, clock = ContinuousClock()
        var random = SeededGenerator(seed: 1)
        let words = (0..<5000).map { _ in String((0..<Int.random(in: 2...9, using: &random)).map { _ in "abcdefghiklmnoprstuvw".randomElement(using: &random)! }) }
        let people = (0..<400).map { phone("0171 \(2_000_000 + $0)") }
        let start = date(2016, 12, 1).timeIntervalSince1970, end = date(2026, 12, 20).timeIntervalSince1970
        print("import", try clock.measure {
            for first in stride(from: 0, to: count, by: 1000) {
                try mac.history.save((first..<min(first + 1000, count)).map { number in
                    text("\(UUID())", people.randomElement(using: &random)!, (0..<Int.random(in: 1...25, using: &random)).map { _ in words.randomElement(using: &random)! }.joined(separator: " "),
                         at: Date(timeIntervalSince1970: .random(in: start..<end, using: &random)))
                })
            }
        })
        print("first sync, Mac", try await clock.measure { try await vault.mac.sync.syncWithFiles() })
        let sizes = await vault.objects.all.mapValues(\.count)
        print("store", sizes.count, "objects,", sizes.values.reduce(0, +) / 1_000_000, "MB")
        print("first sync, iPhone", try await clock.measure { try await vault.iphone.sync.syncWithFiles() })
        print("quiet sync, Mac", try await clock.measure { try await vault.mac.sync.syncWithFiles() })
        try mac.history.save([text("new", people[0], "One more", at: date(2026, 12, 21))])
        print("one message, Mac", try await clock.measure { try await vault.mac.sync.syncWithFiles() })
        print("one message, iPhone", try await clock.measure { try await vault.iphone.sync.syncWithFiles() })
        #expect(try vault.iphone.store.history.count == count + 1)
    }
}
