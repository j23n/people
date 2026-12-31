import Foundation

/// The pictures that Pellicola left of the people here (docs/pellicola.md).
/// Each device has its own copy, which goes to no other device and not to Contacts.
extension PhotoStore {
    func createPortraits() throws {
        try db.executeScript("CREATE TABLE IF NOT EXISTS pellicola_photos(person TEXT PRIMARY KEY, version TEXT NOT NULL, chosen INTEGER NOT NULL, look TEXT NOT NULL, data BLOB NOT NULL);")
    }

    func portraits() throws -> [Photo] {
        try db.query("SELECT person, version, look, chosen FROM pellicola_photos ORDER BY person") {
            Photo(source: $0.int(3) == 1 ? .pellicola : .pellicolaAutomatic, identity: Identity(person: EntityID(rawValue: $0.string(0))), version: $0.string(1), look: $0.string(2))
        }
    }

    func portraitData(_ photo: Photo) throws -> Data? { try db.query("SELECT data FROM pellicola_photos WHERE version = ? LIMIT 1", [.text(photo.version)]) { $0.data(0) }.first }

    func removePortrait(of person: EntityID) throws { try db.execute("DELETE FROM pellicola_photos WHERE person = ?", [.text(person.rawValue)]) }

    fileprivate func portraitVersions() throws -> [EntityID: String] {
        Dictionary(uniqueKeysWithValues: try db.query("SELECT person, version FROM pellicola_photos") { (EntityID(rawValue: $0.string(0)), $0.string(1)) })
    }

    fileprivate func savePortrait(_ photo: PreparedPhoto, version: String, isChosen: Bool, of person: EntityID) throws {
        try db.execute("INSERT OR REPLACE INTO pellicola_photos(person, version, chosen, look, data) VALUES(?, ?, ?, ?, ?)", [
            .text(person.rawValue), .text(version), SQLValue(isChosen ? 1 : 0), .text(photo.look), .blob(photo.data),
        ])
    }

    /// Returns whether that wasn't known.
    fileprivate func note(isChosen: Bool, of person: EntityID) throws -> Bool {
        let value = SQLValue(isChosen ? 1 : 0)
        try db.execute("UPDATE pellicola_photos SET chosen = ? WHERE person = ? AND chosen <> ?", [value, .text(person.rawValue), value])
        return db.changedRows > 0
    }
}

extension PeopleStore {
    /// Pellicola named a picture that can't be read. The one from before stays.
    public struct MissingPortraits: Error, CustomStringConvertible {
        public var description: String { "Some of its pictures can’t be read. Open Pellicola to make new ones." }
    }

    /// Shows the pictures that Pellicola has now, and takes away the others. Nil
    /// takes away all of them.
    /// - Parameter read: gives the picture of a version. It's only asked for
    ///   those that aren't here.
    public func takePortraits(_ photos: PellicolaPhotos?, reading read: (String) throws -> Data?) throws {
        let store = self.photos, graph = try graph()
        var old = try store.portraitVersions(), hasChanged = false, isMissing = false
        defer { if hasChanged { didChange() } }
        for album in photos?.people ?? [] {
            // Whoever was deleted here since needs none.
            guard let version = album.portrait, graph.resolve(album.id) != nil else { continue }
            let isChosen = album.chosen == true
            guard old.removeValue(forKey: album.id) != version else {
                if try store.note(isChosen: isChosen, of: album.id) { hasChanged = true }
                continue
            }
            // Nothing that is larger is a picture for here.
            guard let data = try? read(version), data.count <= 1_000_000, let photo = PreparedPhoto(data) else {
                isMissing = true
                continue
            }
            try store.savePortrait(photo, version: version, isChosen: isChosen, of: album.id)
            hasChanged = true
        }
        for person in old.keys {
            try store.removePortrait(of: person)
            hasChanged = true
        }
        if isMissing { throw MissingPortraits() }
    }
}
