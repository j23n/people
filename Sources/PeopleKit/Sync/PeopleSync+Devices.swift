import Foundation
import SyncKit

extension PairingCode {
    public init() { self.init(app: PeopleSync.app.id) }
    /// Reads what the person typed, or a scanned code. Nil when it can't be one.
    public init?(_ text: String) { self.init(text, app: PeopleSync.app.id) }
}

extension SyncDevice {
    public var isMac: Bool { kind == "mac" }
    /// "Mac", "iPhone" or "iPad"
    public var noun: String { DeviceKind.noun(kind) }
}

extension JoinRequest {
    public var isMac: Bool { kind == "mac" }
    /// "Mac", "iPhone" or "iPad"
    public var noun: String { DeviceKind.noun(kind) }
}

private enum DeviceKind {
    static func noun(_ kind: String) -> String {
        switch kind { case "mac": "Mac"; case "ipad": "iPad"; default: "iPhone" }
    }
}

/// What the sync page shows about the devices.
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
    public var questions: [SyncQuestion] = []
    public var history = HistoryProgress()
    public var lastSynced: Date?
    public var recoveryCodeSavedAt: Date?

    public init() {}
}

/// Something about the devices that only the person can answer.
public enum SyncQuestion: Sendable, Equatable, Identifiable {
    /// Someone removed this device, but it still gets the data. Nothing is sent
    /// until the person removes it or lets it stay.
    case removedButThere(id: String, name: String)
    /// Two devices removed each other, and no third one can settle which stays:
    /// only the recovery code does. Or both changed the recovery code, and the
    /// person has to choose one (``PeopleSync/keepThisCode()``). SyncKit doesn't
    /// tell which it is. This device may go on until then.
    case disagreement(stopsSync: Bool)
    /// Another device changed the recovery code, so the saved one is void.
    case codeChanged(Date)
    /// Another device set up sync at the same moment, and this one should join it.
    case setUpTwice
    /// It hasn't synced for a long time, and holds up erasing what was deleted.
    case quiet(id: String, name: String, since: Date)

    public var id: String {
        switch self {
        case let .removedButThere(id, _): "there \(id)"
        case let .disagreement(stopsSync): "disagreement \(stopsSync)"
        case .codeChanged: "code"
        case .setUpTwice: "twice"
        case let .quiet(id, _, _): "quiet \(id)"
        }
    }

    public var isDisagreement: Bool { if case .disagreement = self { true } else { false } }

    /// Whether edits wait for the answer.
    public var stopsSync: Bool {
        switch self {
        case .removedButThere: true
        case let .disagreement(stopsSync): stopsSync
        case .codeChanged, .setUpTwice, .quiet: false
        }
    }
}

/// Setting up sync, and the devices that have it.
extension PeopleSync {
    /// After so long, the person is asked whether they still use a device.
    static let quietTime: TimeInterval = 90 * 86400

    /// - Parameters:
    ///   - folder: where SyncKit keeps its files.
    ///   - deviceKind: `mac`, `iphone` or `ipad`.
    public init(store: PeopleStore, folder: URL, objects: any ObjectStore, secrets: any SecretStore, deviceName: String, deviceKind: String) throws {
        try self.init(store: store, folder: folder, objects: objects, secrets: secrets, deviceName: deviceName, deviceKind: deviceKind, usesEnclave: true) { Date() }
    }

    init(store: PeopleStore, folder: URL, objects: any ObjectStore, secrets: any SecretStore, deviceName: String, deviceKind: String, usesEnclave: Bool,
         clock: @escaping @Sendable () -> Date) throws {
        self.init(store: store, engine: try SyncKit.SyncEngine(app: Self.app, folder: folder, store: objects, secrets: secrets, deviceName: deviceName, deviceKind: deviceKind,
                                                               usesEnclave: usesEnclave, clock: clock), clock: clock)
    }

    public var phase: SyncPhase { get async { await engine.phase } }

    /// Whether the app's own sync was on here, before SyncKit.
    public var hadOlderSync: Bool { get throws { try store.setting("sync.keyring", as: Data.self) != nil } }

