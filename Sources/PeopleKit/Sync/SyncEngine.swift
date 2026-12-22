import Crypto
import Foundation

public struct SyncDevice: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let isMac: Bool
    public let isThisDevice: Bool
    public let importsHistory: Bool
    public let addedAt: Date
    public let lastSynced: Date?
}

/// How much of the history has arrived, by month, newest first.
public struct HistoryProgress: Sendable, Equatable {
    public struct Month: Sendable, Equatable, Identifiable {
        public let id: String
        public let loaded: Int
        public let total: Int
        public var isReady: Bool { loaded == total }
    }
    public var months: [Month] = []
    public var isReady: Bool { months.allSatisfy(\.isReady) }
    public init() {}
}

public struct SyncReport: Sendable, Equatable {
    public var uploaded = 0
    public var appliedLogs = 0
    public var loadedPacks = 0
    /// Objects that couldn't be opened or weren't signed by a known device.
    /// They are left alone, and never applied.
    public var rejected: [String] = []
    /// Whether something went that another device had erased.
    var erased = false
}

/// A new device's request, already proven to come from whoever has the code.
public struct JoinRequest: Sendable, Equatable {
    public let name: String
    public let isMac: Bool
    let device: Keyring.Device
}

/// Keeps devices in step through a store that can't read anything.
///
/// Each device only ever writes to its own log. Every step is recorded in the
/// local database first, so stopping at any point loses nothing.
public actor SyncEngine {
    public enum Phase: Sendable, Equatable { case off, on, removed }

    private static let packBytes = 4_000_000
    private static let logsBeforeSnapshot = 64
    private static let snapshotAge: TimeInterval = 30 * 86400
    private static let smallPacksPerMonth = 24

    private let store: PeopleStore
    private let objects: any ObjectStore
    public var objectStore: any ObjectStore { objects }
    private let secrets: any SecretStore
    private let details: Keyring.Details
    private let state: SyncState
    private let clock: @Sendable () -> Date
    private var keys: PrivateKeys?
    private var keyring: Keyring?
    private var running: Task<SyncReport, Error>?
    public private(set) var phase: Phase = .off

    private var db: Database { store.db }
    private var device: String { store.device }
    private var now: Date { clock() }

    public init(store: PeopleStore, objects: any ObjectStore, secrets: any SecretStore, deviceName: String, isMac: Bool,
                clock: @escaping @Sendable () -> Date = { Date() }) throws {
        self.store = store
        self.objects = objects
        self.secrets = secrets
        self.clock = clock
        details = .init(name: deviceName, isMac: isMac)
        state = try SyncState(db: store.db)
        if let object: Data = try store.setting("sync.keyring"), let stored = try secrets.read(store.setting("sync.keysName") ?? "device-keys") {
            let keys = try PrivateKeys(serialized: stored)
            self.keys = keys
            keyring = try Keyring.open(trusted: object, device: store.device, keys: keys)
            phase = try store.setting("sync.removed") ?? false ? .removed : .on
        }
    }

    // MARK: Turning sync on

    /// Whether this account already has a vault, so this device should join it.
    public func vaultExists() async throws -> Bool { try await !objects.list("keys/").isEmpty }

    /// Sets up the first device. Call only once the person has confirmed that
    /// they saved the code, because this is where uploading begins.
    public func start(savedCode code: RecoveryCode) async throws {
        // With sync on, only when the data in iCloud was deleted.
        guard try await !vaultExists() else {
            if phase == .on { return }
            throw SyncError.alreadySetUp
        }
        try becomeNewDeviceIfNeeded()
        let keys = try PrivateKeys.generate()
        let created = try Keyring.create(device: device, keys: keys, details: details, importer: details.isMac, recovery: code.keys(), now: now)
        do { try await objects.create(created.name, created.object) } catch ObjectStoreError.alreadyExists { throw SyncError.alreadySetUp }
        try adopt(created, keys: keys)
        try store.setSetting("sync.recoverySavedAt", to: now)
    }

    public var recoveryCodeSavedAt: Date? { (try? store.setting("sync.recoverySavedAt")) ?? keyring?.createdAt }

    private func adopt(_ keyring: Keyring, keys: PrivateKeys) throws {
        try secrets.write("device-keys", keys.serialize())
        try db.transaction {
            try store.setSetting("sync.removed", to: false)
            try store.setSetting("sync.keysName", to: nil as String?)
            try remember(keyring)
        }
        self.keys = keys
        phase = .on
    }

    private func remember(_ keyring: Keyring) throws {
        // Another call may have moved further on while this one was waiting.
        if let current = self.keyring, current.vault == keyring.vault, current.version >= keyring.version { return }
        try db.transaction {
            try store.setSetting("sync.keyring", to: keyring.object)
            try keepCopy(of: keyring.version, keyring.object)
        }
        self.keyring = keyring
    }

    /// A device that was removed can't come back under its old name, because
    /// everything written under that name is ignored from then on.
    private func becomeNewDeviceIfNeeded() throws {
        guard try store.setting("sync.keyring", as: Data.self) != nil else { return }
        try db.transaction {
            try state.reset()
            let id = UUID().uuidString.lowercased()
            try db.execute("UPDATE settings SET value = ? WHERE key = 'device'", [.blob(Data(id.utf8))])
            for key in ["sync.keyring", "sync.index", "sync.indexSigner", "sync.seen", "sync.lastSynced", "sync.former", "sync.replacing"] { try store.setSetting(key, to: nil as Data?) }
            try db.execute("DELETE FROM settings WHERE key LIKE 'sync.keys/%'")
            store.entities.device = id
            try store.entities.enqueueEverything()
            try db.execute("UPDATE items SET pack = NULL")
        }
        keyring = nil
        phase = .off
    }

    // MARK: Adding a device

    private struct RequestMessage: Codable { var device: Keyring.Device; var details: Keyring.Details }
    private struct ReplyMessage: Codable { var version: Int; var hash: Data; var requester: PublicKeys }

    /// On the new device: sends its public keys for the other one to approve.
    public func requestToJoin(with code: PairingCode) async throws {
        guard try await vaultExists() else { throw SyncError.notSetUp }
        try becomeNewDeviceIfNeeded()
        let keys = try PrivateKeys.generate()
        self.keys = keys
        let message = RequestMessage(device: .init(id: device, keys: keys.publicKeys, addedAt: now), details: details)
        do {
            try await objects.create("\(code.place)/request", code.protect(Wire.encode(message), as: "request"))
        } catch ObjectStoreError.alreadyExists { throw SyncError.codeExpired }
    }

    /// On the new device: true once the other device approved it.
    public func finishJoining(with code: PairingCode) async throws -> Bool {
        guard let keys else { throw SyncError.notSetUp }
        let place = "\(code.place)/reply"
        guard try await objects.list(place).contains(place) else { return false }
        let reply: ReplyMessage
        do { reply = try Wire.decode(ReplyMessage.self, from: code.open(await objects.get(place), as: "reply")) } catch let error as ObjectStoreError { throw error } catch { throw SyncError.untrusted("reply") }
        let object = try await objects.get(Keyring.name(reply.version))
        // The code proves the hash, and the hash proves the list of devices.
        guard Keyring.hash(object) == reply.hash, reply.requester == keys.publicKeys else { throw SyncError.untrusted("keys/\(reply.version)") }
        try adopt(Keyring.open(trusted: object, device: device, keys: keys), keys: keys)
        try? await objects.delete(place)
        return true
    }

    /// On a device already in use: the new device's request, once it arrives.
    public func joinRequest(for code: PairingCode, offeredAt: Date) async throws -> JoinRequest? {
        guard now.timeIntervalSince(offeredAt) < PairingCode.lifetime else {
            try? await cancelOffer(code)
            throw SyncError.codeExpired
        }
        let place = "\(code.place)/request"
        guard try await objects.list(place).contains(place) else { return nil }
        guard let data = try? await code.open(objects.get(place), as: "request"), let message = try? Wire.decode(RequestMessage.self, from: data) else {
            throw SyncError.untrusted("request")
        }
        return JoinRequest(name: message.details.name, isMac: message.details.isMac, device: message.device)
    }

    /// Call only after the person approved the device by name.
    public func approve(_ request: JoinRequest, for code: PairingCode, offeredAt: Date) async throws {
        guard now.timeIntervalSince(offeredAt) < PairingCode.lifetime else { throw SyncError.codeExpired }
        try await changeKeyring { ring, keys, device, now in
            var entry = request.device
            entry.addedAt = now
            return try ring.adding(entry, details: .init(name: request.name, isMac: request.isMac), signer: device, keys: keys, now: now)
        }
        guard let keyring else { throw SyncError.notSetUp }
        let reply = ReplyMessage(version: keyring.version, hash: keyring.hash, requester: request.device.keys)
        try await objects.create("\(code.place)/reply", code.protect(Wire.encode(reply), as: "reply"))
        try? await objects.delete("\(code.place)/request")
    }

    /// Makes a code useless, whether or not anyone used it.
    public func cancelOffer(_ code: PairingCode) async throws { try await objects.delete("\(code.place)/request") }

    /// Opens the vault without another device.
    public func recover(with code: RecoveryCode) async throws {
        let versions = try await objects.list("keys/").compactMap { Int($0.dropFirst(5)) }.sorted()
        guard versions.first == 1, versions == Array(1...versions.count) else { throw SyncError.notSetUp }
        var chain: [Data] = []
        for version in versions { chain.append(try await objects.get(Keyring.name(version))) }
        let recovery = try code.keys()
        let opened = try Keyring.recover(chain, with: recovery)
        try becomeNewDeviceIfNeeded()
        let keys = try PrivateKeys.generate()
        let joined = try opened.adding(.init(id: device, keys: keys.publicKeys, addedAt: now), details: details, signer: Keyring.recoveryID, keys: recovery, now: now)
        try await objects.create(joined.name, joined.object)
        try adopt(joined, keys: keys)
        try store.setSetting("sync.recoverySavedAt", to: opened.createdAt)
    }

    // MARK: Managing devices

    public func devices() throws -> [SyncDevice] {
        guard let keyring else { return [] }
        let seen = try state.seen()
        let own: Date? = try store.setting("sync.lastSynced")
        return keyring.devices.map { entry in
            let details = keyring.details[entry.id]
            return SyncDevice(id: entry.id, name: details?.name ?? "Unnamed device", isMac: details?.isMac ?? false, isThisDevice: entry.id == device,
                              importsHistory: keyring.importer == entry.id, addedAt: entry.addedAt, lastSynced: entry.id == device ? own : seen[entry.id]?.body.at)
        }.sorted { ($0.isThisDevice ? 0 : 1, $0.addedAt) < ($1.isThisDevice ? 0 : 1, $1.addedAt) }
    }

    /// Names of current and former devices, to say where an edit came from.
    public func deviceNames() -> [String: String] { keyring?.details.mapValues(\.name) ?? [:] }
    public var importsHistory: Bool { keyring?.importer == device }

    public func remove(_ id: String) async throws {
        // Read as much as possible of what it wrote before drawing the line.
        _ = try await sync()
        try await changeKeyring { ring, keys, device, now in
            guard ring.devices.contains(where: { $0.id == id }) else { return nil }
            return try ring.removing(id, lastLog: self.state.applied()[id] ?? 0, signer: device, keys: keys, now: now)
        }
        // Nothing that device signed counts any more. So this one stores a
        // snapshot and an index of its own, now if it can.
        _ = try? await sync()
    }

    public func makeImporter(_ id: String) async throws {
        try await changeKeyring { ring, keys, device, now in
            ring.importer == id ? nil : try ring.settingImporter(id, signer: device, keys: keys, now: now)
        }
    }

    /// Writes the next version. When another device got there first, starts
    /// again from what it wrote.
    private func changeKeyring(_ next: (Keyring, PrivateKeys, String, Date) throws -> Keyring?) async throws {
        for _ in 0..<5 {
            try await readKeyring()
            guard let keyring, let keys else { throw SyncError.notSetUp }
            guard let changed = try next(keyring, keys, device, now) else { return }
            do {
                try await objects.create(changed.name, changed.object)
                try remember(changed)
                return
            } catch ObjectStoreError.alreadyExists { continue }
        }
        throw ObjectStoreError.unavailable("keys")
    }

    private func readKeyring() async throws {
        guard var current = keyring, var keys else { throw SyncError.notSetUp }
        let versions = try await Set(objects.list("keys/").compactMap { Int($0.dropFirst(5)) })
        try await putBackLostVersions(versions, current)
        try await copyEarlierVersions(versions, current)
        while versions.contains(current.version + 1) {
            let object = try await objects.get(Keyring.name(current.version + 1))
            do { current = try current.advanced(with: object, device: device, keys: keys) } catch SyncError.removed {
                // Unless this device wrote that version itself, to start over,
                // and stopped before it was done.
                if let id: String = try store.setting("sync.replacing"), let stored = try secrets.read(Self.keysName(id)),
                   let ring = try? current.advanced(with: object, device: id, keys: PrivateKeys(serialized: stored)) {
                    try finishStartingOver(as: id, ring)
                    guard let own = self.keys else { throw SyncError.notSetUp }
                    (current, keys) = (ring, own)
                    continue
                }
                phase = .removed
                try store.setSetting("sync.removed", to: true)
                throw SyncError.removed
            }
            try remember(current)
        }
    }

    // Every device keeps a copy of every version. Without all of them, the
    // recovery code can't open the vault, and without the newest nobody can
    // tell who is in it.

    private func copy(of version: Int) throws -> Data? { try store.setting("sync.keys/\(version)") }
    private func keepCopy(of version: Int, _ object: Data) throws { try store.setSetting("sync.keys/\(version)", to: object) }

    /// Versions are never deleted. When the store lacks some, writes them
    /// again, if what's left is from this vault.
    private func putBackLostVersions(_ versions: Set<Int>, _ current: Keyring) async throws {
        let missing = (1...current.version).filter { !versions.contains($0) }
        // This device's newest read marker is always there, so without it
        // the versions may be another vault's.
        let marker: Int = try store.setting("sync.seenNumber") ?? 0
        let markers = try await objects.list("seen/\(device)/"), hasMarker = marker == 0 || markers.contains("seen/\(device)/\(marker)")
        guard !missing.isEmpty || !hasMarker else { return }
        guard !versions.isEmpty else { throw SyncError.cleared }
        for version in versions.sorted(by: >) {
            guard let own = try copy(of: version) else { continue }
            // Another vault, which a device set up after this one was cleared.
            guard try await objects.get(Keyring.name(version)) == own else { throw SyncError.cleared }
            for lost in missing {
                guard let object = try copy(of: lost) else { continue }
                do { try await objects.create(Keyring.name(lost), object) } catch ObjectStoreError.alreadyExists {}
            }
            return
        }
        if !versions.contains(current.version) { throw SyncError.wentBackwards("keys") }
    }

    /// Copies the versions from before this device was added. Each one's hash
    /// is in the version after it.
    private func copyEarlierVersions(_ versions: Set<Int>, _ current: Keyring) async throws {
        var next = current.object
        for version in stride(from: current.version, through: 1, by: -1) {
            if let own = try copy(of: version) {
                next = own
                continue
            }
            if version == current.version { try keepCopy(of: version, next); continue }
            guard versions.contains(version) else { return }
            let object = try await objects.get(Keyring.name(version))
            guard try Keyring.previous(of: next) == Keyring.hash(object) else { return }
            try keepCopy(of: version, object)
            next = object
        }
    }

    // MARK: Starting over

    /// What the store has shows that this device's database went back.
    private struct WentBack: Error {}

    private static func keysName(_ device: String) -> String { "device-keys/" + device }

    /// Whether the store knows of a log or read marker of this device's that it
    /// doesn't remember writing. Its numbers are taken then, and whatever it
    /// wrote under them would never be read.
    private func wentBack(_ report: inout SyncReport) async throws -> Bool {
        try await readSeen(&report)
        try await readSnapshotInfos(&report)
        let known = try state.applied()[device] ?? 0
        let listed = try await Set(objects.list("log/\(device)/").compactMap { Self.parseLog($0)?.number })
        let readByOthers = try (currentSeen().map { $0.applied[device] ?? 0 } + currentSnapshots().map { $0.covers[device] ?? 0 }).max() ?? 0
        if readByOthers > known { return true }
        // Something was read under a number that's still waiting here. If it's
        // in the store, the upload compares the two.
        if let waiting = try state.firstWaitingLog(), readByOthers >= waiting, !listed.contains(waiting) { return true }
        for number in listed where number > known { if try await isMine("log/\(device)/\(number)") { return true } }
        let lastSeen: Int = try store.setting("sync.seenNumber") ?? 0
        for number in try await objects.list("seen/\(device)/").compactMap({ Self.parseLog($0)?.number }) where number > lastSeen {
            if try await isMine("seen/\(device)/\(number)") { return true }
        }
        return false
    }

    private func isMine(_ name: String) async throws -> Bool {
        do { return try await openSigned(name).signer == device } catch is SyncError { return false } catch ObjectStoreError.notFound { return false }
    }

    /// Takes a new ID and new keys, and sends everything again under it. The
    /// old ID's logs still count, as far as they're there.
    private func startOver() async throws {
        let id: String
        if let begun: String = try store.setting("sync.replacing") { id = begun } else {
            id = UUID().uuidString.lowercased()
            try secrets.write(Self.keysName(id), PrivateKeys.generate().serialize())
            try store.setSetting("sync.replacing", to: id)
        }
        guard let stored = try secrets.read(Self.keysName(id)) else { throw SyncError.notSetUp }
        let new = Keyring.Device(id: id, keys: try PrivateKeys(serialized: stored).publicKeys, addedAt: now)
        let old = device
        var lastLog = try max(sentLogs(), currentSnapshots().compactMap { $0.covers[old] }.max() ?? 0)
        while try await isMine("log/\(old)/\(lastLog + 1)") { lastLog += 1 }
        try await changeKeyring { ring, keys, device, now in
            guard device == old, ring.isCurrent(old) else { return nil }
            return try ring.replacing(old, lastLog: lastLog, with: new, signer: old, keys: keys, now: now)
        }
        if device == old, let keyring, keyring.isCurrent(id) { try finishStartingOver(as: id, keyring) }
    }

    /// How many of this device's logs went up, as far as it remembers.
    private func sentLogs() throws -> Int { try state.firstWaitingLog().map { $0 - 1 } ?? state.applied()[device] ?? 0 }

    private func finishStartingOver(as id: String, _ ring: Keyring) throws {
        guard let stored = try secrets.read(Self.keysName(id)) else { throw SyncError.notSetUp }
        let keys = try PrivateKeys(serialized: stored), old = device
        let oldKeys: String = try store.setting("sync.keysName") ?? "device-keys"
        try db.transaction {
            let sent = try min(sentLogs(), ring.removed.first { $0.id == old }?.lastLog ?? 0)
            for name in try state.waitingUploads() { try dropUpload(name) }
            try state.setApplied(old, sent)
            try store.entities.forgetArrivals(from: old, after: sent)
            try db.execute("UPDATE settings SET value = ? WHERE key = 'device'", [.blob(Data(id.utf8))])
            try store.entities.enqueueEverything()
            for key in ["sync.seen", "sync.seenNumber", "sync.replacing"] { try store.setSetting(key, to: nil as Data?) }
            try store.setSetting("sync.former", to: old)
            try store.setSetting("sync.keysName", to: Self.keysName(id))
            try store.setSetting("sync.keyring", to: ring.object)
            try keepCopy(of: ring.version, ring.object)
        }
        store.entities.device = id
        keyring = ring
        self.keys = keys
        try? secrets.remove(oldKeys)
    }

    // MARK: Syncing

    /// Sends and fetches everything new. A second call while one is running
    /// waits for that one instead of starting again.
    @discardableResult
    public func sync(progress: (@Sendable (HistoryProgress) -> Void)? = nil) async throws -> SyncReport {
        if let running { return try await running.value }
        let task = Task { try await run(progress) }
        running = task
        defer { running = nil }
        return try await task.value
    }

    private func run(_ progress: (@Sendable (HistoryProgress) -> Void)?) async throws -> SyncReport {
        do { return try await runOnce(progress) } catch is WentBack {
            try await startOver()
            return try await runOnce(progress)
        }
    }

    private func runOnce(_ progress: (@Sendable (HistoryProgress) -> Void)?) async throws -> SyncReport {
        guard phase != .removed else { throw SyncError.removed }
        var report = SyncReport()
        try await readKeyring()
        if try await wentBack(&report) { throw WentBack() }
        try await upload(&report)
        try await readSnapshotsIfNew(&report)
        try await readLogs(&report)
        try dropSurplusFromRemovedDevices()
        try await writeLogs(&report)
        try await syncHistory(&report, progress)
        try await writeSeen(&report)
        try await cleanUp(&report)
        try store.setSetting("sync.lastSynced", to: now)
        if report.appliedLogs > 0 || report.loadedPacks > 0 || report.erased { store.didChange() }
        return report
    }

    public var lastSynced: Date? { try? store.setting("sync.lastSynced") }

    // MARK: Sealing

    private struct Signed: Codable { var signer: String; var signatures: Signatures; var body: Data }

    private static func message(_ name: String, _ body: Data) -> Data { Data("people/object/1\0\(name)\0".utf8) + body }

    private func seal(_ body: Data, name: String) throws -> Data {
        guard let keyring, let keys else { throw SyncError.notSetUp }
        return try keyring.sealer.seal(Wire.encode(Signed(signer: device, signatures: keys.sign(Self.message(name, body)), body: body)), name: name)
    }

    /// Opens an object that a device in the vault signed, or one that was in it
    /// if `removed` allows that. A removed device still has old vault keys and
    /// may still reach the store, so what it signed proves nothing.
    private func openSigned(_ name: String, removed: Bool = false) async throws -> (body: Data, signer: String) {
        guard let keyring else { throw SyncError.notSetUp }
        let object = try await objects.get(name)
        let signed: Signed
        do { signed = try Wire.decode(Signed.self, from: keyring.sealer.open(object, name: name)) } catch { throw SyncError.damaged(name) }
        guard try removed || isTrusted(signed.signer), let signer = keyring.keys(of: signed.signer),
              signer.verify(signed.signatures, over: Self.message(name, signed.body)) else { throw SyncError.untrusted(name) }
        return (signed.body, signed.signer)
    }

    /// Whether what `signer` wrote counts here: a device in the vault, or this
    /// one under the ID it had before it started over.
    private func isTrusted(_ signer: String) throws -> Bool {
        try keyring?.isCurrent(signer) == true || signer == store.setting("sync.former")
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ body: Data, _ name: String) throws -> T {
        do { return try Wire.decode(type, from: Wire.decompress(body)) } catch { throw SyncError.damaged(name) }
    }

    /// Opens an object and checks who wrote it. `writer` is who must have.
    private func open<T: Decodable>(_ type: T.Type, name: String, writer: String? = nil, removed: Bool = false) async throws -> (T, signer: String) {
        let (body, signer) = try await openSigned(name, removed: removed)
        guard writer == nil || writer == signer else { throw SyncError.untrusted(name) }
        return (try Self.decode(type, body, name), signer)
    }

    private func enqueue(_ name: String, _ value: some Encodable) throws {
        try state.enqueue(name, Wire.compress(Wire.encode(value)))
    }

    private func upload(_ report: inout SyncReport) async throws {
        var clashes = 0
        while let next = try state.nextUpload() {
            if !importsHistory, next.name.hasPrefix("hist/") || next.name.hasPrefix("index/") {
                // Another Mac took over importing before this went out.
                try dropUpload(next.name)
                continue
            }
            do { try await objects.create(next.name, seal(next.body, name: next.name)) } catch ObjectStoreError.alreadyExists {
                guard try await isSent(next.name, next.body) else {
                    clashes += 1
                    guard clashes < 5 else { throw ObjectStoreError.unavailable(next.name) }
                    continue
                }
            }
            try state.finishUpload(next.name)
            report.uploaded += 1
        }
    }

    /// Whether the object that has the name already is this one, sent just
    /// before the app was stopped. Otherwise makes way for it, or gives up the
    /// name.
    private func isSent(_ name: String, _ body: Data) async throws -> Bool {
        do {
            let there = try await openSigned(name)
            if there.signer == device, there.body == body { return true }
            if name.hasPrefix("index/") {
                // Another Mac was importing at the same time.
                try dropUpload(name)
                return false
            }
            if there.signer == device { throw WentBack() }
        } catch ObjectStoreError.notFound { return false } catch is SyncError {}
        // Nobody in the vault wrote it.
        try await objects.delete(name)
        return false
    }

    /// Takes something out of the queue for good, without losing what's in it:
    /// messages wait to be packed again, and the index in the store counts.
    private func dropUpload(_ name: String) throws {
        try db.transaction {
            if name.hasPrefix("index/") {
                // Later ones build on it.
                let waiting = try state.waitingUploads().filter { $0.hasPrefix("index/") }
                guard let first = waiting.compactMap(Self.parseIndex).min() else { return }
                for name in waiting { try state.finishUpload(name) }
                try store.setSetting("sync.index", to: first - 1)
                // Reads that one again, in place of this device's idea of it.
                try store.setSetting("sync.indexSigner", to: nil as String?)
                try store.setSetting("sync.indexStale", to: true)
                return
            }
            try state.finishUpload(name)
            if name.hasPrefix("hist/") {
                try state.forgetPack(name)
                try db.execute("UPDATE items SET pack = NULL WHERE pack = ?", [.text(name)])
            }
        }
    }

    // MARK: Edits

    private func writeLogs(_ report: inout SyncReport) async throws {
        while try store.entities.waitingEdits > 0 {
            try db.transaction {
                let applied = try state.applied()
                let number = (applied[device] ?? 0) + 1
                let operations = try store.entities.takeOutbox(number: number)
                try enqueue("log/\(device)/\(number)", LogBody(after: applied, operations: operations))
                try state.setApplied(device, number)
            }
            try await upload(&report)
        }
    }

    private static func parseLog(_ name: String) -> (device: String, number: Int)? {
        let parts = name.split(separator: "/")
        guard parts.count == 3, let number = Int(parts[2]) else { return nil }
        return (String(parts[1]), number)
    }

    private func readLogs(_ report: inout SyncReport) async throws {
        guard let keyring else { throw SyncError.notSetUp }
        // A removed device could change its own logs. So what it wrote before
        // its removal counts only through a snapshot of a device that read it.
        let limits = keyring.limits
        var bodies: [String: LogBody] = [:]
        var retriedSnapshots = false
        while true {
            let waiting = try await Set(objects.list("log/")).subtracting(bodies.keys)
            var progressed = false, blocked = false
            repeat {
                progressed = false
                let applied = try state.applied()
                blocked = keyring.removed.contains { applied[$0.id] ?? 0 < $0.lastLog }
                for (writer, logs) in Dictionary(grouping: (waiting.union(bodies.keys)).compactMap(Self.parseLog), by: \.device)
                where try writer != device && isTrusted(writer) {
                    let next = (applied[writer] ?? 0) + 1
                    let numbers = Set(logs.map(\.number)).filter { $0 >= next && $0 <= limits[writer] ?? .max }
                    guard !numbers.isEmpty else { continue }
                    guard numbers.contains(next) else { blocked = true; continue }
                    let name = "log/\(writer)/\(next)"
                    if bodies[name] == nil {
                        do { bodies[name] = try await open(LogBody.self, name: name, writer: writer).0 } catch is ObjectStoreError {
                            blocked = true
                            continue
                        } catch is SyncError {
                            if !report.rejected.contains(name) { report.rejected.append(name) }
                            continue
                        }
                    }
                    guard let body = bodies[name] else { continue }
                    let ready = body.after.allSatisfy { other, number in
                        other == writer || other == device || (applied[other] ?? 0) >= min(number, limits[other] ?? .max)
                    }
                    guard ready else { blocked = true; continue }
                    try db.transaction {
                        try store.entities.apply(body.operations, from: writer, number: next, at: now)
                        try state.setApplied(writer, next)
                    }
                    bodies[name] = nil
                    report.appliedLogs += 1
                    progressed = true
                }
            } while progressed
            // Logs this device still needed may have been folded into a snapshot.
            guard blocked, !retriedSnapshots else { return }
            retriedSnapshots = true
            try await readSnapshots(&report)
        }
    }

    /// Edits this device read from a removed one, past the point where the
    /// others stop reading, are passed on as this device's own.
    private func dropSurplusFromRemovedDevices() throws {
        guard let keyring else { return }
        let applied = try state.applied()
        let surplus = keyring.removed.filter { (applied[$0.id] ?? 0) > $0.lastLog }
        guard !surplus.isEmpty else { return }
        try db.transaction {
            try store.entities.enqueueEverything()
            for removed in surplus {
                try state.setApplied(removed.id, removed.lastLog)
                try store.entities.forgetArrivals(from: removed.id, after: removed.lastLog)
            }
        }
    }

    // MARK: Snapshots

    /// A device that knows nothing yet starts from a snapshot.
    private func readSnapshotsIfNew(_ report: inout SyncReport) async throws {
        if try state.applied().keys.allSatisfy({ $0 == device }) { try await readSnapshots(&report) }
    }

    private func readSnapshots(_ report: inout SyncReport) async throws {
        try await readSnapshotInfos(&report)
        guard let keyring else { return }
        for info in try state.snapshots() where try isTrusted(info.signer) {
            let known = try state.applied()
            guard keyring.counted(info.covers).contains(where: { $0.key != device && $0.value > known[$0.key] ?? 0 }),
                  let body = try await openSnapshot(info.name, &report) else { continue }
            try db.transaction {
                try store.entities.apply(body.entities)
                let applied = try state.applied()
                // Including logs that don't count, which `dropSurplusFromRemovedDevices`
                // passes on.
                for (writer, number) in body.covers where writer != device && number > applied[writer] ?? 0 { try state.setApplied(writer, number) }
            }
            report.appliedLogs += 1
        }
    }

    /// Notes the snapshots that are new in the store, and forgets those that
    /// are gone.
    private func readSnapshotInfos(_ report: inout SyncReport) async throws {
        let stored = try await Set(objects.list("snap/")), known = try Set(state.snapshots().map(\.name))
        for name in stored.subtracting(known).sorted() { _ = try await openSnapshot(name, &report) }
        for name in known.subtracting(stored) { try state.forgetSnapshot(name) }
    }

    /// Those written by a device that is in the vault, the oldest first.
    private func currentSnapshots() throws -> [SyncState.SnapshotInfo] {
        try state.snapshots().filter { keyring?.isCurrent($0.signer) ?? false }
    }

    private func openSnapshot(_ name: String, _ report: inout SyncReport) async throws -> SnapshotBody? {
        do {
            let (body, signer) = try await open(SnapshotBody.self, name: name, removed: true)
            try state.setSnapshot(.init(name: name, signer: signer, covers: body.covers, at: body.at))
            // One a removed device wrote is only noted, to delete it later.
            guard try isTrusted(signer) else { return nil }
            if try store.entities.eraseWhatOthersErased(body.entities) { report.erased = true }
            return body
        } catch ObjectStoreError.notFound { return nil } catch is SyncError {
            if !report.rejected.contains(name) { report.rejected.append(name) }
            return nil
        }
    }

    // MARK: What others have read

    private func writeSeen(_ report: inout SyncReport) async throws {
        let applied = try state.applied(), index: Int = try store.setting("sync.index") ?? 0
        let last: SyncState.Seen? = try store.setting("sync.seen")
        guard last?.applied != applied || last?.index != index else { return }
        let number = (try store.setting("sync.seenNumber", as: Int.self) ?? 0) + 1
        try db.transaction {
            let body = SyncState.Seen(applied: applied, index: index, at: now)
            try enqueue("seen/\(device)/\(number)", body)
            try store.setSetting("sync.seen", to: body)
            try store.setSetting("sync.seenNumber", to: number)
        }
        try await upload(&report)
        for name in try await objects.list("seen/\(device)/") where Self.parseLog(name).map({ $0.number < number }) ?? false { try await objects.delete(name) }
    }

    private func readSeen(_ report: inout SyncReport) async throws {
        let known = try state.seen()
        let latest = Dictionary(grouping: try await objects.list("seen/").compactMap(Self.parseLog), by: \.device).compactMapValues { $0.map(\.number).max() }
        for (writer, number) in latest where writer != device && keyring?.isCurrent(writer) == true && number > known[writer]?.number ?? 0 {
            let name = "seen/\(writer)/\(number)"
            do { try state.setSeen(writer, number, await open(SyncState.Seen.self, name: name, writer: writer).0) } catch ObjectStoreError.notFound {} catch is SyncError { report.rejected.append(name) }
        }
    }

    private func currentSeen() throws -> [SyncState.Seen] { try state.seen().filter { keyring?.isCurrent($0.key) ?? false }.map(\.value.body) }

    // MARK: Tidying up

    /// Folds old logs into a snapshot, erases deleted entities, and removes
    /// what every device has read.
    private func cleanUp(_ report: inout SyncReport) async throws {
        try await readSeen(&report)
        guard let keyring else { return }
        let applied = try state.applied(), seen = try state.seen()
        let others = keyring.devices.map(\.id).filter { $0 != device }
        func seenByAll(_ writer: String, _ number: Int) -> Bool {
            (applied[writer] ?? 0) >= number && others.allSatisfy { other in (seen[other]?.body.applied[writer] ?? 0) >= number }
        }

        try await readSnapshotInfos(&report)

        // An edit made without knowing about a deletion would bring the entity
        // back, so only erase it once every such edit must have arrived.
        let caughtUp = others.allSatisfy { other in (applied[other] ?? 0) >= (seen[other]?.body.applied[other] ?? 0) }
        let erased = caughtUp ? try store.entities.purge(seenEverywhere: seenByAll) : 0

        let logs = try await objects.list("log/").compactMap(Self.parseLog), limits = keyring.limits
        let newest = try currentSnapshots().last, covered = keyring.counted(newest?.covers ?? [:])
        let uncovered = logs.filter { keyring.isCurrent($0.device) && $0.number > covered[$0.device] ?? 0 }.count
        let isOld = newest.map { now.timeIntervalSince($0.at) > Self.snapshotAge } ?? false
        // What a removed device wrote is only in a snapshot, and so is what was
        // in logs that are gone. If a removed device wrote that snapshot, it
        // takes another.
        let hasGap = keyring.counted(applied).contains { writer, number in
            let next = (covered[writer] ?? 0) + 1
            guard number >= next else { return false }
            if let limit = limits[writer] { return number >= limit }
            return !logs.contains { $0.device == writer && $0.number == next }
        }
        if hasGap || erased > 0 || uncovered >= Self.logsBeforeSnapshot || (isOld && uncovered > 0) { try await writeSnapshot(&report) }

        // Those of removed devices, once this one has read all that the others
        // have, so that nothing is only in there.
        let isBehind = seen.contains { device, marker in
            keyring.isCurrent(device) && keyring.counted(marker.body.applied).contains { $0.value > applied[$0.key] ?? 0 }
        }
        if !isBehind {
            for old in try state.snapshots() where !keyring.isCurrent(old.signer) {
                try await objects.delete(old.name)
                try state.forgetSnapshot(old.name)
            }
        }

        guard let covers = try currentSnapshots().last?.covers else { return }
        for log in logs {
            let isCovered = log.number <= covers[log.device] ?? 0
            if let limit = limits[log.device] {
                guard log.number > limit || covers[log.device] ?? 0 >= limit else { continue }
            } else if !isCovered || !seenByAll(log.device, log.number) { continue }
            try await objects.delete("log/\(log.device)/\(log.number)")
        }
        for name in try await objects.list("seen/") where Self.parseLog(name).map({ limits[$0.device] != nil }) ?? false { try await objects.delete(name) }
    }

    private func writeSnapshot(_ report: inout SyncReport) async throws {
        let name = "snap/\(UUID().uuidString.lowercased())"
        let body = try db.transaction {
            let body = SnapshotBody(covers: try state.applied(), at: now, entities: try store.entities.snapshot())
            try enqueue(name, body)
            return body
        }
        try await upload(&report)
        // Check that it can be read back before anything it replaces goes away.
        let written = try await open(SnapshotBody.self, name: name, writer: device).0
        guard written.covers == body.covers, written.entities.entries.count == body.entities.entries.count else { throw SyncError.damaged(name) }
        // Logs that don't count don't make an old one worth keeping, with what
        // was erased since.
        for old in try currentSnapshots() where keyring?.counted(old.covers).allSatisfy({ $0.value <= body.covers[$0.key] ?? 0 }) == true {
            try await objects.delete(old.name)
            try state.forgetSnapshot(old.name)
        }
        try state.setSnapshot(.init(name: name, signer: device, covers: body.covers, at: body.at))
    }

    // MARK: History

    private static func parseIndex(_ name: String) -> Int? { Int(name.dropFirst("index/".count)).flatMap { $0 > 0 ? $0 : nil } }

    private func syncHistory(_ report: inout SyncReport, _ progress: (@Sendable (HistoryProgress) -> Void)?) async throws {
        try await readIndex(&report)
        try await signIndexAgain()
        let complete = try await readPacks(&report, progress)
        // A Mac that takes over importing first needs what the last one stored,
        // or it would store everything a second time.
        if importsHistory, complete { try await writePacks(&report) }
    }

    private func readIndex(_ report: inout SyncReport) async throws {
        let known: Int = try store.setting("sync.index") ?? 0
        let mustReadAgain = try store.setting("sync.indexSigner", as: String.self) == nil
        let numbers = try await objects.list("index/").compactMap(Self.parseIndex)
        guard let latest = numbers.max() else { return }
        guard latest >= known else { throw SyncError.wentBackwards("index") }
        // The newest one that counts. A removed device may have written others.
        for number in numbers.sorted(by: >) where number > known || (number == known && mustReadAgain) {
            do {
                let (index, signer) = try await open(PackIndex.self, name: "index/\(number)")
                try db.transaction {
                    let current = Set(index.packs.map(\.name))
                    for pack in try state.packs() where !current.contains(pack.info.name) { try state.forgetPack(pack.info.name) }
                    for pack in index.packs { try state.setPack(pack, loaded: false) }
                    // What this Mac packed and that index doesn't list goes into
                    // new packs.
                    if importsHistory { try db.execute("UPDATE items SET pack = NULL WHERE pack IS NOT NULL AND pack NOT IN (SELECT name FROM packs)") }
                    try store.history.saveNames(Dictionary(uniqueKeysWithValues: index.names.map { (Identity(key: $0.key), $0.value) }))
                    try store.setSetting("sync.index", to: number)
                    try store.setSetting("sync.indexSigner", to: signer)
                }
                return
            } catch ObjectStoreError.notFound {
                // A newer one just replaced it. The next sync picks that up.
                return
            } catch is SyncError { report.rejected.append("index/\(number)") }
        }
    }

    /// The device that wrote the index was removed, so nobody new accepts it.
    /// Writes the same one as this device's own.
    private func signIndexAgain() async throws {
        guard let keyring, let signer: String = try store.setting("sync.indexSigner"), !keyring.isCurrent(signer),
              let known: Int = try store.setting("sync.index") else { return }
        let packs = try state.packs().map(\.info).sorted { ($0.month, $0.name) > ($1.month, $1.name) }
        let names = Dictionary(uniqueKeysWithValues: try store.history.names().map { ($0.key.key, $0.value) })
        let name = "index/\(known + 1)", object = try seal(Wire.compress(Wire.encode(PackIndex(packs: packs, names: names))), name: name)
        do { try await objects.create(name, object) } catch ObjectStoreError.alreadyExists {
            // Another device did the same, unless a removed one was here.
            do { _ = try await openSigned(name) } catch is SyncError { try await objects.delete(name) } catch ObjectStoreError.notFound {}
            return
        }
        try db.transaction {
            try store.setSetting("sync.index", to: known + 1)
            try store.setSetting("sync.indexSigner", to: device)
        }
        try await objects.delete("index/\(known)")
    }

    /// Loads missing packs, newest month first. Returns whether all are here.
    private func readPacks(_ report: inout SyncReport, _ progress: (@Sendable (HistoryProgress) -> Void)?) async throws -> Bool {
        let missing = try state.packs().filter { !$0.loaded }.map(\.info).sorted { ($0.month, $0.name) > ($1.month, $1.name) }
        var complete = true
        if !missing.isEmpty { progress?(try historyProgress()) }
        for pack in missing {
            do {
                let items = try await openPack(pack)
                try db.transaction {
                    let exclusions = try store.graph().exclusions
                    try store.history.save(items.filter { !store.isExcluded($0, by: exclusions) }, pack: pack.name)
                    try state.setPack(pack, loaded: true)
                }
                report.loadedPacks += 1
                store.didChange()
                progress?(try historyProgress())
            } catch ObjectStoreError.notFound { complete = false } catch is SyncError {
                report.rejected.append(pack.name)
                complete = false
            }
        }
        if complete, !importsHistory {
            // Whatever is in no listed pack was deleted by the Mac.
            try db.execute("DELETE FROM items WHERE pack IS NOT NULL AND pack NOT IN (SELECT name FROM packs)")
            if db.changedRows > 0 { store.didChange() }
        }
        return complete
    }

    private func openPack(_ pack: PackInfo) async throws -> [HistoryItem] {
        let (body, _) = try await openSigned(pack.name, removed: pack.hash != nil)
        if let hash = pack.hash, Data(SHA256.hash(data: body)) != hash { throw SyncError.untrusted(pack.name) }
        return try Self.decode([HistoryItem].self, body, pack.name)
    }

    public func historyProgress() throws -> HistoryProgress {
        var progress = HistoryProgress()
        progress.months = Dictionary(grouping: try state.packs(), by: \.info.month).map { month, packs in
            .init(id: month, loaded: packs.filter(\.loaded).count, total: packs.count)
        }.sorted { $0.id > $1.id }
        return progress
    }

    private func writePacks(_ report: inout SyncReport) async throws {
        try applyExclusions()
        try foldSmallPacks()
        let month = "strftime('%Y-%m', at, 'unixepoch')"
        let months = try db.query("SELECT DISTINCT \(month) FROM items WHERE pack IS NULL ORDER BY 1 DESC") { $0.string(0) }
        for (position, name) in months.enumerated() {
            while try writePack(month: name, expression: month) { try await upload(&report) }
            // The index goes out early and often, so another device can show the
            // newest months while the rest is still on its way.
            if position % 12 == 0 { try await writeIndex(&report) }
        }
        // A pack whose last message was deleted has to leave the index too.
        let used = Set(try db.query("SELECT DISTINCT pack FROM items WHERE pack IS NOT NULL") { $0.string(0) })
        let isStale = try store.setting("sync.indexStale") ?? false
        if try isStale || state.packs().contains(where: { !used.contains($0.info.name) }) { try await writeIndex(&report) }
    }

    private func writePack(month: String, expression: String) throws -> Bool {
        try db.transaction {
            var size = 0
            var items: [HistoryItem] = []
            var rows: [Int] = []
            for (row, item) in try db.query("SELECT row, \(HistoryStore.columns) FROM items WHERE pack IS NULL AND \(expression) = ? ORDER BY at DESC LIMIT 20000", [.text(month)], { ($0.int(0), HistoryStore.item($0, from: 1)) }) {
                let bytes = 120 + (item.text?.utf8.count ?? 0) + (item.title?.utf8.count ?? 0) + item.participants.count * 24
                if size > 0, size + bytes > Self.packBytes { break }
                size += bytes
                items.append(item)
                rows.append(row)
            }
            guard !items.isEmpty else { return false }
            let body = try Wire.compress(Wire.encode(items))
            let info = PackInfo(name: "hist/\(UUID().uuidString.lowercased())", month: month, count: items.count, bytes: size, hash: Data(SHA256.hash(data: body)))
            try state.enqueue(info.name, body)
            try store.setSetting("sync.indexStale", to: true)
            try state.setPack(info, loaded: true)
            for row in rows { try db.execute("UPDATE items SET pack = ? WHERE row = ?", [.text(info.name), SQLValue(row)]) }
            return true
        }
    }

    private func writeIndex(_ report: inout SyncReport) async throws {
        let used = Set(try db.query("SELECT DISTINCT pack FROM items WHERE pack IS NOT NULL") { $0.string(0) })
        let packs = try state.packs().map(\.info)
        let superseded = packs.filter { !used.contains($0.name) }
        let number = (try store.setting("sync.index", as: Int.self) ?? 0) + 1
        try db.transaction {
            let names = Dictionary(uniqueKeysWithValues: try store.history.names().map { ($0.key.key, $0.value) })
            try enqueue("index/\(number)", PackIndex(packs: packs.filter { used.contains($0.name) }.sorted { ($0.month, $0.name) > ($1.month, $1.name) }, names: names))
            try store.setSetting("sync.index", to: number)
            try store.setSetting("sync.indexSigner", to: device)
            for pack in superseded { try state.forgetPack(pack.name) }
            try store.setSetting("sync.indexStale", to: false)
        }
        try await upload(&report)
        for name in try await objects.list("index/") where Self.parseIndex(name).map({ $0 < number }) ?? false { try await objects.delete(name) }
        // Listing what is there also catches packs left over from an earlier stop.
        for name in try await objects.list("hist/") where !used.contains(name) { try await objects.delete(name) }
    }

    /// New messages travel in small packs. Once a month is over, or has many of
    /// them, they are written again as large ones.
    private func foldSmallPacks() throws {
        let formatter = Date.ISO8601FormatStyle(timeZone: .gmt).year().month()
        let current = now.formatted(formatter)
        for (month, packs) in Dictionary(grouping: try state.packs().map(\.info), by: \.month) {
            // Packs from before the index had hashes, which others accept only
            // while the device that wrote them is in the vault.
            if keyring?.removed.isEmpty == false {
                for pack in packs where pack.hash == nil { try db.execute("UPDATE items SET pack = NULL WHERE pack = ?", [.text(pack.name)]) }
            }
            let small = packs.filter { $0.bytes < Self.packBytes / 2 }
            guard small.count > 1, month < current || small.count >= Self.smallPacksPerMonth else { continue }
            for pack in small { try db.execute("UPDATE items SET pack = NULL WHERE pack = ?", [.text(pack.name)]) }
        }
    }

    private func applyExclusions() throws {
        for exclusion in try store.graph().exclusions {
            if exclusion.hasPrefix("group:") {
                try store.history.deleteAll(inGroup: String(exclusion.dropFirst(6)))
            } else {
                try store.history.deleteAll(with: Identity(key: exclusion))
            }
        }
    }
}
