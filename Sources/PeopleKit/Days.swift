import Crypto
import Foundation
#if canImport(Security)
import Security
#endif

/// What Days, the calendar app, may show about the people here. It reads this as its
/// `PeopleSnapshot`, and its docs/PEOPLE.md is the specification.
public struct DaysSnapshot: Codable, Sendable, Equatable {
    /// Days leaves other versions alone.
    public static let version = 1
    public static let fileName = "people-1.sealed"

    public var version = Self.version
    public var madeAt: Date
    public var people: [Person]

    public struct Person: Codable, Sendable, Equatable {
        public var id: EntityID
        public var name: String
        public var emails: [String]
        /// A few words that tell two people with one name apart.
        public var detail: String?
        public var birthday: Birthday?
        /// Such as `Close`.
        public var circle: String?
        public var lastContact: Date?
        /// Since when it's time to be in touch again. Nil until then.
        public var dueSince: Date?
        public var note: String?
    }

    /// The file: JSON, sealed with AES-GCM. Its name goes into the seal.
    func sealed(with key: Data) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        guard let box = try AES.GCM.seal(encoder.encode(self), using: SymmetricKey(data: key), authenticating: Data(Self.fileName.utf8)).combined else { throw CocoaError(.fileWriteUnknown) }
        return box
    }
}

extension PeopleStore {
    /// Everyone with a name who is alive.
    /// - Parameter notes: whether the latest note about each of them goes in.
    public func daysSnapshot(now: Date = Date(), calendar: Calendar = .current, notes: Bool) throws -> DaysSnapshot {
        let graph = try graph(), engine = try nudgeEngine(graph, now: now, calendar: calendar)
        // The same people that this app says to get in touch with, so nobody
        // who was put off.
        let due = Dictionary(engine.digest().nudges.filter { $0.kind == .keepInTouch }.map { ($0.person, $0.date) }, uniquingKeysWith: { a, _ in a })
        let people = graph.people.values.filter { $0.isNamed && !$0.hasDied }.map { person in
            DaysSnapshot.Person(
                id: person.id, name: person.name, emails: person.identities(.email).map(\.value), detail: person.from, birthday: person.birthday, circle: person.circle?.title,
                lastContact: engine.lastContact[person.id]?.date, dueSince: due[person.id],
                note: notes ? graph.notes[person.id]?.filter { !$0.plain.isEmpty }.max { $0.date < $1.date }?.plain : nil)
        }
        return DaysSnapshot(madeAt: now, people: people.sorted { ($0.name, $0.id) < ($1.name, $1.id) })
    }
}

/// The links between the two apps. Days opens someone here with
/// `com.j23n.people://person?id=person:…`, because iOS has an app of its own for
/// `people:`.
public enum DaysLink {
    /// Opens an event in Days. Nil for one that isn't from there.
    public static func event(_ event: Event) -> URL? {
        guard event.isFromDays else { return nil }
        var parts = URLComponents()
        (parts.scheme, parts.host, parts.queryItems) = ("days", "event", [URLQueryItem(name: "id", value: String(event.id.dropFirst(HistoryItem.daysPrefix.count)))])
        return parts.url
    }

    public static func person(_ url: URL) -> EntityID? {
        guard url.scheme?.lowercased() == "com.j23n.people", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host == "person",
              let id = parts.queryItems?.first(where: { $0.name == "id" })?.value.map(EntityID.init(rawValue:)), id.kind == .person, !id.name.isEmpty else { return nil }
        return id
    }
}

/// The file for Days and the one from it, in an App Group that both apps are in.
/// Each has a key of its own, in a Keychain access group that both are in.
public enum DaysShare {
    /// Whether this build is in those groups.
    public static var isAvailable: Bool { place != nil }

    #if canImport(Security)
    public struct Failure: Error, CustomStringConvertible {
        public let status: OSStatus
        public var description: String { SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)" }
    }

    /// Days made its file and the key for it is gone.
    public struct NoKey: Error, CustomStringConvertible {
        public var description: String { "Their key is missing. Turn sharing off and on again in Days’ settings." }
    }

    private static let place: (folder: URL, keychain: String)? = {
        func setting(_ name: String) -> String? { (Bundle.main.object(forInfoDictionaryKey: name) as? String).flatMap { $0.isEmpty ? nil : $0 } }
        // Without a team, the access group starts with the dot after it.
        guard let group = setting("PeopleDaysGroup"), let keychain = setting("PeopleDaysKeychain"), !keychain.hasPrefix("."),
              let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return (folder.appending(path: "Shared", directoryHint: .isDirectory), keychain)
    }()

    public static func write(_ snapshot: DaysSnapshot) throws {
        guard let (folder, keychain) = place else { return }
        var file = folder.appending(path: DaysSnapshot.fileName)
        let sealed = try snapshot.sealed(with: key(in: keychain))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        // Sync also changes people while the device is locked.
        try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try sealed.write(to: file, options: .atomic)
        #endif
        // A backup doesn't have the key.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    public static func remove() throws {
        guard let file = place?.folder.appending(path: DaysSnapshot.fileName), FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    /// The events that Days shares. Nil when it doesn't.
    public static func events() throws -> DaysEvents? {
        guard let (folder, keychain) = place else { return nil }
        let sealed: Data
        do { sealed = try Data(contentsOf: folder.appending(path: DaysEvents.fileName)) } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        guard let key = try existingKey(item(in: keychain, service: "people")) else { throw NoKey() }
        return try DaysEvents(sealed: sealed, key: key)
    }

    /// When Days wrote them last. Nil when there are none.
    public static var eventsChangedAt: Date? {
        guard let file = place?.folder.appending(path: DaysEvents.fileName) else { return nil }
        return try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
    }

    /// The key of an app's file: `days` for the one that Days reads, `people` for
    /// the one from Days.
    private static func item(in group: String, service: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "key", kSecAttrAccessGroup: group, kSecUseDataProtectionKeychain: true]
    }

    private static func existingKey(_ item: [CFString: Any]) throws -> Data? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let key = found as? Data else { throw Failure(status: status) }
        return key
    }

    /// The key for the file for Days, or a new one the first time.
    private static func key(in group: String) throws -> Data {
        let item = item(in: group, service: "days")
        if let key = try existingKey(item) { return key }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let added = SecItemAdd(item.merging([kSecValueData: key, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
        return key
    }
    #else
    private static let place: URL? = nil
    #endif
}
