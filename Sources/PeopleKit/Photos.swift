import Crypto
import Foundation

/// Someone's picture, without its content. It belongs to the account it came
/// from, so it goes to whoever has that account, and leaves them with it.
public struct Photo: Hashable, Sendable, Identifiable {
    /// Where it came from. The first that has one is shown. `picked` is one that
    /// was chosen in this app (`PickedPhotos.swift`), and `pellicola` one
    /// that was chosen in Pellicola (`PellicolaPortraits.swift`). One that
    /// Pellicola picked by itself often changes, so it comes last.
    public enum Source: String, Sendable, CaseIterable {
        case picked, pellicola, contacts, signal, linkedin, pellicolaAutomatic

        /// Whether it stays on this device, and out of Contacts.
        var isFromPellicola: Bool { self == .pellicola || self == .pellicolaAutomatic }
    }

    public let source: Source
    /// The account it is of. For one from Contacts or Pellicola, or picked here,
    /// the person.
    public let identity: Identity
    /// Changes with the picture.
    public let version: String
    /// What it looks like, which survives saving it in another size.
    public let look: String
    public var id: String { "\(source.rawValue) \(identity.key)" }

    public func looksLike(_ other: PreparedPhoto) -> Bool { Self.isSame(look, other.look) }

    /// Whether two looks are of the same picture. Compressing it again changes
    /// little of it.
    static func isSame(_ a: String, _ b: String) -> Bool {
        guard let a = UInt64(a, radix: 16), let b = UInt64(b, radix: 16) else { return false }
        return (a ^ b).nonzeroBitCount <= 5
    }
}

/// A picture that the app put on someone's contact, and whose it is. Reading it
/// back from there mustn't make it the person's own, because the account may
/// turn out to be someone else's.
public struct SavedPhoto: Hashable, Sendable {
    public let identity: Identity
    let look: String

    init(_ photo: Photo) { (identity, look) = (photo.identity, photo.look) }

    init?(_ text: String) {
        guard let space = text.firstIndex(of: " ") else { return nil }
        (look, identity) = (String(text[..<space]), Identity(key: String(text[text.index(after: space)...])))
    }

    var text: String { "\(look) \(identity.key)" }

    /// The photo as it is on the contact. It may no longer be here.
    var photo: Photo { Photo(source: isPicked ? .picked : identity.kind == .linkedin ? .linkedin : .signal, identity: identity, version: "", look: look) }
    /// Whether it was picked here, and so is of a person and not of an account.
    var isPicked: Bool { identity.kind == nil }
}

/// A picture made ready to keep: square, small and in a common format.
public struct PreparedPhoto: Sendable {
    public let data: Data
    public let look: String

    /// Nil when it isn't a picture.
    public init?(_ data: Data) {
        #if canImport(ImageIO)
        guard let prepared = PhotoImage.prepare(data) else { return nil }
        self = prepared
        #else
        // Only for tests, where nothing can draw.
        guard !data.isEmpty else { return nil }
        (self.data, look) = (data, Data(SHA256.hash(data: data).prefix(8)).hex)
        #endif
    }

    /// The same picture, no wider than `side`.
    static func small(_ data: Data, side: Int) -> Data? {
        #if canImport(ImageIO)
        PhotoImage.prepare(data, side: side)?.data
        #else
        PreparedPhoto(data)?.data
        #endif
    }

    init(data: Data, look: String) { (self.data, self.look) = (data, look) }
}

/// The pictures of people. The Mac that imports writes them, and the other
/// devices get them through sync (`PeopleSync+Photos.swift`).
public final class PhotoStore: Sendable {
    let db: Database

