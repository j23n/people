import Crypto
import Foundation
import Testing
@testable import PeopleKit

actor MemoryStore: ObjectStore {
    private(set) var objects: [String: Data] = [:]
    var failAfter: Int?

    private func step() throws {
        guard let left = failAfter else { return }
        guard left > 0 else { throw ObjectStoreError.unavailable("offline") }
        failAfter = left - 1
    }

    func setFailAfter(_ count: Int?) { failAfter = count }
    func replace(_ name: String, _ data: Data?) { objects[name] = data }
    func names(_ prefix: String) -> [String] { objects.keys.filter { $0.hasPrefix(prefix) }.sorted() }

    func list(_ prefix: String) async throws -> [String] { try step(); return Array(objects.keys.filter { $0.hasPrefix(prefix) }) }
    func get(_ name: String) async throws -> Data {
        try step()
        guard let data = objects[name] else { throw ObjectStoreError.notFound(name) }
        return data
    }
    func create(_ name: String, _ data: Data) async throws {
        try step()
        guard objects[name] == nil else { throw ObjectStoreError.alreadyExists(name) }
        objects[name] = data
    }
    func delete(_ name: String) async throws { try step(); objects[name] = nil }
}

final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { values[name] } }
    func write(_ name: String, _ data: Data) throws { lock.withLock { values[name] = data } }
    func remove(_ name: String) throws { lock.withLock { values[name] = nil } }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = date(2026, 12, 22, 9)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

struct TestDevice {
    let store: PeopleStore
    let engine: SyncEngine
    let secrets: MemorySecrets

    init(_ name: String, _ objects: any ObjectStore, isMac: Bool = false, clock: TestClock = TestClock(), store: PeopleStore? = nil, secrets: MemorySecrets = MemorySecrets()) throws {
        self.store = try store ?? makeStore()
        self.secrets = secrets
        engine = try SyncEngine(store: self.store, objects: objects, secrets: secrets, deviceName: name, isMac: isMac, clock: { clock.now })
    }

    /// The keyring as this device has it on disk.
    func keyring() throws -> Keyring {
        let object = try #require(try store.setting("sync.keyring", as: Data.self))
        let keys = try #require(try secrets.read("device-keys"))
        return try Keyring.open(trusted: object, device: store.device, keys: PrivateKeys(serialized: keys))
    }

    func add(_ other: TestDevice) async throws {
        let code = PairingCode(), offered = Date.distantFuture
        try await other.engine.requestToJoin(with: PairingCode(code.qrContent)!)
        let request = try #require(try await engine.joinRequest(for: code, offeredAt: offered))
        try await engine.approve(request, for: code, offeredAt: offered)
        #expect(try await other.engine.finishJoining(with: code))
    }
}

func syncAll(_ devices: [TestDevice], rounds: Int = 3) async throws {
    for _ in 0..<rounds { for device in devices { try await device.engine.sync() } }
}

struct SyncTests {
    let objects = MemoryStore()
    let clock = TestClock()

    func startedMac() async throws -> (TestDevice, RecoveryCode) {
        let mac = try TestDevice("Mac", objects, isMac: true, clock: clock)
        let code = RecoveryCode()
        try await mac.engine.start(savedCode: code)
        return (mac, code)
    }

    func pair() async throws -> (TestDevice, TestDevice) {
        let (mac, _) = try await startedMac()
        let iphone = try TestDevice("iPhone", objects, clock: clock)
        try await mac.add(iphone)
        return (mac, iphone)
    }

    // MARK: Contents

