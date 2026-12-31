import Foundation

/// The names that Pellicola, the photo library, offers for a face. The
/// specification of both files is docs/pellicola.md.
public struct PellicolaNames: Codable, Sendable, Equatable {
    static let version = 1
    static let fileName = "names-1.sealed"

    public var version = Self.version
    public var madeAt: Date
    public var people: [Person]

    public struct Person: Codable, Sendable, Equatable {
        public var id: EntityID
        /// Whoever was joined into this person. Pellicola may still know them by
        /// this ID, and needs it when they are separated again.
        public var joined: [EntityID]
        public var name: String
        public var contactNames: [String]
    }

    func sealed(with key: Data) throws -> Data { try SealedFile.seal(self, as: Self.fileName, with: key) }
}

/// Whom Pellicola has photos of.
public struct PellicolaPhotos: Decodable, Sendable, Equatable {
    static let version = 1
    static let fileName = "photos-1.sealed"

    var people: [Album]

    /// The photos of one person.
    public struct Album: Decodable, Sendable, Equatable {
        var id: EntityID
        /// How many there are.
        public var photos: Int
        /// Opens them in Pellicola.
        public var link: URL

        public init(id: EntityID, photos: Int, link: URL) { (self.id, self.photos, self.link) = (id, photos, link) }
    }

    /// A version of Pellicola that is newer than this app wrote the file.
    public struct Newer: Error, CustomStringConvertible {
        public var description: String { "This version of People can’t read them. Update People." }
    }

    /// The file was damaged, or its key is another one or gone. Pellicola makes a
    /// new one at every launch.
    public struct Damaged: Error, CustomStringConvertible {
        public var description: String { "Their file is damaged. Open Pellicola to make a new one." }
    }

    public init(_ albums: [Album]) { people = albums }

    init(sealed: Data, key: Data) throws {
        let photos: Self?
        do { photos = try SealedFile.open(sealed, as: Self.fileName, with: key, version: Self.version) } catch { throw Damaged() }
        guard let photos else { throw Newer() }
        self = photos
        // Nothing but one of these apps is opened from here.
        people.removeAll { $0.photos < 1 || $0.link.scheme?.lowercased().hasPrefix("com.j23n.") != true }
    }

    /// How many people have photos there.
    public var count: Int { people.count }

    /// Theirs, or those of whoever was joined into them since Pellicola wrote
    /// this. The most, if there are several.
    public func album(of person: Person) -> Album? { people.filter { person.members.contains($0.id) }.max { $0.photos < $1.photos } }
}

extension PeopleStore {
    /// Everyone with a name, also those who died: there are still photos of them.
    public func pellicolaNames(now: Date = Date()) throws -> PellicolaNames {
        let people = try graph().people.values.filter(\.isNamed).map { person in
            PellicolaNames.Person(id: person.id, joined: person.members.filter { $0 != person.id }, name: person.name, contactNames: person.contactNames)
        }
        return PellicolaNames(madeAt: now, people: people.sorted { ($0.name, $0.id) < ($1.name, $1.id) })
    }
}

/// The file for Pellicola and the one from it, in an App Group and a Keychain
/// access group that no other app is in.
public enum PellicolaShare {
    /// Whether this build is in those groups.
    public static var isAvailable: Bool { folder != nil }

    private static let folder = SharedFolder(group: "PeoplePellicolaGroup", keychain: "PeoplePellicolaKeychain")

    public static func write(_ names: PellicolaNames) throws {
        try folder?.write(PellicolaNames.fileName, key: "pellicola") { try names.sealed(with: $0) }
    }

    public static func remove() throws { try folder?.remove(PellicolaNames.fileName) }

    /// Nil when Pellicola isn't here, or hasn't run since sharing was turned on.
    public static func photos() throws -> PellicolaPhotos? {
        guard let folder, let sealed = try folder.read(PellicolaPhotos.fileName) else { return nil }
        guard let key = try folder.existingKey("people") else { throw PellicolaPhotos.Damaged() }
        return try PellicolaPhotos(sealed: sealed, key: key)
    }

    /// When Pellicola wrote them last. Nil when there are none.
    public static var photosChangedAt: Date? { folder?.changedAt(PellicolaPhotos.fileName) }
}
