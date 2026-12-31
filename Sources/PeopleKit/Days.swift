import Foundation

/// What Days, the calendar app, may show about the people here. It reads this as its
/// `PeopleSnapshot`. docs/days.md describes the file.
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
        /// The name of the file with their picture (`DaysPhotos.swift`).
        public var photo: String?
    }

    func sealed(with key: Data) throws -> Data { try SealedFile.seal(json: self, as: Self.fileName, with: key) }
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
    public static var isAvailable: Bool { folder != nil }

    /// Days made its file and the key for it is gone.
    public struct NoKey: Error, CustomStringConvertible {
        public var description: String { "Their key is missing. Turn sharing off and on again in Days’ settings." }
    }

    private static let folder = SharedFolder(group: "PeopleDaysGroup", keychain: "PeopleDaysKeychain")

    /// - Parameters:
    ///   - photos: whose pictures go with it.
    ///   - read: gives a picture. It's only asked for those that Days doesn't have.
    public static func write(_ snapshot: DaysSnapshot, photos: [EntityID: Photo], reading read: (Photo) throws -> Data?) throws {
        try folder?.write(snapshot, photos: photos, reading: read)
    }

    public static func remove() throws { try folder?.removeDaysSnapshot() }

    /// The events that Days shares. Nil when it doesn't.
    public static func events() throws -> DaysEvents? {
        guard let folder, let sealed = try folder.read(DaysEvents.fileName) else { return nil }
        guard let key = try folder.existingKey("people") else { throw NoKey() }
        return try DaysEvents(sealed: sealed, key: key)
    }

    /// When Days wrote them last. Nil when there are none.
    public static var eventsChangedAt: Date? { folder?.changedAt(DaysEvents.fileName) }
}
