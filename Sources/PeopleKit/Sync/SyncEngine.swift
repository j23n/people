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
        if let object: Data = try store.setting("sync.keyring"), let stored = try secrets.read("device-keys") {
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
        guard phase != .on else { return }
        guard try await !vaultExists() else { throw SyncError.alreadySetUp }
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
            try remember(keyring)
        }
        self.keys = keys
        phase = .on
    }

    private func remember(_ keyring: Keyring) throws {
        // Another call may have moved further on while this one was waiting.
        if let current = self.keyring, current.vault == keyring.vault, current.version >= keyring.version { return }
        try store.setSetting("sync.keyring", to: keyring.object)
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
            for key in ["sync.keyring", "sync.index", "sync.seen", "sync.lastSynced"] { try store.setSetting(key, to: nil as Data?) }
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
        guard var current = keyring, let keys else { throw SyncError.notSetUp }
        let versions = try await Set(objects.list("keys/").compactMap { Int($0.dropFirst(5)) })
        guard (versions.max() ?? 0) >= current.version else { throw SyncError.wentBackwards("keys") }
        while versions.contains(current.version + 1) {
            let object = try await objects.get(Keyring.name(current.version + 1))
            do { current = try current.advanced(with: object, device: device, keys: keys) } catch SyncError.removed {
                phase = .removed
                try store.setSetting("sync.removed", to: true)
                throw SyncError.removed
            }
            try remember(current)
        }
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
        guard phase != .removed else { throw SyncError.removed }
        var report = SyncReport()
        try await readKeyring()
        try await upload(&report)
        try await readSnapshotsIfNew(&report)
        try await readLogs(&report)
        try dropSurplusFromRemovedDevices()
        try await writeLogs(&report)
        try await syncHistory(&report, progress)
        try await writeSeen(&report)
        try await cleanUp(&report)
        try store.setSetting("sync.lastSynced", to: now)
        if report.appliedLogs > 0 || report.loadedPacks > 0 { store.didChange() }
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

    /// Opens an object and checks who wrote it. `writer` is who must have.
    private func open<T: Decodable>(_ type: T.Type, name: String, writer: String? = nil) async throws -> (T, signer: String) {
        guard let keyring else { throw SyncError.notSetUp }
        let object = try await objects.get(name)
        do {
            let signed = try Wire.decode(Signed.self, from: keyring.sealer.open(object, name: name))
            guard writer == nil || writer == signed.signer, let signer = keyring.keys(of: signed.signer),
                  signer.verify(signed.signatures, over: Self.message(name, signed.body)) else { throw SyncError.untrusted(name) }
            return (try Wire.decode(type, from: Wire.decompress(signed.body)), signed.signer)
        } catch let error as SyncError { throw error } catch { throw SyncError.damaged(name) }
    }

    private func enqueue(_ name: String, _ value: some Encodable) throws {
        try state.enqueue(name, Wire.compress(Wire.encode(value)))
    }

    private func upload(_ report: inout SyncReport) async throws {
        while let next = try state.nextUpload() {
            if !importsHistory, next.name.hasPrefix("hist/") || next.name.hasPrefix("index/") {
                // Another Mac took over importing before this went out. Read its
                // index again rather than this one's idea of it.
                try state.finishUpload(next.name)
                try store.setSetting("sync.index", to: 0)
                continue
            }
            // An object with this name can only be this one, sent just before
            // the app was stopped, because no other device uses these names.
            do { try await objects.create(next.name, seal(next.body, name: next.name)) } catch ObjectStoreError.alreadyExists {}
            try state.finishUpload(next.name)
            report.uploaded += 1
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
        // Nothing a removed device wrote after its removal counts.
        let limits = Dictionary(uniqueKeysWithValues: keyring.removed.map { ($0.id, $0.lastLog) })
        var bodies: [String: LogBody] = [:]
        var retriedSnapshots = false
        while true {
            let waiting = try await Set(objects.list("log/")).subtracting(bodies.keys)
            var progressed = false, blocked = false
            repeat {
                progressed = false
                blocked = false
                let applied = try state.applied()
                for (writer, logs) in Dictionary(grouping: (waiting.union(bodies.keys)).compactMap(Self.parseLog), by: \.device)
                where writer != device && keyring.keys(of: writer) != nil {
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
            for removed in surplus { try state.setApplied(removed.id, removed.lastLog) }
        }
    }

    // MARK: Snapshots

    /// A device that knows nothing yet starts from a snapshot.
    private func readSnapshotsIfNew(_ report: inout SyncReport) async throws {
        if try state.applied().keys.allSatisfy({ $0 == device }) { try await readSnapshots(&report) }
    }

    private func readSnapshots(_ report: inout SyncReport) async throws {
        for name in try await objects.list("snap/").sorted() {
            guard let body = try await openSnapshot(name, &report) else { continue }
            try db.transaction {
                try store.entities.apply(body.entities)
                let applied = try state.applied()
                for (writer, number) in body.covers where writer != device && number > applied[writer] ?? 0 { try state.setApplied(writer, number) }
            }
            report.appliedLogs += 1
        }
    }

    private func openSnapshot(_ name: String, _ report: inout SyncReport) async throws -> SnapshotBody? {
        do {
            let body = try await open(SnapshotBody.self, name: name).0
            try state.setSnapshot(.init(name: name, covers: body.covers, at: body.at))
            return body
        } catch ObjectStoreError.notFound { return nil } catch is SyncError {
            report.rejected.append(name)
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
        for (writer, number) in latest where writer != device && number > known[writer]?.number ?? 0 {
            let name = "seen/\(writer)/\(number)"
            do { try state.setSeen(writer, number, await open(SyncState.Seen.self, name: name, writer: writer).0) } catch ObjectStoreError.notFound {} catch is SyncError { report.rejected.append(name) }
        }
    }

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

        for name in try await objects.list("snap/") where try !state.snapshots().contains(where: { $0.name == name }) { _ = try await openSnapshot(name, &report) }
        let stored = try await Set(objects.list("snap/"))
        for info in try state.snapshots() where !stored.contains(info.name) { try state.forgetSnapshot(info.name) }

        // An edit made without knowing about a deletion would bring the entity
        // back, so only erase it once every such edit must have arrived.
        let caughtUp = others.allSatisfy { other in (applied[other] ?? 0) >= (seen[other]?.body.applied[other] ?? 0) }
        let erased = caughtUp ? try store.entities.purge(seenEverywhere: seenByAll) : 0

        let logs = try await objects.list("log/").compactMap(Self.parseLog)
        let newest = try state.snapshots().last
        let uncovered = logs.filter { $0.number > newest?.covers[$0.device] ?? 0 }.count
        let isOld = newest.map { now.timeIntervalSince($0.at) > Self.snapshotAge } ?? false
        if erased > 0 || uncovered >= Self.logsBeforeSnapshot || (isOld && uncovered > 0) { try await writeSnapshot(&report) }

        guard let covers = try state.snapshots().last?.covers else { return }
        let limits = Dictionary(uniqueKeysWithValues: keyring.removed.map { ($0.id, $0.lastLog) })
        for log in logs where (log.number <= covers[log.device] ?? 0 && seenByAll(log.device, log.number)) || log.number > limits[log.device] ?? .max {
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
        for old in try state.snapshots() where old.covers.allSatisfy({ ($0.value) <= body.covers[$0.key] ?? 0 }) {
            try await objects.delete(old.name)
            try state.forgetSnapshot(old.name)
        }
        try state.setSnapshot(.init(name: name, covers: body.covers, at: body.at))
    }

    // MARK: History

    private static func parseIndex(_ name: String) -> Int? { Int(name.dropFirst("index/".count)) }

    private func syncHistory(_ report: inout SyncReport, _ progress: (@Sendable (HistoryProgress) -> Void)?) async throws {
        try await readIndex(&report)
        let complete = try await readPacks(&report, progress)
        // A Mac that takes over importing first needs what the last one stored,
        // or it would store everything a second time.
        if importsHistory, complete { try await writePacks(&report) }
    }

    private func readIndex(_ report: inout SyncReport) async throws {
        let known: Int = try store.setting("sync.index") ?? 0
        guard let latest = try await objects.list("index/").compactMap(Self.parseIndex).max(), latest != known else { return }
        guard latest > known else { throw SyncError.wentBackwards("index") }
        do {
            let index = try await open(PackIndex.self, name: "index/\(latest)").0
            try db.transaction {
                let current = Set(index.packs.map(\.name))
                for pack in try state.packs() where !current.contains(pack.info.name) { try state.forgetPack(pack.info.name) }
                for pack in index.packs { try state.setPack(pack, loaded: false) }
                try store.history.saveNames(Dictionary(uniqueKeysWithValues: index.names.map { (Identity(key: $0.key), $0.value) }))
                try store.setSetting("sync.index", to: latest)
            }
        } catch ObjectStoreError.notFound {
            // A newer one just replaced it. The next sync picks that up.
        } catch is SyncError { report.rejected.append("index/\(latest)") }
    }

    /// Loads missing packs, newest month first. Returns whether all are here.
    private func readPacks(_ report: inout SyncReport, _ progress: (@Sendable (HistoryProgress) -> Void)?) async throws -> Bool {
        let missing = try state.packs().filter { !$0.loaded }.map(\.info).sorted { ($0.month, $0.name) > ($1.month, $1.name) }
        var complete = true
        if !missing.isEmpty { progress?(try historyProgress()) }
        for pack in missing {
            do {
                let items = try await open([HistoryItem].self, name: pack.name).0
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
            let info = PackInfo(name: "hist/\(UUID().uuidString.lowercased())", month: month, count: items.count, bytes: size)
            try enqueue(info.name, items)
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
