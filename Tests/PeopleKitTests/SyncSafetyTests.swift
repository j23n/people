import Crypto
import Foundation
import Testing
@testable import PeopleKit

/// Hides some names from one device, as a store that lags does.
private final class HidingStore: ObjectStore, @unchecked Sendable {
    let base: MemoryStore
    var hidden: Set<String> = []
    init(_ base: MemoryStore) { self.base = base }
    func list(_ prefix: String) async throws -> [String] { try await base.list(prefix).filter { !hidden.contains($0) } }
    func get(_ name: String) async throws -> Data {
        if hidden.contains(name) { throw ObjectStoreError.notFound(name) }
        return try await base.get(name)
    }
    func create(_ name: String, _ data: Data) async throws { try await base.create(name, data) }
    func delete(_ name: String) async throws { try await base.delete(name) }
}

private struct Signed: Encodable { var signer: String; var signatures: Signatures; var body: Data }

/// Seals and signs what a device could have written itself, with the keys it
/// still has after it was removed.
private func forge(_ value: some Encodable, name: String, as device: TestDevice, ring: Keyring) throws -> Data {
    let keys = try PrivateKeys(serialized: #require(try device.secrets.read("device-keys")))
    let body = try Wire.compress(Wire.encode(value))
    let signatures = try keys.sign(Data("people/object/1\0\(name)\0".utf8) + body)
    return try ring.sealer.seal(Wire.encode(Signed(signer: device.store.device, signatures: signatures, body: body)), name: name)
}

struct SyncSafetyTests {
    let objects = MemoryStore()
    let clock = TestClock()

    func devices(_ names: String...) async throws -> [TestDevice] {
        let mac = try TestDevice("Mac", objects, isMac: true, clock: clock)
        try await mac.engine.start(savedCode: RecoveryCode())
        var devices = [mac]
        for name in names {
            let device = try TestDevice(name, objects, clock: clock)
            try await mac.add(device)
            devices.append(device)
        }
        try await syncAll(devices)
        return devices
    }

    // MARK: A removed device that still reaches the store

    @Test func removedDevicesSnapshotAndLogsAreIgnored() async throws {
        let all = try await devices("Old"), mac = all[0], old = all[1]
        try old.store.addPerson(named: "Owen")
        try await syncAll(all)
        let ring = try old.keyring(), oldID = old.store.device
        try await mac.engine.remove(oldID)
        try mac.store.addPerson(named: "Hanna")
        try await mac.engine.sync()

        let attacker = try makeStore()
        try attacker.addPerson(named: "Mallory")
        let snapshot = "snap/\(UUID().uuidString.lowercased())"
        let body = SnapshotBody(covers: [mac.store.device: 1000, oldID: 1000], at: clock.now, entities: try attacker.entities.snapshot())
        await objects.replace(snapshot, try forge(body, name: snapshot, as: old, ring: ring))
        // One in place of its own log from before it was removed.
        let log = "log/\(oldID)/1"
        await objects.replace(log, try forge(LogBody(after: [:], operations: attacker.entities.takeOutbox(number: 1)), name: log, as: old, ring: ring))

        let ipad = try TestDevice("iPad", objects, clock: clock)
        try await mac.add(ipad)
        try await syncAll([ipad, mac])
        for device in [mac, ipad] { #expect(try device.store.people(now: clock.now).map(\.name).sorted() == ["Hanna", "Owen"]) }
        #expect(await !objects.names("snap/").contains(snapshot))
    }

    @Test func removedDevicesIndexIsIgnored() async throws {
        let all = try await devices("Old", "iPad"), mac = all[0], old = all[1], ipad = all[2]
        let owen = phone("0171 2345678")
        try mac.store.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 10, 2))])
        try await syncAll(all)
        let ring = try old.keyring()
        try await mac.engine.remove(old.store.device)
        for number in [try #require(try mac.store.setting("sync.index", as: Int.self)) + 1, Int.max] {
            await objects.replace("index/\(number)", try forge(PackIndex(packs: [], names: [:]), name: "index/\(number)", as: old, ring: ring))
        }
        try await syncAll([mac, ipad])
        #expect(try ipad.store.history.count == 2)
        try mac.store.history.save([text("3", owen, "Three", at: date(2026, 12, 3))])
        try await syncAll([mac, ipad])
        #expect(try ipad.store.history.count == 3)
    }

    /// The index and the packs that a Mac wrote stay readable once it's
    /// removed, but it can't put others in their place.
    @Test func removedMacsHistoryStaysAsItWas() async throws {
        let all = try await devices("iPhone"), mac = all[0], iphone = all[1]
        let owen = phone("0171 2345678")
        try mac.store.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 10, 2))])
        try await syncAll(all)
        let ring = try mac.keyring()
        try await iphone.engine.remove(mac.store.device)

        let packs = await objects.names("hist/")
        let original = try #require(await objects.objects[packs[0]])
        await objects.replace(packs[0], try forge([text("9", owen, "Forged", at: date(2026, 12, 1))], name: packs[0], as: mac, ring: ring))
        let ipad = try TestDevice("iPad", objects, clock: clock)
        try await iphone.add(ipad)
        #expect(try await ipad.engine.sync().rejected.contains(packs[0]))
        #expect(try ipad.store.history.search("forged").isEmpty)
        await objects.replace(packs[0], original)
        try await syncAll([ipad, iphone])
        #expect(try ipad.store.history.count == 2)
    }

    // MARK: Deletions

    /// The iPhone's snapshot has logs of a removed device that don't count.
    /// It must not bring back what is deleted later.
    @Test func whatWasErasedStaysGone() async throws {
        let view = HidingStore(objects)
        let mac = try TestDevice("Mac", view, isMac: true, clock: clock)
        try await mac.engine.start(savedCode: RecoveryCode())
        let iphone = try TestDevice("iPhone", objects, clock: clock), old = try TestDevice("Old", objects, clock: clock)
        try await mac.add(iphone)
        try await mac.add(old)
        let owen = try mac.store.addPerson(named: "Owen"), note = try mac.store.addNote("Private", about: owen)
        try await syncAll([mac, iphone, old])
        let known = Set(await objects.objects.keys)
        for number in 0..<70 {
            try old.store.addNote("Late \(number)", about: owen)
            try await old.engine.sync()
        }
        try await iphone.engine.sync()
        let snapshots = Set(await objects.names("snap/"))
        #expect(!snapshots.isEmpty)
        view.hidden = Set(await objects.objects.keys).subtracting(known).filter { !$0.hasPrefix("keys/") }
        try await mac.engine.remove(old.store.device)
        view.hidden = []
        try await syncAll([iphone, mac], rounds: 4)
        try mac.store.delete(note)
        try await syncAll([mac, iphone], rounds: 5)
        #expect(await snapshots.isDisjoint(with: objects.names("snap/")))
        let new = try TestDevice("New", objects, clock: clock)
        try await mac.add(new)
        try await syncAll([new, mac, iphone])
        for device in [mac, iphone, new] {
            #expect(try device.store.entities.fingerprint()[note.rawValue] == nil)
            #expect(try device.store.graph().notes[owen]?.count == 70)
        }
    }

    /// A note that's still open on the iPhone after every device erased it.
    @Test func editingSomethingErasedSaysSo() async throws {
        let all = try await devices("iPhone"), mac = all[0], iphone = all[1]
        let note = try mac.store.addNote("Original", about: mac.store.addPerson(named: "Owen"))
        try await syncAll(all)
        try mac.store.delete(note)
        try await syncAll(all, rounds: 4)
        #expect(throws: DeletedError.self) { try iphone.store.setNote(note, text: "Written later") }
        try await syncAll(all)
        #expect(try mac.store.entities.fingerprint() == iphone.store.entities.fingerprint())
        #expect(try mac.store.entities.fingerprint()[note.rawValue] == nil)
    }

    /// It was away while a note was deleted, and still has it.
    @Test func aDeviceThatComesBackDoesntBringBackWhatWasErased() async throws {
        let all = try await devices("iPhone"), mac = all[0], iphone = all[1]
        let owen = try mac.store.addPerson(named: "Owen"), note = try mac.store.addNote("Private", about: owen)
        try await syncAll(all)
        try await mac.engine.remove(iphone.store.device)
        await #expect(throws: SyncError.removed) { try await iphone.engine.sync() }
        try mac.store.delete(note)
        try await syncAll([mac])
        try await mac.add(iphone)
        try await syncAll(all)
        for device in all { #expect(try device.store.graph().notes[owen] == nil) }
        #expect(try mac.store.entities.fingerprint() == iphone.store.entities.fingerprint())
    }

    // MARK: A database that went back

    /// A copy of the database from before the last edits, as a backup has it.
    /// The iPhone has already read logs whose numbers the copy uses again. When
    /// they're folded, the logs are gone and only a snapshot has the edits.
    @Test(arguments: [false, true], [false, true]) func aDatabaseThatWentBackLosesNoEdits(syncsFirst: Bool, isFolded: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "a.db").path, copy = folder.appending(path: "b.db").path
        let mac = try TestDevice("Mac", objects, isMac: true, clock: clock, store: PeopleStore(path: path, key: nil))
        try await mac.engine.start(savedCode: RecoveryCode())
        let iphone = try TestDevice("iPhone", objects, clock: clock)
        try await mac.add(iphone)
        let owen = try mac.store.addPerson(named: "Owen"), number = phone("0171 2345678")
        try mac.store.history.save([text("1", number, "One", at: date(2026, 12, 1))])
        try await syncAll([mac, iphone])
        try mac.store.db.executeScript("VACUUM INTO '\(copy)'")
        try mac.store.addNote("Before", about: owen)
        try mac.store.history.save([text("2", number, "Two", at: date(2026, 12, 2))])
        try await syncAll([mac, iphone])
        for number in 0..<(isFolded ? 70 : 0) {
            try mac.store.edit(owen) { try $0.set(Field.address, "Old street \(number)") }
            try await mac.engine.sync()
        }
        if isFolded { try await syncAll([iphone, mac]) }
        #expect(await objects.names("log/").contains("log/\(mac.store.device)/1") != isFolded)

        let back = try TestDevice("Mac", objects, isMac: true, clock: clock, store: PeopleStore(path: copy, key: nil), secrets: mac.secrets)
        let id = back.store.device
        if syncsFirst { try await back.engine.sync() }
        for round in 1...3 {
            try back.store.addNote("After \(round)", about: owen)
            try back.store.edit(owen) { try $0.set(Field.address, "Street \(round)") }
            try back.store.history.save([text("after-\(round)", number, "After", at: date(2026, 12, 3, round))])
            try await back.engine.sync()
            #expect(try await iphone.engine.sync().rejected.isEmpty)
        }
        try await syncAll([back, iphone])
        #expect(back.store.device != id)
        for device in [back, iphone] {
            #expect(try device.store.graph().notes[owen]?.map(\.text).sorted() == ["After 1", "After 2", "After 3", "Before"])
            #expect(try device.store.graph().person(owen)?.address == "Street 3")
            #expect(try device.store.history.count == 5)
        }
        #expect(try back.store.entities.fingerprint() == iphone.store.entities.fingerprint())
        #expect(try await back.engine.devices().map(\.name).sorted() == ["Mac", "iPhone"])
        #expect(await back.engine.importsHistory)

        // The new ID and keys are what's on disk.
        let restarted = try TestDevice("Mac", objects, isMac: true, clock: clock, store: PeopleStore(path: copy, key: nil), secrets: mac.secrets)
        try restarted.store.addNote("After a restart", about: owen)
        try await syncAll([restarted, iphone])
        #expect(try iphone.store.graph().notes[owen]?.count == 5)
    }

    /// Starting over can stop at any request, and goes on where it was.
    @Test func startingOverCanStopAnywhere() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appending(path: "b.db").path
        let mac = try TestDevice("Mac", objects, isMac: true, clock: clock)
        try await mac.engine.start(savedCode: RecoveryCode())
        let iphone = try TestDevice("iPhone", objects, clock: clock, store: PeopleStore(path: folder.appending(path: "a.db").path, key: nil))
        try await mac.add(iphone)
        let owen = try mac.store.addPerson(named: "Owen")
        try await syncAll([mac, iphone])
        try iphone.store.db.executeScript("VACUUM INTO '\(copy)'")
        try iphone.store.addNote("Before", about: owen)
        try await syncAll([iphone, mac])
        try PeopleStore(path: copy, key: nil).addNote("After", about: owen)
        for count in 0..<60 {
            let back = try TestDevice("iPhone", objects, clock: clock, store: PeopleStore(path: copy, key: nil), secrets: iphone.secrets)
            await objects.setFailAfter(count)
            _ = try? await back.engine.sync()
        }
        await objects.setFailAfter(nil)
        let back = try TestDevice("iPhone", objects, clock: clock, store: PeopleStore(path: copy, key: nil), secrets: iphone.secrets)
        try await syncAll([back, mac])
        for device in [mac, back] { #expect(try device.store.graph().notes[owen]?.map(\.text).sorted() == ["After", "Before"]) }
        #expect(try await mac.engine.devices().count == 2)
    }

    /// Without any key, someone can still put a file under a device's names.
    @Test func junkUnderADevicesNameChangesNothing() async throws {
        let all = try await devices("iPhone"), mac = all[0], iphone = all[1], id = mac.store.device
        let owen = try mac.store.addPerson(named: "Owen")
        try await syncAll(all)
        let next = try #require(await objects.names("log/\(id)/").compactMap { Int($0.split(separator: "/")[2]) }.max()) + 1
        await objects.replace("log/\(id)/\(next)", Data("junk".utf8))
        await objects.replace("seen/\(id)/999", Data("junk".utf8))
        try mac.store.addNote("Later", about: owen)
        try await syncAll(all)
        #expect(mac.store.device == id)
        #expect(try iphone.store.graph().notes[owen]?.count == 1)
    }

    // MARK: A store that lost something

    /// Whichever versions of the device list are gone, a device puts them
    /// back: also those from before it was added.
    @Test(arguments: [[1], [2], [3], [1, 2], [2, 3]]) func lostVersionsOfTheDeviceListComeBack(lost: [Int]) async throws {
        let mac = try TestDevice("Mac", objects, isMac: true, clock: clock), code = RecoveryCode()
        try await mac.engine.start(savedCode: code)
        let iphone = try TestDevice("iPhone", objects, clock: clock), ipad = try TestDevice("iPad", objects, clock: clock)
        try await mac.add(iphone)
        try await mac.add(ipad)
        try mac.store.addPerson(named: "Owen")
        try await syncAll([mac, iphone, ipad])
        let before = await objects.objects.filter { $0.key.hasPrefix("keys/") }
        #expect(before.count == 3)
        for version in lost { await objects.replace("keys/\(version)", nil) }
        try await ipad.engine.sync()
        #expect(await objects.objects.filter { $0.key.hasPrefix("keys/") } == before)
        let new = try TestDevice("New", objects, clock: clock)
        try await new.engine.recover(with: code)
        try await syncAll([new, mac, iphone, ipad])
        #expect(try new.store.people(now: clock.now).map(\.name) == ["Owen"])
    }

    /// The person deletes the app's data in iCloud's settings. Nothing comes
    /// back by itself, and any device can turn sync on again.
    @Test(arguments: [0, 1, 2]) func syncStartsAgainAfterItsDataWasDeleted(others: Int) async throws {
        let all = try await devices("iPhone"), mac = all[0], iphone = all[1]
        try mac.store.addPerson(named: "Owen")
        try mac.store.history.save([text("1", phone("0171 2345678"), "One", at: date(2026, 12, 1))])
        try await syncAll(all)
        for name in await objects.names("") { await objects.replace(name, nil) }
        for device in all { await #expect(throws: SyncError.cleared) { try await device.engine.sync() } }
        #expect(await objects.names("").isEmpty)

        try iphone.store.addPerson(named: "Hanna")
        try await mac.engine.start(savedCode: RecoveryCode())
        // However many versions the new vault has, the iPhone doesn't take it
        // for its own.
        var devices = [mac]
        for number in 0..<others {
            let device = try TestDevice("Other \(number)", objects, clock: clock)
            try await mac.add(device)
            devices.append(device)
        }
        try await syncAll(devices)
        let before = await objects.names("")
        await #expect(throws: SyncError.cleared) { try await iphone.engine.sync() }
        #expect(await objects.names("") == before)
        try await mac.add(iphone)
        devices.append(iphone)
        try await syncAll(devices)
        for device in devices {
            #expect(try device.store.people(now: clock.now).map(\.name).sorted() == ["Hanna", "Owen"])
            #expect(try device.store.history.count == 1)
        }
    }
}