    init(db: Database) throws {
        self.db = db
        // `entity` names the photo's entity in SyncKit, and `reference` its
        // content there. Neither is set while it waits to be written.
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS photos(
            id TEXT PRIMARY KEY, source TEXT NOT NULL, identity TEXT NOT NULL, version TEXT NOT NULL, look TEXT NOT NULL, data BLOB NOT NULL,
            entity TEXT UNIQUE, reference TEXT);
        CREATE TABLE IF NOT EXISTS photos_dropped(entity TEXT PRIMARY KEY) WITHOUT ROWID;
        """)
        try createPicked()
        try createPortraits()
    }

    // MARK: Reading

    public func all() throws -> [Photo] { try db.query("SELECT source, identity, version, look FROM photos ORDER BY id", [], Self.photo).compactMap { $0 } }
    public func data(_ photo: Photo) throws -> Data? {
        if photo.source == .picked { return try pickedData(photo.version) }
        if photo.source.isFromPellicola { return try portraitData(photo) }
        return try db.query("SELECT data FROM photos WHERE id = ?", [.text(photo.id)]) { $0.data(0) }.first
    }

    /// Nil for a source that a later version added.
    private static func photo(_ row: Row) -> Photo? {
        Photo.Source(rawValue: row.string(0)).map { Photo(source: $0, identity: Identity(key: row.string(1)), version: row.string(2), look: row.string(3)) }
    }

    // MARK: Importing

    /// Keeps a picture unless this version of it is here already. `content` is
    /// only read when it isn't. Returns whether anything changed.
    @discardableResult
    public func save(_ source: Photo.Source, of identity: Identity, version: String, _ content: () throws -> Data?) throws -> Bool {
        let id = Self.id(source, identity)
        guard try db.query("SELECT version FROM photos WHERE id = ?", [.text(id)], { $0.string(0) }).first != version,
              let data = try content(), let prepared = PreparedPhoto(data) else { return false }
        try save(Photo(source: source, identity: identity, version: version, look: prepared.look), prepared.data)
        return true
    }

    /// The version of a picture that has none of its own.
    static func version(of content: Data) -> String { Data(SHA256.hash(data: content).prefix(16)).hex }

    /// Removes the pictures from one source, except those of `kept`. Returns
    /// whether there were any.
    @discardableResult
    public func remove(_ source: Photo.Source, except kept: Set<Identity> = []) throws -> Bool {
        try db.transaction {
            let gone = try db.query("SELECT identity FROM photos WHERE source = ?", [.text(source.rawValue)]) { Identity(key: $0.string(0)) }.filter { !kept.contains($0) }
            for identity in gone { try remove(Self.id(source, identity)) }
            return !gone.isEmpty
        }
    }

    private static func id(_ source: Photo.Source, _ identity: Identity) -> String { "\(source.rawValue) \(identity.key)" }

    private func save(_ photo: Photo, _ data: Data, entity: String? = nil, reference: String? = nil) throws {
        try db.transaction {
            try remove(photo.id)
            try db.execute("INSERT INTO photos(id, source, identity, version, look, data, entity, reference) VALUES(?, ?, ?, ?, ?, ?, ?, ?)", [
                .text(photo.id), .text(photo.source.rawValue), .text(photo.identity.key), .text(photo.version), .text(photo.look), .blob(data), SQLValue(entity), SQLValue(reference),
            ])
        }
    }

    private func remove(_ id: String) throws {
        try db.execute("INSERT OR IGNORE INTO photos_dropped(entity) SELECT entity FROM photos WHERE id = ? AND entity IS NOT NULL", [.text(id)])
        try db.execute("DELETE FROM photos WHERE id = ?", [.text(id)])
    }

    // MARK: Sync

    /// Entities to delete, because their picture was replaced or removed here,
    /// or because writing them was cut short.
    func dropped() throws -> [String] {
        try db.transaction {
            try db.execute("INSERT OR IGNORE INTO photos_dropped(entity) SELECT entity FROM photos WHERE entity IS NOT NULL AND reference IS NULL")
            try db.execute("UPDATE photos SET entity = NULL WHERE reference IS NULL")
            return try db.query("SELECT entity FROM photos_dropped ORDER BY entity") { $0.string(0) }
        }
    }

    func forgetDropped(_ entity: String) throws { try db.execute("DELETE FROM photos_dropped WHERE entity = ?", [.text(entity)]) }
    func drop(_ entity: String) throws { try db.execute("INSERT OR IGNORE INTO photos_dropped(entity) VALUES(?)", [.text(entity)]) }

    /// Begins to write the next picture that no other device has.
    func begin() throws -> (photo: Photo, data: Data, entity: String)? {
        try db.transaction {
            guard let photo = try db.query("SELECT source, identity, version, look FROM photos WHERE entity IS NULL ORDER BY id LIMIT 1", [], Self.photo).first ?? nil, let data = try data(photo) else { return nil }
            let entity = UUID().uuidString.lowercased()
            try db.execute("UPDATE photos SET entity = ? WHERE id = ?", [.text(entity), .text(photo.id)])
            return (photo, data, entity)
        }
    }

    /// Notes that SyncKit has it, unless it was replaced meanwhile.
    func finish(_ entity: String, reference: String) throws { try db.execute("UPDATE photos SET reference = ? WHERE entity = ?", [.text(reference), .text(entity)]) }

    func entity(reference: String) throws -> String? { try db.query("SELECT entity FROM photos WHERE reference = ?", [.text(reference)]) { $0.string(0) }.first }

    /// Has a picture written again.
    func rewrite(_ entity: String) throws { try db.execute("UPDATE photos SET entity = NULL, reference = NULL WHERE entity = ?", [.text(entity)]) }

    /// Every entity that needs no loading: those here, and those to be deleted.
    func known() throws -> Set<String> { Set(try db.query("SELECT entity FROM photos WHERE entity IS NOT NULL UNION SELECT entity FROM photos_dropped") { $0.string(0) }) }

    /// Takes in a picture from the Mac that imports.
    func load(_ photo: Photo, _ data: Data, entity: String, reference: String) throws {
        try save(photo, data, entity: entity, reference: reference)
    }

    func isHere(_ photo: Photo) throws -> Bool { try !db.query("SELECT 1 FROM photos WHERE id = ?", [.text(photo.id)]) { $0.int(0) }.isEmpty }

    /// Deletes the pictures whose entities are gone. The Mac that imports
    /// keeps them and writes them again, because it alone takes them away.
    /// Returns whether anything changed.
    func dropAllExcept(_ entities: Set<String>, importsHistory: Bool) throws -> Bool {
        try db.transaction {
            var changed = false
            for gone in try db.query("SELECT entity FROM photos_dropped", [], { $0.string(0) }) where !entities.contains(gone) { try forgetDropped(gone) }
            for gone in try db.query("SELECT entity FROM photos WHERE reference IS NOT NULL", [], { $0.string(0) }) where !entities.contains(gone) {
                if importsHistory { try rewrite(gone) } else {
                    try db.execute("DELETE FROM photos WHERE entity = ?", [.text(gone)])
                    changed = true
                }
            }
            return changed
        }
    }

    func deleteAll() throws { try db.transaction { try db.executeScript("DELETE FROM photos; DELETE FROM photos_dropped; DELETE FROM picked_photos; DELETE FROM pellicola_photos;") } }

    /// Has all of them written again, for when SyncKit's copy is gone.
    func forgetEntities() throws { try db.transaction { try db.executeScript("UPDATE photos SET entity = NULL, reference = NULL; DELETE FROM photos_dropped;") } }
}

extension PeopleStore {
    private static let photosOffKey = "photos.off"

    /// Whether this device shows, reads and saves photos. Each device has its
    /// own switch.
    public var usesPhotos: Bool { get throws { try setting(Self.photosOffKey) != true } }

    public func setUsesPhotos(_ isOn: Bool) throws {
        try setSetting(Self.photosOffKey, to: isOn ? nil : true)
        didChange()
    }

    /// Whose pictures are worth keeping: people here, those you were in touch
    /// with, and those who may be someone here. Group chats are full of others.
    public func wantsPhoto() throws -> (Identity) -> Bool {
        let graph = try graph(), direct = Set(try history.latestDirect(until: .distantFuture).keys)
        let guessed = Set(try reviewItems().compactMap { if case let .knownName(identity, _, _) = $0 { identity } else { nil } })
        return { graph.owner(of: $0) != nil || direct.contains($0) || guessed.contains($0) }
    }
}
