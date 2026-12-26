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
    var places: SyncPlaceStore? { sync.place.places }

    // MARK: The library

    func contents() async -> SyncContents? {
        guard let graph = try? sync.store.graph() else { return nil }
        let people = graph.people.count, notes = graph.notes.values.reduce(0) { $0 + $1.count }
        let parts = [people > 0 ? "\(people.formatted()) \(people == 1 ? "person" : "people")" : nil, notes > 0 ? "\(notes.formatted()) note\(notes == 1 ? "" : "s")" : nil]
        guard people + notes > 0 else { return nil }
        return SyncContents(parts.compactMap { $0 }.joined(separator: " and "), bytes: await bytesToSync())
    }

    /// About how much room the library needs where it syncs: SyncKit's database
    /// has the people and notes, and the app's own has the history and the
    /// photos. SyncKit's files are those two again, and the older copies never
    /// leave the device.
    private func bytesToSync() async -> Int64 {
        await SyncStoragePart("", files: sync.store.files).bytes + engine.localSize().database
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
        /// iCloud, a folder or an account, as the person chose. `cloud` is nil
        /// in a build that may not use iCloud.
        case chosen(SyncPlaceStore, cloud: CloudKitObjectStore?)
        /// Another store, for tests and for trying sync on one Mac.
        case other(any ObjectStore)

        var objects: any ObjectStore {
            switch self {
            case let .chosen(places, _): places
            case let .other(objects): objects
            }
        }

        public var cloud: CloudKitObjectStore? { if case let .chosen(_, cloud) = self { cloud } else { nil } }
        var places: SyncPlaceStore? { if case let .chosen(places, _) = self { places } else { nil } }

        /// The app's own folder in the one that the person picks, and in their
        /// account. Every device looks for this name, so it never changes.
        static let folderName = "People Sync"

        /// - Parameters:
        ///   - folder: keeps the list of an account's files, apart from
        ///     SyncKit's folder.
        ///   - defaults: keeps which place it is.
        static func make(cloud: CloudKitObjectStore?, reach: any FolderReach, folder: URL, secrets: any SecretStore, deviceName: String, defaults: UserDefaults) -> Place {
            // Google and Microsoft give each app an ID. Without it, a service
            // isn't offered.
            let services = SyncServices(googleClientID: nil, microsoftClientID: nil, microsoftRedirect: nil, folder: folder, secrets: secrets, deviceName: "People (\(deviceName))")
            return .chosen(SyncPlaceStore(cloud: cloud, folderName: folderName, reach: reach, services: services, defaults: defaults), cloud: cloud)
        }

        #if canImport(Darwin)
        /// The same, with folders from the system's picker.
        public static func make(cloud: CloudKitObjectStore?, folder: URL, secrets: any SecretStore, deviceName: String, defaults: UserDefaults) -> Place {
            make(cloud: cloud, reach: PickedFolderReach(), folder: folder, secrets: secrets, deviceName: deviceName, defaults: defaults)
        }
        #endif
    }
}
