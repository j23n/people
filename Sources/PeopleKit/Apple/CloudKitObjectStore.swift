#if canImport(CloudKit)
import CloudKit
import Foundation

/// Keeps sealed objects in the person's private iCloud database, one record
/// each. iCloud sees names made of random identifiers, sizes and times.
///
/// This talks to CloudKit directly instead of through CKSyncEngine, which
/// downloads every record in full. Listing names first lets a new iPhone fetch
/// the newest months of history before the rest.
public actor CloudKitObjectStore: ObjectStore {
    private static let type = "SealedObject"
    /// CloudKit records hold up to 1 MB. Anything larger goes in an asset.
    private static let inlineLimit = 200_000
    private static let refreshInterval: TimeInterval = 1.5

    private let database: CKDatabase
    private let zone = CKRecordZone.ID(zoneName: "Vault")
    private let settings: PeopleStore
    private var names: Set<String>
    private var token: CKServerChangeToken?
    private var refreshedAt = Date.distantPast

    /// `settings` remembers the listing, so only changes have to be fetched.
    public init(container: String, settings: PeopleStore) throws {
        database = CKContainer(identifier: container).privateCloudDatabase
        self.settings = settings
        names = Set(try settings.setting("cloud.names", as: [String].self) ?? [])
        token = try settings.setting("cloud.token", as: Data.self).flatMap { try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
    }

    /// Asks iCloud to wake this device when another one writes something.
    public func subscribe() async throws {
        let subscription = CKDatabaseSubscription(subscriptionID: "vault-changes")
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        _ = try await translating("") { try await database.save(subscription) }
    }

    public func list(_ prefix: String) async throws -> [String] {
        if Date().timeIntervalSince(refreshedAt) > Self.refreshInterval { try await refresh() }
        return names.filter { $0.hasPrefix(prefix) }
    }

    public func get(_ name: String) async throws -> Data {
        let record = try await translating(name) { try await database.record(for: id(name)) }
        if let data = record["data"] as? Data { return data }
        guard let file = (record["file"] as? CKAsset)?.fileURL else { throw ObjectStoreError.notFound(name) }
        return try Data(contentsOf: file)
    }

    public func create(_ name: String, _ data: Data) async throws {
        let record = CKRecord(recordType: Self.type, recordID: id(name))
        var file: URL?
        defer { if let file { try? FileManager.default.removeItem(at: file) } }
        if data.count <= Self.inlineLimit {
            record["data"] = data
        } else {
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try data.write(to: url)
            file = url
            record["file"] = CKAsset(fileURL: url)
        }
        do {
            try await save(record)
        } catch let error as CKError where error.code == .zoneNotFound {
            _ = try await translating(name) { try await database.save(CKRecordZone(zoneID: zone)) }
            try await translating(name) { try await save(record) }
        } catch let error as CKError { throw Self.translate(error, name) }
        names.insert(name)
        try remember()
    }

    public func delete(_ name: String) async throws {
        do {
            _ = try await translating(name) { try await database.deleteRecord(withID: id(name)) }
        } catch ObjectStoreError.notFound {}
        names.remove(name)
        try remember()
    }

    /// Fails when the record exists, because a new record has no change tag.
    private func save(_ record: CKRecord) async throws {
        let (saved, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
        for result in saved.values { _ = try result.get() }
    }

    private func refresh() async throws {
        var more = true
        while more {
            do {
                // Without any desired keys, only the names come back.
                let changes = try await database.recordZoneChanges(inZoneWith: zone, since: token, desiredKeys: [])
                for id in changes.modificationResultsByID.keys { names.insert(Self.name(id)) }
                for deletion in changes.deletions { names.remove(Self.name(deletion.recordID)) }
                token = changes.changeToken
                more = changes.moreComing
            } catch let error as CKError {
                switch error.code {
                case .zoneNotFound:
                    (names, token, more) = ([], nil, false)
                case .userDeletedZone:
                    // The person cleared the app's iCloud data in Settings.
                    (names, token, more) = ([], nil, false)
                case .changeTokenExpired:
                    (names, token) = ([], nil)
                default: throw Self.translate(error, "")
                }
            }
        }
        refreshedAt = Date()
        try remember()
    }

    private func remember() throws {
        try settings.setSetting("cloud.names", to: names.sorted())
        try settings.setSetting("cloud.token", to: token.map { try NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) })
    }

    // Our names contain letters, digits, dashes and slashes, never full stops.
    private func id(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name.replacingOccurrences(of: "/", with: "."), zoneID: zone) }
    private static func name(_ id: CKRecord.ID) -> String { id.recordName.replacingOccurrences(of: ".", with: "/") }

    private func translating<T>(_ name: String, _ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as CKError { throw Self.translate(error, name) }
    }

    private static func translate(_ error: CKError, _ name: String) -> any Error {
        if error.code == .partialFailure, let inner = error.partialErrorsByItemID?.values.compactMap({ $0 as? CKError }).first { return translate(inner, name) }
        return switch error.code {
        case .serverRecordChanged: ObjectStoreError.alreadyExists(name)
        case .unknownItem, .zoneNotFound, .userDeletedZone: ObjectStoreError.notFound(name)
        case .notAuthenticated: ObjectStoreError.unavailable("Sign in to iCloud on this device")
        case .quotaExceeded: ObjectStoreError.unavailable("Your iCloud storage is full")
        case .networkUnavailable, .networkFailure: ObjectStoreError.unavailable("No connection")
        case .serviceUnavailable, .requestRateLimited, .zoneBusy, .accountTemporarilyUnavailable: ObjectStoreError.unavailable("iCloud is busy")
        default: error
        }
    }
}
#endif