    public func overview() async throws -> SyncOverview {
        var overview = SyncOverview()
        overview.devices = await engine.devices()
        overview.importer = try importer
        for id in try store.devicesToName() {
            if let writer = await engine.writer(id) { overview.names[id] = .init(name: writer.name, isThisDevice: writer.isThisDevice) }
        }
        overview.questions = try await questions(overview.devices)
        overview.history = try historyProgress()
        overview.lastSynced = await engine.lastSynced
        overview.recoveryCodeSavedAt = await engine.recoveryCodeSavedAt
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

    // MARK: Questions

    private func questions(_ devices: [SyncDevice]) async throws -> [SyncQuestion] {
        guard await engine.phase == .on else { return [] }
        var questions: [SyncQuestion] = []
        for id in lastReport.heldFor.sorted() { questions.append(.removedButThere(id: id, name: await engine.writer(id)?.name ?? "")) }
        // Removing one of those settles it.
        if isStuck || lastReport.isKeyringDisputed, lastReport.heldFor.isEmpty { questions.append(.disagreement(stopsSync: isStuck)) }
        if lastReport.otherVault?.wins == true { questions.append(.setUpTwice) }
        if let date = try store.setting("sync.codeChanged", as: Date.self) { questions.append(.codeChanged(date)) }
        for device in devices where lastReport.quietDevices.contains(device.id) {
            let since = device.lastSynced ?? device.addedAt
            guard now.timeIntervalSince(since) > Self.quietTime else { continue }
            if let kept: Date = try store.setting(Self.keptKey(device.id)), now.timeIntervalSince(kept) < Self.quietTime { continue }
            questions.append(.quiet(id: device.id, name: device.name, since: since))
        }
        return questions
    }

    /// Notes what a sync reported that has to stay until the person saw it.
    func remember(_ report: SyncReport) throws {
        lastReport = report
        isStuck = false
        if report.recoveryCodeChanged { try store.setSetting("sync.codeChanged", to: now) }
    }

    /// The person knows that the recovery code they had is void.
    public func confirmCodeChange() throws { try store.setSetting("sync.codeChanged", to: nil as Date?) }

    /// The person wants to keep a device: one that was removed and is there all
    /// the same, or one that hasn't synced for long.
    public func keep(_ device: String) async throws {
        if lastReport.heldFor.contains(device) {
            try await engine.trust(device)
            lastReport.heldFor.remove(device)
        } else { try store.setSetting(Self.keptKey(device), to: now) }
    }

    private static func keptKey(_ device: String) -> String { "sync.kept.\(device)" }

    // MARK: Setting up

    /// Whether another device has sync.
    public func vaultExists() async throws -> Bool { try await engine.vaultExists() }

    /// Turns sync on, as the first device. Call it only once the person saved
    /// the code.
    public func start(savedCode code: RecoveryCode) async throws {
        try await handOver()
        try await engine.start(savedCode: code)
    }

    /// Sets sync up again with a new code, for when the old one is lost. The
    /// other devices stop syncing until they're added again, and everything
    /// goes up once more. Call it only once the person saved the code.
    ///
    /// When it throws, sync goes on as before, but some of the other devices
    /// may have been removed. It can be called again.
    public func startOver(savedCode code: RecoveryCode) async throws {
        do { try await sync() } catch SyncError.keyringStalemate {}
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
        (lastReport, isStuck) = (SyncReport(), false)
        try confirmCodeChange()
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
        if progress == .joined, !keepingWhatIsHere {
            // SyncKit deletes what it has. The history and the photos that were only here aren't in there.
            try store.history.deleteAll()
            try store.photos.deleteAll()
            keepingWhatIsHere = true
            store.didChange()
        }
        return progress
    }

    /// The person says that both devices show the same number.
    public func confirmJoining(with code: PairingCode) async throws { try await engine.confirmJoining(with: code) }
    public func cancelJoining() async { await engine.cancelJoining() }

    // MARK: Adding another device

    /// The request of a new device that has the code, once it's there.
    public func joinRequest(for code: PairingCode, offeredAt: Date) async throws -> JoinRequest? { try await engine.joinRequest(for: code, offeredAt: offeredAt) }
    public func approve(_ request: JoinRequest, for code: PairingCode, offeredAt: Date) async throws { try await engine.approve(request, for: code, offeredAt: offeredAt) }
    public func cancelOffer(_ code: PairingCode) async throws { try await engine.cancelOffer(code) }

    /// Removes a device. It keeps what it has.
    public func remove(_ device: String) async throws {
        try await handOver()
        let report = try await engine.remove(device)
        try remember(report)
        try await show(report)
    }

    // MARK: The recovery code

    /// When it throws, either code may count until it's called again.
    public func changeRecoveryCode(from current: RecoveryCode, to new: RecoveryCode) async throws {
        try await engine.changeRecoveryCode(from: current, to: new)
        try confirmCodeChange()
    }

    /// Settles it when the recovery code was changed on two devices at once: the
    /// one that this device has counts. Devices with the other one have to be
    /// added again, and what only they have is lost otherwise. Throws
    /// `SyncError.notReady` while a device is listed that has the other code,
    /// or when that isn't what the devices disagree about.
    public func keepThisCode() async throws {
        try await handOver()
        try await engine.giveUpOtherSides()
        try await show(engine.unhandledChanges())
        lastReport.isKeyringDisputed = false
    }

    /// The groups of devices to pick from, where devices removed each other.
    /// Otherwise there's one.
    public func sides(with code: RecoveryCode) async throws -> [KeyringSide] { try await engine.keyringSides(with: code) }

    /// Gets everything back with the recovery code. The devices that aren't on
    /// every side are removed, and can be added again. What's on this device
    /// stays.
    public func recover(with code: RecoveryCode, side: KeyringSide, acceptingLosses: Bool = false) async throws {
        try await handOver()
        let me = await engine.devices().first(where: \.isThisDevice)?.id
        let keeping = Set(side.devices.map(\.id)).intersection(side.onEverySide).filter { $0 != me }
        let report = try await engine.recover(with: code, keeping: keeping, keepingEdits: true, side: side.id, acceptingLosses: acceptingLosses)
        try remember(report)
        try await show(report)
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
