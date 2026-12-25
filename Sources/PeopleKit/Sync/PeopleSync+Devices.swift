import Foundation
import SyncKit

extension SyncDevice {
    public var isMac: Bool { kind == "mac" }
}

/// What the app shows about the devices beside the shared screens.
public struct SyncOverview: Sendable, Equatable {
    public struct Name: Sendable, Equatable {
        public let name: String
        public let isThisDevice: Bool

        public init(name: String, isThisDevice: Bool) { (self.name, self.isThisDevice) = (name, isThisDevice) }
    }

    /// This device first.
    public var devices: [SyncDevice] = []
    /// The device whose imports the others get.
    public var importer: String?
    /// What to call the devices that something shown here came from, removed
    /// ones too.
    public var names: [String: Name] = [:]

    public init() {}
}

/// Setting up sync, and the devices that have it.
extension PeopleSync {
    /// - Parameters:
    ///   - folder: where SyncKit keeps its files.
    ///   - deviceKind: `mac`, `iphone` or `ipad`.
    public init(store: PeopleStore, folder: URL, place: Place, secrets: any SecretStore, deviceName: String, deviceKind: String) throws {
        try self.init(store: store, folder: folder, place: place, secrets: secrets, deviceName: deviceName, deviceKind: deviceKind, usesEnclave: true) { Date() }
    }

    init(store: PeopleStore, folder: URL, place: Place, secrets: any SecretStore, deviceName: String, deviceKind: String, usesEnclave: Bool,
         clock: @escaping @Sendable () -> Date) throws {
        self.init(store: store, engine: try SyncKit.SyncEngine(app: Self.app, folder: folder, store: place.objects, secrets: secrets, deviceName: deviceName, deviceKind: deviceKind,
                                                               usesEnclave: usesEnclave, clock: clock), place: place, clock: clock)
    }

    public var phase: SyncPhase { get async { await engine.phase } }

    private var isInLibrary: Bool { get async { [.on, .catchingUp].contains(await phase) } }

    /// Whether the app's own sync was on here, before SyncKit.
    public var hadOlderSync: Bool { get throws { try store.setting("sync.keyring", as: Data.self) != nil } }

    public func overview() async throws -> SyncOverview {
        var overview = SyncOverview()
        overview.devices = await engine.devices()
        overview.importer = try importer
        for id in try store.devicesToName() {
            if let writer = await engine.writer(id) { overview.names[id] = .init(name: writer.name, isThisDevice: writer.isThisDevice) }
        }
        return overview
    }

    // MARK: A copy that can't be read

    /// Lets the app open again after SyncKit threw `unreadableCopy`: its copy
    /// on this device is damaged, lacks its key, or is from a format that it no
    /// longer reads. What the person sees is in the store and becomes new edits
    /// for a new copy. The old one is kept beside it. This device is then
    /// outside of sync, and can be added again.
    ///
    /// It can stop anywhere and run again.
    public static func setCopyAside(_ store: PeopleStore, folder: URL, now: Date = Date()) throws {
        try store.prepareNewCopy()
        let files = FileManager.default, stamp = now.formatted(Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted, timeZone: .gmt))
        try files.moveItem(at: folder, to: folder.deletingLastPathComponent().appending(path: "\(folder.lastPathComponent)-unreadable-\(stamp)"))
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Setting up

    /// Turns sync on, as the first device. Call it only once the person saved
    /// the code.
    public func start(savedCode code: RecoveryCode, besidesOthers: Bool = false) async throws {
        try await handOver()
        try await engine.start(savedCode: code, besidesOthers: besidesOthers)
    }

    /// Sets sync up again with a new code, for when the old one is lost. The
    /// other devices stop syncing until they're added again, and everything
    /// goes up once more. Call it only once the person saved the code.
    ///
    /// When it throws, sync goes on as before, but some of the other devices
    /// may have been removed. It can be called again.
    func startOver(savedCode code: RecoveryCode) async throws {
        var isStuck = false
        do { try await sync() } catch SyncError.keyringStalemate { isStuck = true }
        // They show then that they were removed, and ask to be added again.
        // Where devices removed each other, only the code could do that.
        if !isStuck { for device in await engine.devices() where !device.isThisDevice { try await remove(device.id) } }
        for blob in try await engine.blobsElsewhere() {
            // What can't be read here isn't lost: another device may bring it.
            do { try await engine.download(blob) } catch is SyncError {}
        }
        try await handOver()
        let old = await thisDevice
        do { try await engine.start(savedCode: code, besidesOthers: true) } catch {
            // It's set up all the same when only its first sync failed.
            guard await thisDevice != old else { throw error }
        }
        try await acknowledgeCodeChange()
    }

