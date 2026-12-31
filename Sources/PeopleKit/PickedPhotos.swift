import Foundation

/// The pictures that were chosen for people in this app, on any device.
///
/// One is here first and waits for SyncKit. Once SyncKit has it, the person's
/// field ``Field/photo`` says which one it is.
extension PhotoStore {
    /// `person` is set while a picture waits, and `reference` once SyncKit has
    /// it. No number is used twice, so one that was replaced while SyncKit took
    /// it isn't mistaken for the new one.
    func createPicked() throws {
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS picked_photos(
            id INTEGER PRIMARY KEY AUTOINCREMENT, person TEXT UNIQUE, reference TEXT UNIQUE, version TEXT NOT NULL, look TEXT NOT NULL, data BLOB NOT NULL);
        """)
    }

    // MARK: Reading

    /// The picture of each person that has one here.
    func picked(of people: [EntityRecord]) throws -> [Photo] {
        var waiting: [String: (String, String)] = [:], known: [String: (String, String)] = [:]
        for (person, reference, version, look) in try db.query("SELECT person, reference, version, look FROM picked_photos", [], { ($0.optionalString(0), $0.optionalString(1), $0.string(2), $0.string(3)) }) {
            if let person { waiting[person] = (version, look) }
            if let reference { known[reference] = (version, look) }
        }
        guard !waiting.isEmpty || !known.isEmpty else { return [] }
        return people.compactMap { person in
            guard person.id.kind == .person, let (version, look) = waiting[person.id.rawValue] ?? person[string: Field.photo].flatMap({ known[$0] }) else { return nil }
            return Photo(source: .picked, identity: Identity(person: person.id), version: version, look: look)
        }
    }

    /// The same content has the same version.
    func pickedData(_ version: String) throws -> Data? { try db.query("SELECT data FROM picked_photos WHERE version = ? LIMIT 1", [.text(version)]) { $0.data(0) }.first }

    /// Whose picture SyncKit doesn't have yet.
    func waitingPeople() throws -> Set<EntityID> { Set(try db.query("SELECT person FROM picked_photos WHERE person IS NOT NULL") { EntityID(rawValue: $0.string(0)) }) }

    // MARK: Changing

    func pick(_ photo: PreparedPhoto, for person: EntityID) throws {
        try db.execute("INSERT OR REPLACE INTO picked_photos(person, version, look, data) VALUES(?, ?, ?, ?)", [
            .text(person.rawValue), .text(Self.version(of: photo.data)), .text(photo.look), .blob(photo.data),
        ])
    }

    /// Forgets a picture that SyncKit doesn't have. Returns whether there was one.
    @discardableResult
    func unpick(_ person: EntityID) throws -> Bool {
        try db.execute("DELETE FROM picked_photos WHERE person = ?", [.text(person.rawValue)])
        return db.changedRows > 0
    }

    func unpick(_ number: Int) throws { try db.execute("DELETE FROM picked_photos WHERE id = ? AND person IS NOT NULL", [SQLValue(number)]) }

    /// Has the pictures of people wait for SyncKit again, because it lost its
    /// copy: all of them, or `only` one. Returns whether there were any.
    @discardableResult
    func pickAgain(_ people: [EntityRecord], only: String? = nil) throws -> Bool {
        var found = false
        for person in people {
            guard let reference = person[string: Field.photo], only == nil || reference == only else { continue }
            // One that was chosen since goes before it.
            try db.execute("INSERT OR IGNORE INTO picked_photos(person, version, look, data) SELECT ?, version, look, data FROM picked_photos WHERE reference = ?", [.text(person.id.rawValue), .text(reference)])
            found = found || db.changedRows > 0
        }
        return found
    }

    // MARK: Sync

    func nextPicked() throws -> (number: Int, person: EntityID, data: Data)? {
        try db.query("SELECT id, person, data FROM picked_photos WHERE person IS NOT NULL ORDER BY id LIMIT 1") { ($0.int(0), EntityID(rawValue: $0.string(1)), $0.data(2)) }.first
    }

    /// Notes what SyncKit calls it, unless it was replaced or removed meanwhile.
    func attached(_ number: Int, as reference: String) throws { try db.execute("UPDATE picked_photos SET person = NULL, reference = ? WHERE id = ?", [.text(reference), SQLValue(number)]) }

    func pickedReferences() throws -> Set<String> { Set(try db.query("SELECT reference FROM picked_photos WHERE reference IS NOT NULL") { $0.string(0) }) }

    /// Takes in one from another device. Returns whether it is a picture.
    func loadPicked(_ data: Data, reference: String) throws -> Bool {
        guard let photo = PreparedPhoto(data) else { return false }
        // As it came, so that it's the same on every device.
        try db.execute("INSERT OR IGNORE INTO picked_photos(reference, version, look, data) VALUES(?, ?, ?, ?)", [
            .text(reference), .text(Self.version(of: data)), .text(photo.look), .blob(data),
        ])
        return true
    }

    func dropPicked(_ reference: String) throws { try db.execute("DELETE FROM picked_photos WHERE reference = ?", [.text(reference)]) }
}

extension PeopleStore {
    /// Shows a picture for someone, before any other there is of them. An
    /// import never changes it.
    public func setPhoto(_ photo: PreparedPhoto, of person: EntityID) throws {
        guard let person = try graph().person(person) else { return }
        try change { try photos.pick(photo, for: person.id) }
    }

    /// Takes away the picture that was chosen for someone. One from Contacts or
    /// an account shows again.
    public func removePhoto(of person: EntityID) throws {
        try change {
            for member in try graph().person(person)?.members ?? [] {
                let wasWaiting = try photos.unpick(member)
                guard try wasWaiting || entities.record(member)?.fields[Field.photo] != nil else { continue }
                try entities.edit(member) { $0.remove(Field.photo) }
            }
            try dropUnusedPhotos()
        }
    }

    /// The picture that another device chose at the same time. Nil until it's
    /// here.
    public func photo(_ version: FieldVersion, of person: EntityID) throws -> Photo? {
        guard let reference = version.value.string else { return nil }
        return try db.query("SELECT version, look FROM picked_photos WHERE reference = ?", [.text(reference)]) {
            Photo(source: .picked, identity: Identity(person: person), version: $0.string(0), look: $0.string(1))
        }.first
    }

    /// Edits and chosen photos that SyncKit may not have sent yet.
    public var waitingEdits: Int { get throws { try entities.waitingEdits + photos.waitingPeople().count } }

    /// The next photo for SyncKit, but only once it has every edit: one of them
    /// may take out the photo before.
    func nextPicked() throws -> (number: Int, person: EntityID, data: Data)? {
        try db.transaction { try entities.nextBatch() == nil ? photos.nextPicked() : nil }
    }

    /// Notes that SyncKit has a photo, and shows what it made of the person.
    func attached(_ number: Int, as reference: String, _ person: SyncedEntity?) throws {
        try db.transaction {
            try photos.attached(number, as: reference)
            if let person { try entities.receive([person]) }
            try dropUnusedPhotos()
        }
    }

    /// The photos that people have and that aren't on this device.
    func missingPicked() throws -> [String] {
        try db.transaction {
            try dropUnusedPhotos()
            return try usedPhotos().subtracting(photos.pickedReferences()).sorted()
        }
    }

    /// What two devices chose at the same time counts until someone decides.
    private func usedPhotos() throws -> Set<String> {
        Set(try entities.records(.person).flatMap { [$0[string: Field.photo]] + ($0.conflicts[Field.photo] ?? []).map(\.value.string) }.compactMap { $0 })
    }

    func dropUnusedPhotos() throws {
        for unused in try photos.pickedReferences().subtracting(usedPhotos()) { try photos.dropPicked(unused) }
    }
}