    @Test func editsAndHistoryReachTheOtherDevice() async throws {
        let (mac, iphone) = try await pair()
        let owen = phone("0171 2345678")
        let id = try mac.store.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.store.history.save([text("1", owen, "Lunch in January?", at: date(2026, 12, 1)), text("2", owen, "Hello", at: date(2026, 10, 1))])
        try await syncAll([mac, iphone])
        #expect(try iphone.store.people(now: clock.now).map(\.name) == ["Owen Achebe"])
        #expect(try iphone.store.timeline(.person(id), now: clock.now).entries.map(\.detail) == ["Lunch in January?", "Hello"])
        #expect(try iphone.store.search("lunch").messages.count == 1)
        #expect(try await iphone.engine.historyProgress().months.map(\.id) == ["2026-12", "2026-10"])

        try iphone.store.addNote("Looking for a flat", about: id)
        try await syncAll([iphone, mac])
        #expect(try mac.store.graph().notes[id]?.map(\.text) == ["Looking for a flat"])
    }

    @Test func nothingReadableLeavesTheDevice() async throws {
        let (mac, iphone) = try await pair()
        let owen = phone("0171 2345678")
        let id = try mac.store.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.store.addNote("Allergic to nuts", about: id)
        try mac.store.history.save([text("1", owen, "Lunch in January?", at: date(2026, 12, 1))])
        try await syncAll([mac, iphone])
        for (name, data) in await objects.objects {
            for secret in ["Owen", "Achebe", "nuts", "Lunch", "491712345678", "iPhone"] {
                #expect(data.range(of: Data(secret.utf8)) == nil, "\(secret) is readable in \(name)")
                #expect(!name.contains(secret))
            }
        }
    }

    @Test func quietSyncUploadsNothing() async throws {
        let (mac, iphone) = try await pair()
        try mac.store.addPerson(named: "Owen")
        try await syncAll([mac, iphone], rounds: 4)
        let before = await objects.objects
        try await syncAll([mac, iphone])
        #expect(await objects.objects == before)
    }

