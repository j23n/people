import Foundation
import SyncKit
import SyncKitUI

/// Connects SyncKit's shared screens to ``PeopleSync``.
///
/// It replaces the defaults where the app's own database, the imported history
/// or the photos have a part in it.
struct PeopleService: SyncService {
    let sync: PeopleSync

    var engine: SyncEngine { sync.engine }
    var cloud: CloudKitObjectStore? { sync.place.cloud }
    var hasStore: Bool { sync.place.isSomewhere }

    // MARK: The library

    func contents() async -> SyncContents? {
        guard let graph = try? sync.store.graph() else { return nil }
        let people = graph.people.count, notes = graph.notes.values.reduce(0) { $0 + $1.count }
        let parts = [people > 0 ? "\(people.formatted()) \(people == 1 ? "person" : "people")" : nil, notes > 0 ? "\(notes.formatted()) note\(notes == 1 ? "" : "s")" : nil]
        guard people + notes > 0 else { return nil }
        return SyncContents(parts.compactMap { $0 }.joined(separator: " and "))
    }

    /// The app's own database has everything that the screens show, so most of
    /// what the app takes isn't in SyncKit's folder.
    func ownStorage() async -> [SyncStoragePart] {
        [SyncStoragePart("People, messages and photos", files: sync.store.files), SyncStoragePart("Older copies", files: sync.store.olderCopies)]
    }

    func title(of id: SyncKit.EntityID) async -> String? {
        guard let record = (try? await sync.record(of: id)) ?? nil, let graph = try? sync.store.graph() else { return nil }
        if let person = graph.person(record.id) { return person.name }
        guard let text = record[string: Field.text] ?? record[string: Field.title], !text.isEmpty else { return nil }
        return text.count > 40 ? text.prefix(40).trimmingCharacters(in: .whitespacesAndNewlines) + "…" : text
    }

    func apply(_ report: SyncReport) async throws { try await sync.show(report) }

    // MARK: Files

    func transfer() async throws { try await sync.transfer() }

    func transfers() async -> SyncTransfers {
        let history = (try? await sync.firstHistory) ?? nil
        return SyncTransfers(
            uploadsLeft: (try? await engine.blobsToUpload().count) ?? 0,
            download: history.map { SyncProgress(done: $0.months.count(where: \.isReady), total: $0.months.count, unit: "months of history") })
    }

    // MARK: SyncKit

    func sync() async throws -> SyncReport {
        var report = try await sync.sync()
        if try await sync.hasOlderCodeChange { report.recoveryCodeChanged = true }
        return report
    }

    func start(savedCode code: RecoveryCode, besidesOthers: Bool) async throws { try await sync.start(savedCode: code, besidesOthers: besidesOthers) }
    func startOver(savedCode code: RecoveryCode) async throws { try await sync.startOver(savedCode: code) }

    func turnOff() async throws { try await sync.turnOff() }

    func requestToJoin(with code: PairingCode, keepingEdits: Bool) async throws { try await sync.requestToJoin(with: code, keepingWhatIsHere: keepingEdits) }
    func continueJoining(with code: PairingCode) async throws -> JoinProgress { try await sync.continueJoining(with: code) }

    func remove(_ device: String) async throws -> SyncReport { try await sync.remove(device) }
    func giveUpOtherSides() async throws { try await sync.keepThisCode() }

    func recover(with code: RecoveryCode, keeping: Set<String>, keepingEdits: Bool, side: String?, acceptingLosses: Bool) async throws -> SyncReport {
        try await sync.recover(with: code, keeping: keeping, keepingWhatIsHere: keepingEdits, side: side, acceptingLosses: acceptingLosses)
    }

    func acknowledgeCodeChange() async throws { try await sync.acknowledgeCodeChange() }

    /// None: what was deleted on one device and edited on another is one of the
    /// app's own questions, and the answer counts on every device.
    func returned() async throws -> Set<SyncKit.EntityID> { [] }
}

/// The store of a build that may not use iCloud.
struct NoObjectStore: ObjectStore {
    private var missing: ObjectStoreError { .unavailable("This copy of People can’t use iCloud") }

    func list(_ prefix: String) async throws -> [String] { throw missing }
    func get(_ name: String) async throws -> Data { throw missing }
    func create(_ name: String, _ data: Data) async throws { throw missing }
    func delete(_ name: String) async throws { throw missing }
}

extension SyncAppInfo {
    /// What the shared screens say about People.
    public static let people = SyncAppInfo(
        name: "People", tagline: "The people in your life, on your own devices", content: "people and notes", isPlural: true,
        wayToSync: "open Sync, which is in the sidebar on a Mac and under Settings on an iPhone or iPad",
        keepsOwnLibrary: true, takesEditsEarly: true)
}

extension SyncModel {
    /// Runs sync, and has what the shared screens show.
    ///
    /// - Parameters:
    ///   - defaults: keeps what the person answered there.
    ///   - clock: another time than now is for the demo.
    public convenience init(_ sync: PeopleSync, defaults: UserDefaults, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.init(app: .people, service: PeopleService(sync: sync), defaults: defaults, clock: clock)
    }
}

extension PeopleSync {
    /// Where a device's encrypted data goes.
    public enum Place: Sendable {
        case iCloud(CloudKitObjectStore)
        /// Another store, for tests and for trying sync on one Mac.
        case other(any ObjectStore)
        /// This build may not use iCloud.
        case nowhere

        var objects: any ObjectStore {
            switch self {
            case let .iCloud(cloud): cloud
            case let .other(objects): objects
            case .nowhere: NoObjectStore()
            }
        }

        public var cloud: CloudKitObjectStore? { if case let .iCloud(cloud) = self { cloud } else { nil } }
        var isSomewhere: Bool { if case .nowhere = self { false } else { true } }
    }
}