    /// Takes this device out of sync. It keeps everything, and what is edited
    /// from now on goes along when it joins again.
    func turnOff() async throws {
        try await handOver()
        let last = try store.entities.lastHandedOver
        try await engine.turnOff()
        // Nobody waits for them now.
        try store.entities.sent(through: last)
    }

    // MARK: Adding this device

    /// Asks to be added, with the code that another device shows. Unless
    /// `keepingWhatIsHere`, everything on this device is deleted once it's in.
    public func requestToJoin(with code: PairingCode, keepingWhatIsHere: Bool) async throws {
        try await handOver()
        self.keepingWhatIsHere = keepingWhatIsHere
        try await engine.requestToJoin(with: code, keepingEdits: keepingWhatIsHere)
    }

    /// How far it is. Call it every few seconds, until it's `joined`.
    public func continueJoining(with code: PairingCode) async throws -> JoinProgress {
        let progress = try await engine.continueJoining(with: code)
        if progress == .joined {
            try cameIn(keepingWhatIsHere: keepingWhatIsHere)
            keepingWhatIsHere = true
        }
        return progress
    }

    /// This device is in a library now.
    ///
    /// SyncKit deletes what it has when the person starts with only what the
    /// library has. The history and the photos that were only here aren't in
    /// there.
    private func cameIn(keepingWhatIsHere: Bool) throws {
        try expectHistory()
        guard !keepingWhatIsHere else { return }
        try store.history.deleteAll()
        try store.photos.deleteAll()
        store.didChange()
    }

    /// Removes a device. It keeps what it has.
    @discardableResult
    func remove(_ device: String) async throws -> SyncReport {
        try await handOver()
        let report = try await engine.remove(device)
        try await show(report)
        return report
    }

    // MARK: The recovery code

    /// An earlier version noted here that another device changed the code.
    private static let codeChanged = "sync.codeChanged"

    /// Whether the person still has to read that another device changed the
    /// recovery code, which an earlier version noted in the store.
    var hasOlderCodeChange: Bool { get throws { try store.setting(Self.codeChanged, as: Date.self) != nil } }

    /// The person knows that the recovery code they had is void.
    func acknowledgeCodeChange() async throws {
        var read = SyncReport()
        read.recoveryCodeChanged = true
        try await engine.handled(read)
        try store.setSetting(Self.codeChanged, to: nil as Date?)
    }

    /// Settles it when the recovery code was changed on two devices at once: the
    /// one that this device has counts. Devices with the other one have to be
    /// added again, and what only they have is lost otherwise. Throws
    /// `SyncError.notReady` while a device is listed that has the other code,
    /// or when that isn't what the devices disagree about.
    func keepThisCode() async throws {
        try await handOver()
        try await engine.giveUpOtherSides()
        try await show(engine.unhandledChanges())
    }

    /// Gets everything back with the recovery code. The devices that aren't in
    /// `keeping` are removed, and can be added again. Unless
    /// `keepingWhatIsHere`, everything on this device is deleted.
    @discardableResult
    func recover(with code: RecoveryCode, keeping: Set<String>, keepingWhatIsHere: Bool = true, side: String? = nil, acceptingLosses: Bool = false) async throws -> SyncReport {
        try await handOver()
        let wasIn = await isInLibrary
        let report: SyncReport
        do {
            report = try await engine.recover(with: code, keeping: keeping, keepingEdits: keepingWhatIsHere, side: side, acceptingLosses: acceptingLosses)
        } catch {
            // It may have stopped once this device was in. The next sync does
            // the rest then.
            if !wasIn, await isInLibrary { try cameIn(keepingWhatIsHere: keepingWhatIsHere) }
            throw error
        }
        try cameIn(keepingWhatIsHere: keepingWhatIsHere)
        try await show(report)
        return report
    }
}

extension PeopleStore {
    /// The devices that conflicts and deletions shown here came from.
    func devicesToName() throws -> Set<String> {
        var devices: Set<String> = []
        for record in try entities.records(.person, .link, .note, .reminder, .relationship) {
            for versions in record.conflicts.values { devices.formUnion(versions.map(\.device)) }
            if let dispute = record.dispute { devices.formUnion([dispute.deletedOn, dispute.editedOn]) }
        }
        return devices
    }
}
