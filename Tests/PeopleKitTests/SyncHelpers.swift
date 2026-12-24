import Foundation
import SyncKit
import Testing
@testable import PeopleKit

actor MemoryObjects: ObjectStore {
    private var objects: [String: Data] = [:]
    private var callsLeft: Int?

    /// Goes offline after so many calls.
    func setFailAfter(_ count: Int?) { callsLeft = count }

    private func step() throws {
        guard let left = callsLeft else { return }
        guard left > 0 else { throw ObjectStoreError.unavailable("offline") }
        callsLeft = left - 1
    }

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

    /// Everything in the store, by name.
    var all: [String: Data] { objects }
    func replace(with other: [String: Data]) { objects = other }
    func add(_ other: [String: Data]) { objects.merge(other) { $1 } }
}

final class MemorySecrets: SyncKit.SecretStore, @unchecked Sendable {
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

/// A device with everything the app has but its screens.
final class TestDevice: Sendable {
    let name: String
    let store: PeopleStore
    let sync: PeopleSync
    let secrets: MemorySecrets
    let folder: URL
    private let clock: TestClock

    init(_ name: String, _ objects: MemoryObjects, clock: TestClock, store: PeopleStore? = nil, secrets: MemorySecrets = MemorySecrets(), folder: URL? = nil) throws {
        self.name = name
        self.store = try store ?? makeStore()
        self.secrets = secrets
        self.clock = clock
        self.folder = folder ?? FileManager.default.temporaryDirectory.appending(path: "people-\(UUID().uuidString)")
        sync = PeopleSync(store: self.store, engine: try SyncKit.SyncEngine(
            app: PeopleSync.app, folder: self.folder, store: objects, secrets: secrets, deviceName: name, deviceKind: name.lowercased(),
            // Many tests at once would wait for the one slow chip.
            usesEnclave: false, clock: { clock.now }), place: .other(objects), clock: { clock.now })
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var id: String { get async { await sync.engine.devices().first(where: \.isThisDevice)?.id ?? "" } }

    /// Lets a new device in.
    func add(_ new: TestDevice, withFiles: Bool = true) async throws {
        let code = PairingCode(app: PeopleSync.app.id), offered = clock.now
        try await new.sync.handOver()
        try await new.sync.engine.requestToJoin(with: code, keepingEdits: true)
        #expect(try await new.sync.engine.continueJoining(with: code) == .waiting)
        #expect(try await sync.engine.joinRequest(for: code, offeredAt: offered) == nil)
        guard case .confirm = try await new.sync.engine.continueJoining(with: code) else { Issue.record("no number"); return }
        let request = try #require(try await sync.engine.joinRequest(for: code, offeredAt: offered))
        try await sync.engine.approve(request, for: code, offeredAt: offered)
        try await new.sync.engine.confirmJoining(with: code)
        #expect(try await new.sync.engine.continueJoining(with: code) == .joined)
        if withFiles { try await new.sync.syncWithFiles() } else { try await new.sync.sync() }
    }

    /// Everything the person can edit, as it shows here.
    func shown() throws -> [EntityRecord] { try EntityID.Kind.allCases.flatMap { try store.entities.records($0) } }
}

/// A Mac and an iPhone that sync with each other.
struct TestVault {
    let objects = MemoryObjects()
    let clock = TestClock()
    let code = RecoveryCode()
    let mac, iphone: TestDevice

    init(mac store: PeopleStore? = nil) async throws {
        mac = try TestDevice("Mac", objects, clock: clock, store: store)
        iphone = try TestDevice("iPhone", objects, clock: clock)
        try await mac.sync.handOver()
        try await mac.sync.engine.start(savedCode: code)
        try await mac.add(iphone)
    }

    /// Syncs everyone until nobody has news.
    func exchange(_ devices: [TestDevice]? = nil, rounds: Int = 2) async throws {
        for _ in 0..<rounds {
            clock.advance(60)
            for device in devices ?? [mac, iphone] { try await device.sync.syncWithFiles() }
        }
    }

    func expectSame(_ devices: [TestDevice]? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let devices = devices ?? [mac, iphone], first = try devices[0].shown()
        for device in devices.dropFirst() { #expect(try device.shown() == first, "\(device.name)", sourceLocation: sourceLocation) }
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

extension PeopleSync {
    /// Syncs as the shared screens do: the edits, then the history and photos.
    @discardableResult
    func syncWithFiles() async throws -> SyncReport {
        let report = try await sync()
        try await transfer()
        return report
    }
}

/// What SyncKit calls a photo.
func photoID(_ name: String) -> SyncKit.EntityID? { SyncKit.EntityID(kind: "photo", name: name) }
