import Crypto
import Foundation
#if canImport(Security)
import Security
#endif

/// What the app leaves for Localcal, in the App Group both are in
/// (Localcal's docs/PEOPLE.md). The same format as its `PeopleSnapshot`.
public struct LocalcalSnapshot: Codable, Sendable, Equatable {
    /// A reader leaves a newer version alone.
    public static let version = 1
    public static let fileName = "people-1.sealed"

    public var version: Int
    public var madeAt: Date
    public var people: [Person]

    public init(madeAt: Date, people: [Person]) {
        (version, self.madeAt, self.people) = (Self.version, madeAt, people)
    }

    /// One person, as Localcal's `KnownPerson` reads them.
    public struct Person: Codable, Sendable, Equatable, Identifiable {
        /// `person:…`, as in this app.
        public var id: String
        public var name: String
        public var nickname: String?
        public var emails: [String]
        /// What tells two people with one name apart.
        public var detail: String?
        public var birthday: Birthday?
        /// Such as `Close`.
        public var circle: String?
        public var lastContact: Date?
        /// Since when it's time to be in touch again.
        public var dueSince: Date?
        /// The latest note, when the person lets this app share those.
        public var note: String?

        public init(id: String, name: String, nickname: String? = nil, emails: [String] = [], detail: String? = nil, birthday: Birthday? = nil, circle: String? = nil, lastContact: Date? = nil, dueSince: Date? = nil, note: String? = nil) {
            (self.id, self.name, self.nickname, self.emails, self.detail, self.birthday) = (id, name, nickname, emails, detail, birthday)
            (self.circle, self.lastContact, self.dueSince, self.note) = (circle, lastContact, dueSince, note)
        }
    }
}

extension PeopleStore {
    /// What Localcal may show about everyone, from what this app shows itself.
    /// - Parameter notes: whether the latest note about each person goes in.
    public func localcalSnapshot(now: Date = Date(), calendar: Calendar = .current, notes: Bool) throws -> LocalcalSnapshot {
        let graph = try graph()
        let lastContact = Dictionary(try people(now: now).compactMap { summary in
            if case let .person(id) = summary.id, let last = summary.lastContact { (id, last.date) } else { nil }
        }, uniquingKeysWith: { a, _ in a })
        let notesByPerson = notes ? graph.notes : [:]
        // The graph gives someone without a name one ("No name"), which is of
        // no use as a guest.
        var named: Set<EntityID> = []
        for person in graph.people.values where try entities.record(person.id)?[string: Field.name] != nil { named.insert(person.id) }
        return LocalcalSnapshot(
            madeAt: now,
            people: graph.people.values
                .filter { named.contains($0.id) && !$0.hasDied }
                .map { person in
                    let due = person.intervalDays.flatMap { interval in
                        lastContact[person.id].map { calendar.date(byAdding: .day, value: interval, to: $0) ?? $0 }
                    }
                    return LocalcalSnapshot.Person(
                        id: person.id.rawValue,
                        name: person.name,
                        emails: person.identities(.email).map(\.value),
                        detail: person.from,
                        birthday: person.birthday,
                        circle: person.circle?.title,
                        lastContact: lastContact[person.id],
                        dueSince: due.flatMap { $0 <= now ? $0 : nil },
                        note: notesByPerson[person.id]?.filter { !$0.text.isEmpty }.max { $0.date < $1.date }?.plain
                    )
                }
                .sorted { $0.name < $1.name }
        )
    }
}

/// The link Localcal opens: `people://person?id=<ID>`.
public enum LocalcalLink {
    /// The person it names, if it is this app's.
    public static func person(_ url: URL) -> EntityID? {
        guard url.scheme == "people", url.host() == "person",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let id = parts.queryItems?.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
        return EntityID(rawValue: id)
    }

    public static func url(person id: EntityID) -> URL? {
        var parts = URLComponents()
        (parts.scheme, parts.host) = ("people", "person")
        parts.queryItems = [URLQueryItem(name: "id", value: id.rawValue)]
        return parts.url
    }
}

#if canImport(Security)
/// Where the snapshot goes, and the key that seals it. Only a build with a
/// team has an App Group and a shared Keychain, so `nil` without one.
public enum LocalcalShare {
    public struct Failure: Error, CustomStringConvertible {
        public let status: Int32
        public var description: String { "Keychain: \(status)" }
    }

    /// The folder in the App Group, and the key in the shared Keychain.
    /// Localcal's `ShareKey` and `SealedFile` are the other end of this.
    private struct Place {
        let folder: URL
        let accessGroup: String

        var file: URL { folder.appending(path: "Shared", directoryHint: .isDirectory).appending(path: LocalcalSnapshot.fileName) }
    }

    private static func place() -> Place? {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let group = info["PeopleLocalcalGroup"] as? String, !group.isEmpty,
              let keychain = info["PeopleLocalcalKeychain"] as? String, !keychain.isEmpty,
              let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return Place(folder: folder, accessGroup: keychain)
    }

    /// Writes the snapshot, making the key the first time. Localcal reads it.
    public static func write(_ snapshot: LocalcalSnapshot) throws {
        guard let place = place() else { return }
        try FileManager.default.createDirectory(at: place.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        guard let box = try AES.GCM.seal(encoder.encode(snapshot), using: SymmetricKey(data: try key(place.accessGroup)), authenticating: Data(LocalcalSnapshot.fileName.utf8)).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        #if os(iOS)
        try box.write(to: place.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try box.write(to: place.file, options: .atomic)
        #endif
        var values = URLResourceValues(), file = place.file
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    /// Takes the snapshot away, when the person turns sharing off.
    public static func remove() throws {
        guard let place = place(), FileManager.default.fileExists(atPath: place.file.path) else { return }
        try FileManager.default.removeItem(at: place.file)
    }

    /// The 256-bit key of the sealed file, or a new one the first time.
    private static func key(_ accessGroup: String) throws -> Data {
        let item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "localcal", kSecAttrAccount: "key",
            kSecAttrAccessGroup: accessGroup, kSecUseDataProtectionKeychain: true,
        ]
        var query = item
        query[kSecReturnData] = true
        var found: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &found) {
        case errSecSuccess:
            guard let data = found as? Data else { throw Failure(status: errSecItemNotFound) }
            return data
        case errSecItemNotFound: break
        case let status: throw Failure(status: status)
        }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var new = item
        (new[kSecValueData], new[kSecAttrAccessible]) = (key, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
        let status = SecItemAdd(new as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
        return key
    }
}
#endif