    @Test func deletedAndExcludedMessagesLeaveEverywhere() async throws {
        let (mac, iphone) = try await pair()
        let owen = phone("0171 2345678"), hanna = phone("0171 9999999")
        try mac.store.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 12, 2)), text("3", hanna, "Three", at: date(2026, 12, 3))])
        try await syncAll([mac, iphone])
        let packs = await objects.names("hist/")
        try mac.store.history.delete(["1"])
        try await syncAll([mac, iphone])
        #expect(try iphone.store.history.search("one").isEmpty)
        #expect(try iphone.store.history.count == 2)
        #expect(await Set(objects.names("hist/")).isDisjoint(with: packs))

        try iphone.store.exclude(hanna)
        try await syncAll([iphone, mac])
        #expect(try mac.store.history.count == 1)
        #expect(try iphone.store.history.count == 1)

        try mac.store.history.delete(["2"])
        try await syncAll([mac, iphone])
        #expect(try iphone.store.history.count == 0)
        #expect(await objects.names("hist/").isEmpty)
    }

    @Test func smallPacksAreFoldedWhenTheMonthEnds() async throws {
        let (mac, iphone) = try await pair()
        let owen = phone("0171 2345678")
        for day in 1...5 {
            try mac.store.history.save([text("\(day)", owen, "Day \(day)", at: date(2026, 12, day))])
            try await syncAll([mac, iphone], rounds: 1)
        }
        #expect(await objects.names("hist/").count == 5)
        clock.advance(20 * 86400)
        try await syncAll([mac, iphone])
        #expect(await objects.names("hist/").count == 1)
        #expect(await objects.names("index/").count == 1)
        #expect(try iphone.store.history.count == 5)
    }

    // MARK: Devices and keys

    @Test func recoveryCodeRestoresEverything() async throws {
        let (mac, code) = try await startedMac()
        let owen = phone("0171 2345678")
        let id = try mac.store.addPerson(named: "Owen", identities: [owen])
        try mac.store.addNote("Allergic to nuts", about: id)
        try mac.store.history.save([text("1", owen, "Hello", at: date(2026, 12, 1))])
        try await syncAll([mac])

        let fresh = try TestDevice("New Mac", objects, isMac: true, clock: clock)
        await #expect(throws: SyncError.wrongCode) { try await fresh.engine.recover(with: RecoveryCode()) }
        try await fresh.engine.recover(with: try #require(RecoveryCode(code.text.lowercased())))
        try await fresh.engine.sync()
        #expect(try fresh.store.graph().notes[id]?.first?.text == "Allergic to nuts")
        #expect(try fresh.store.history.count == 1)

        // The old Mac is gone, so the new one takes over importing.
        let old = try #require(try await fresh.engine.devices().first { !$0.isThisDevice })
        #expect(old.importsHistory)
        try await fresh.engine.remove(old.id)
        try await fresh.engine.makeImporter(fresh.store.device)
        try fresh.store.history.save([text("1", owen, "Hello", at: date(2026, 12, 1)), text("2", owen, "Again", at: date(2026, 12, 3))])
        try await fresh.engine.sync()
        #expect(try fresh.store.history.count == 2)
        #expect(await objects.names("hist/").count == 2)
        await #expect(throws: SyncError.removed) { try await mac.engine.sync() }
    }

    @Test func recoveryCodeCatchesTypingMistakes() throws {
        let code = RecoveryCode()
        #expect(code.groups.map(\.count) == Array(repeating: 4, count: 8))
        #expect(RecoveryCode(code.groups.joined(separator: "-")) == code)
        var typed = Array(code.text)
        typed[0] = typed[0] == "A" ? "B" : "A"
        // Two check characters let one mistake in 1024 through.
        let caught = (0..<200).filter { _ in
            var other = Array(RecoveryCode().text)
            other[7] = other[7] == "A" ? "B" : "A"
            return RecoveryCode(String(other)) == nil
        }
        #expect(caught.count > 190)
        #expect(RecoveryCode("K7QM") == nil)
    }

    @Test func pairingCodeExpiresAndWorksOnce() async throws {
        let (mac, _) = try await startedMac()
        let iphone = try TestDevice("iPhone", objects, clock: clock)
        let code = PairingCode(), offered = clock.now
        #expect(try await mac.engine.joinRequest(for: code, offeredAt: offered) == nil)
        try await iphone.engine.requestToJoin(with: code)
        #expect(try await !iphone.engine.finishJoining(with: code))
        let request = try #require(try await mac.engine.joinRequest(for: code, offeredAt: offered))
        #expect(request.name == "iPhone")
        clock.advance(PairingCode.lifetime)
        await #expect(throws: SyncError.codeExpired) { try await mac.engine.approve(request, for: code, offeredAt: offered) }
        await #expect(throws: SyncError.codeExpired) { _ = try await mac.engine.joinRequest(for: code, offeredAt: offered) }
        #expect(try await mac.engine.devices().count == 1)
        #expect(await objects.names("pair/").isEmpty)
    }

    @Test func wrongPairingCodeGetsNothing() async throws {
        let (mac, _) = try await startedMac()
        let iphone = try TestDevice("iPhone", objects, clock: clock)
        try await iphone.engine.requestToJoin(with: PairingCode())
        #expect(try await mac.engine.joinRequest(for: PairingCode(), offeredAt: clock.now) == nil)
        await #expect(throws: SyncError.notSetUp) { try await iphone.engine.sync() }
    }

    @Test func serviceCannotAddItsOwnDevice() async throws {
        let (mac, _) = try await startedMac()
        let intruder = try PrivateKeys.generate()
        // The service can make a valid-looking next version, but not sign it.
        let own = try Keyring.create(device: "x", keys: intruder, details: .init(name: "x", isMac: true), importer: true, recovery: RecoveryCode().keys(), now: clock.now)
        let forged = try own.adding(.init(id: "y", keys: intruder.publicKeys, addedAt: clock.now), details: .init(name: "y", isMac: true), signer: "x", keys: intruder, now: clock.now)
        await objects.replace("keys/2", forged.object)
        await #expect(throws: SyncError.untrusted("keys/2")) { try await mac.engine.sync() }
    }

    @Test func removedDeviceReadsNothingNew() async throws {
        let (mac, iphone) = try await pair()
        let id = try mac.store.addPerson(named: "Owen")
        try await syncAll([mac, iphone])
        let old = try iphone.keyring()
        try await mac.engine.remove(iphone.store.device)
        try mac.store.addNote("After removal", about: id)
        try await mac.engine.sync()
        await #expect(throws: SyncError.removed) { try await iphone.engine.sync() }
        #expect(await iphone.engine.phase == .removed)
        var fresh = 0
        for (name, data) in await objects.objects where name.hasPrefix("log/\(mac.store.device)") {
            if (try? old.sealer.open(data, name: name)) == nil { fresh += 1 }
        }
        #expect(fresh == 1)

        // It can come back, but only by being approved again.
        try await mac.add(iphone)
        try await syncAll([mac, iphone])
        #expect(try iphone.store.graph().notes[id]?.count == 1)
        #expect(try await mac.engine.devices().count == 2)
    }

    @Test func movedOrAlteredObjectsAreRejected() async throws {
        let (mac, iphone) = try await pair()
        try mac.store.addPerson(named: "Owen")
        try await mac.engine.sync()
        let name = try #require(await objects.names("log/\(mac.store.device)").first)
        var data = try #require(await objects.objects[name])
        data[data.count - 1] ^= 1
        let good = await objects.objects[name]
        await objects.replace(name, data)
        #expect(try await iphone.engine.sync().rejected == [name])
        #expect(try iphone.store.graph().people.isEmpty)
        await objects.replace(name, good)
        #expect(try await iphone.engine.sync().rejected.isEmpty)
        #expect(try iphone.store.graph().people.count == 1)
    }

    @Test func sealedObjectOnlyOpensUnderItsOwnName() throws {
        let sealer = Sealer(vault: "v", keys: [1: SymmetricKey(size: .bits256)], current: 1)
        let object = try sealer.seal(Data("hello".utf8), name: "log/a/1")
        #expect(try sealer.open(object, name: "log/a/1") == Data("hello".utf8))
        #expect(throws: (any Error).self) { try sealer.open(object, name: "log/a/2") }
        #expect(throws: (any Error).self) { try Sealer(vault: "w", keys: sealer.keys, current: 1).open(object, name: "log/a/1") }
    }

    // MARK: Staying in step

    @Test func erasedNoteLeavesTheStore() async throws {
        let (mac, iphone) = try await pair()
        let id = try mac.store.addPerson(named: "Owen")
        let note = try mac.store.addNote("Secret", about: id)
        try await syncAll([mac, iphone])
        try iphone.store.delete(note)
        try await syncAll([mac, iphone], rounds: 4)
        for device in [mac, iphone] { #expect(try !device.store.entities.snapshot().entries.contains { $0.entity == note }) }
        let sealer = try mac.keyring().sealer
        struct Signed: Decodable { var body: Data }
        for (name, data) in await objects.objects where name.hasPrefix("log/") || name.hasPrefix("snap/") {
            let body = try Wire.decompress(Wire.decode(Signed.self, from: sealer.open(data, name: name)).body)
            #expect(body.range(of: Data("Secret".utf8)) == nil, "still in \(name)")
        }
        #expect(await !objects.names("snap/").isEmpty)
        let late = try TestDevice("iPad", objects, clock: clock)
        try await mac.add(late)
        try await syncAll([late, mac, iphone])
        #expect(try late.store.entities.fingerprint() == mac.store.entities.fingerprint())
    }

    @Test func stoppingAnywhereLosesNothing() async throws {
        let (mac, iphone) = try await pair()
        let owen = phone("0171 2345678")
        let id = try mac.store.addPerson(named: "Owen", identities: [owen])
        for round in 0..<40 {
            try mac.store.addNote("Note \(round)", about: id)
            try mac.store.history.save([text("\(round)", owen, "Message \(round)", at: date(2026, 12, 1, 8, round))])
            for device in [mac, iphone] {
                await objects.setFailAfter(round)
                _ = try? await device.engine.sync()
            }
        }
        await objects.setFailAfter(nil)
        // Start again from what is on disk, as after a crash.
        let restarted = try TestDevice("iPhone", objects, clock: clock, store: iphone.store, secrets: iphone.secrets)
        try await syncAll([mac, restarted])
        #expect(try restarted.store.graph().notes[id]?.count == 40)
        #expect(try restarted.store.history.count == 40)
        #expect(try restarted.store.entities.fingerprint() == mac.store.entities.fingerprint())
    }

    /// Set PEOPLE_SEEDS to run more sessions than the usual few.
    static let seeds = UInt64(ProcessInfo.processInfo.environment["PEOPLE_SEEDS"] ?? "") ?? 12

    @Test(arguments: 0..<seeds) func randomOfflineSessionsAlwaysConverge(seed: UInt64) async throws {
        var random = SeededGenerator(seed: seed)
        let (mac, iphone) = try await pair()
        let ipad = try TestDevice("iPad", objects, clock: clock)
        try await mac.add(ipad)
        var devices = [mac, iphone, ipad]
        for step in 0..<120 {
            let device = devices.randomElement(using: &random)!
            let store = device.store
            clock.advance(3600)
            let graph = try store.graph()
            let people = graph.people.keys.sorted(), notes = graph.notes.values.joined().map(\.id).sorted()
            switch Int.random(in: 0..<13, using: &random) {
            case 0, 1: try store.addPerson(named: "Person \(step)")
            case 2: if let id = people.randomElement(using: &random) { try store.edit(id) { try $0.set(Field.address, "Street \(step)") } }
            case 3: if let id = people.randomElement(using: &random) { try store.setMember(id, of: ["work", "Climbing"].randomElement(using: &random)!, to: .random(using: &random)) }
            case 4, 5: if let id = people.randomElement(using: &random) { try store.addNote("Note \(step)", about: id) }
            case 6: if let id = notes.randomElement(using: &random) { try store.setNote(id, text: "Edited \(step)") }
            case 7: if let id = notes.randomElement(using: &random) { try store.delete(id) }
            case 8: if let id = people.randomElement(using: &random) { try store.link(phone("0171 555000\(step % 10)"), to: id) }
            case 9: if let a = people.randomElement(using: &random), let b = people.randomElement(using: &random) { try store.merge(a, into: b) }
            default: try await device.engine.sync()
            }
            if step == 80 {
                // Lose one while others still have its edits in different states.
                try await mac.engine.remove(ipad.store.device)
                devices = [mac, iphone]
            }
        }
        try await syncAll(devices, rounds: 4)
        let expected = try mac.store.entities.fingerprint()
        #expect(try iphone.store.entities.fingerprint() == expected)
        #expect(try iphone.store.graph().people.keys.sorted() == mac.store.graph().people.keys.sorted())
        #expect(try iphone.store.reviewItems().map(\.id) == mac.store.reviewItems().map(\.id))

        // A device that starts from what is stored sees the same.
        let late = try TestDevice("Late", objects, clock: clock)
        try await iphone.add(late)
        try await syncAll([late] + devices, rounds: 2)
        #expect(try late.store.entities.fingerprint() == mac.store.entities.fingerprint())
    }

    @Test func folderStoreNeverOverwrites() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try FolderObjectStore(folder: folder)
        try await store.create("log/a/1", Data([1]))
        await #expect(throws: ObjectStoreError.alreadyExists("log/a/1")) { try await store.create("log/a/1", Data([2])) }
        #expect(try await store.get("log/a/1") == Data([1]))
        #expect(try await store.list("log/") == ["log/a/1"])
        try await store.delete("log/a/1")
        try await store.delete("log/a/1")
        await #expect(throws: ObjectStoreError.notFound("log/a/1")) { _ = try await store.get("log/a/1") }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 1 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
