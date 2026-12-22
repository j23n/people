import Automerge
import Foundation

/// One change to one entity, as it travels between devices.
struct EntityOperation: Codable, Sendable {
    var entity: EntityID
    var changes: Data?
    var tombstone: Tombstone?
}

/// Records that an entity was deleted, and exactly which edits the person had
/// seen when they deleted it. An edit outside that set brings the entity back.
struct Tombstone: Codable, Sendable, Equatable {
    var id: String
    var heads: Data
    var deletedAt: Date
    var device: String
}

/// A merge that needed no decision, listed so that nothing changes unseen.
public struct SettledChange: Sendable, Identifiable, Equatable {
    public enum Outcome: String, Sendable { case bothKept, oneShown }
    public let id: Int
    public let entity: EntityID
    public let field: String?
    public let outcome: Outcome
    public let device: String
    public let at: Date
}

/// The entity was deleted, and every device has erased it since.
public struct DeletedError: Error, CustomStringConvertible {
    public let description = "This was deleted on another device."
}

/// Everything the person can edit. Each entity is its own Automerge document,
/// so edits made on two offline devices always merge, and erasing one entity
/// can erase its history as well.
public final class EntityStore: @unchecked Sendable {
    let db: Database
    private let actorLock = NSLock()
    private var _device: String
    /// Part of the Automerge actor. An actor and a number name a change, so two
    /// different changes must never share them. New at every start, because the
    /// database may have gone back to a backup.
    private let session = UUID().uuidString.prefix(8).lowercased()

    /// The device that new edits are signed with.
    var device: String {
        get { actorLock.withLock { _device } }
        set { actorLock.withLock { _device = newValue } }
    }

    /// Told about every event that changes, whichever device changed it, and
    /// about nil when it is deleted.
    private let onEvent: @Sendable (EntityID, EntityRecord?) throws -> Void

    init(db: Database, device: String, onEvent: @escaping @Sendable (EntityID, EntityRecord?) throws -> Void = { _, _ in }) throws {
        self.db = db
        self.onEvent = onEvent
        _device = device
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS entities(id TEXT PRIMARY KEY, kind TEXT NOT NULL, doc BLOB NOT NULL, record BLOB NOT NULL, live INTEGER NOT NULL);
        CREATE INDEX IF NOT EXISTS entities_kind ON entities(kind, live);
        CREATE TABLE IF NOT EXISTS tombstones(id TEXT PRIMARY KEY, entity TEXT NOT NULL, heads BLOB NOT NULL, at REAL NOT NULL, device TEXT NOT NULL, via TEXT, number INTEGER);
        CREATE INDEX IF NOT EXISTS tombstones_entity ON tombstones(entity);
        CREATE TABLE IF NOT EXISTS outbox(seq INTEGER PRIMARY KEY AUTOINCREMENT, operation BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS erased(entity TEXT PRIMARY KEY) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS settled(id INTEGER PRIMARY KEY, entity TEXT NOT NULL, field TEXT, outcome TEXT NOT NULL, device TEXT NOT NULL, at REAL NOT NULL);
        """)
    }

    // MARK: Reading

    public func record(_ id: EntityID) throws -> EntityRecord? {
        try db.query("SELECT record FROM entities WHERE id = ? AND live = 1", [.text(id.rawValue)]) {
            try Wire.decode(EntityRecord.self, from: $0.data(0))
        }.first
    }

    func isDeleted(_ id: EntityID) throws -> Bool {
        try db.query("SELECT live FROM entities WHERE id = ?", [.text(id.rawValue)]) { !$0.bool(0) }.first ?? false
    }

    public func records(_ kinds: EntityID.Kind...) throws -> [EntityRecord] {
        try kinds.flatMap { kind in
            try db.query("SELECT record FROM entities WHERE kind = ? AND live = 1 ORDER BY id", [.text(kind.rawValue)]) {
                try Wire.decode(EntityRecord.self, from: $0.data(0))
            }
        }
    }

    public func settled(since: Date) throws -> [SettledChange] {
        try db.query("SELECT id, entity, field, outcome, device, at FROM settled WHERE at >= ? ORDER BY at DESC, id DESC", [SQLValue(since)]) {
            SettledChange(id: $0.int(0), entity: EntityID(rawValue: $0.string(1)), field: $0.optionalString(2),
                          outcome: .init(rawValue: $0.string(3)) ?? .bothKept, device: $0.string(4), at: $0.date(5))
        }
    }

    public var waitingEdits: Int {
        get throws { try db.query("SELECT COUNT(*) FROM outbox") { $0.int(0) }.first ?? 0 }
    }

    // MARK: Editing

    /// The entity as it is being edited. Setting a field to what it already
    /// holds does nothing, so importing the same contacts twice adds no edits.
    public struct Draft {
        let document: Document

        public subscript(_ key: String) -> FieldValue? {
            get { (try? document.get(obj: .ROOT, key: key)).flatMap { $0 }.flatMap { EntityStore.fieldValue($0, in: document) } }
            nonmutating set { try? set(key, to: newValue) }
        }

        public func set(_ key: String, to value: FieldValue?) throws {
            let current = try document.getAll(obj: .ROOT, key: key)
            guard let value else {
                if !current.isEmpty { try document.delete(obj: .ROOT, key: key) }
                return
            }
            if current.count == 1, let only = current.first, EntityStore.fieldValue(only, in: document) == value { return }
            switch value {
            case let .string(string): try document.put(obj: .ROOT, key: key, value: .String(string))
            case let .number(number): try document.put(obj: .ROOT, key: key, value: .F64(number))
            case let .bool(bool): try document.put(obj: .ROOT, key: key, value: .Boolean(bool))
            }
        }

        public func set(_ key: String, _ value: String?) throws { try set(key, to: value.map(FieldValue.string)) }
        public func set(_ key: String, _ value: Bool) throws { try set(key, to: .bool(value)) }
        public func set(_ key: String, _ value: Int?) throws { try set(key, to: value.map { .number(Double($0)) }) }
        public func set(_ key: String, _ value: Date?) throws { try set(key, to: value.map { .number($0.timeIntervalSince1970) }) }
        public func set(_ key: String, _ value: EntityID?) throws { try set(key, value?.rawValue) }

        /// Sets text that merges word by word instead of as one value.
        public func setText(_ key: String, _ value: String) throws {
            if case let .Object(object, .Text) = try document.get(obj: .ROOT, key: key) {
                if try document.text(obj: object) != value { try document.updateText(obj: object, value: value) }
            } else {
                let object = try document.putObject(obj: .ROOT, key: key, ty: .Text)
                try document.spliceText(obj: object, start: 0, delete: 0, value: value)
            }
        }
    }

    @discardableResult
    public func edit(_ id: EntityID, at now: Date = Date(), _ body: (Draft) throws -> Void) throws -> EntityRecord? {
        try db.transaction {
            guard try !isErased(id) else { throw DeletedError() }
            let document = try load(id) ?? Document()
            document.actor = ActorId(data: Data("\(device)/\(session)".utf8))!
            let before = document.heads()
            let tombstones = try tombstones(of: id)
            let draft = Draft(document: document)
            // Editing something this device already deleted is a deliberate
            // return, not a disagreement to ask about.
            if !before.isEmpty, tombstones.contains(where: { covers($0, before) }) {
                for tombstone in tombstones { try draft.set(Field.acknowledged(tombstone.id), true) }
            }
            try body(draft)
            document.commitWith(message: nil, timestamp: now)
            guard document.heads() != before else { return try record(id) }
            let changes = try document.encodeChangesSince(heads: before)
            try enqueue(EntityOperation(entity: id, changes: changes))
            return try save(id, document, tombstones: tombstones)
        }
    }

    public func delete(_ id: EntityID, at now: Date = Date()) throws {
        try db.transaction {
            guard let document = try load(id) else { return }
            let heads = document.heads()
            var tombstones = try tombstones(of: id)
            if tombstones.contains(where: { covers($0, heads) }) { return }
            let tombstone = Tombstone(id: UUID().uuidString.lowercased(), heads: heads.raw(), deletedAt: now, device: device)
            try insert(tombstone, entity: id, arrival: nil)
            try enqueue(EntityOperation(entity: id, tombstone: tombstone))
            tombstones.append(tombstone)
            try save(id, document, tombstones: tombstones)
        }
    }

    /// Settles a disputed deletion by keeping the entity.
    public func keep(_ id: EntityID) throws {
        guard let dispute = try record(id)?.dispute else { return }
        try edit(id) { draft in
            for tombstone in dispute.tombstones { try draft.set(Field.acknowledged(tombstone), true) }
        }
    }

    // MARK: Syncing

    /// Moves waiting edits out of the outbox, up to about `limit` bytes.
    func takeOutbox(limit: Int = 1_000_000, number: Int) throws -> [EntityOperation] {
        try db.transaction {
            var size = 0
            var last = 0
            var operations: [EntityOperation] = []
            for (seq, data) in try db.query("SELECT seq, operation FROM outbox ORDER BY seq LIMIT 5000", [], { ($0.int(0), $0.data(1)) }) {
                if size > 0, size + data.count > limit { break }
                size += data.count
                last = seq
                let operation = try Wire.decode(EntityOperation.self, from: data)
                if let tombstone = operation.tombstone {
                    try db.execute("UPDATE tombstones SET via = ?, number = ? WHERE id = ? AND number IS NULL", [.text(device), SQLValue(number), .text(tombstone.id)])
                }
                operations.append(operation)
            }
            try db.execute("DELETE FROM outbox WHERE seq <= ?", [SQLValue(last)])
            return operations
        }
    }

    func apply(_ operations: [EntityOperation], from sender: String, number: Int, at now: Date = Date()) throws {
        try db.transaction {
            for operation in operations where try !isErased(operation.entity) {
                let document = try load(operation.entity) ?? Document()
                let before = document.heads()
                let conflictsBefore = try Set(record(operation.entity)?.conflicts.keys ?? [:].keys)
                if let changes = operation.changes, !changes.isEmpty { try document.applyEncodedChanges(encoded: changes) }
                if let tombstone = operation.tombstone { try insert(tombstone, entity: operation.entity, arrival: .init(device: sender, number: number)) }
                let record = try save(operation.entity, document, tombstones: tombstones(of: operation.entity))

                // Both sides still being heads means neither edit knew the other.
                let after = document.heads()
                guard !before.isEmpty, before.isSubset(of: after), after != before, let record,
                      ![.link, .event].contains(operation.entity.kind) else { continue }
                let fresh = Set(record.conflicts.keys).subtracting(conflictsBefore).sorted()
                for field in fresh.isEmpty ? [nil] : fresh.map(Optional.some) {
                    try db.execute("INSERT INTO settled(entity, field, outcome, device, at) VALUES(?, ?, ?, ?, ?)", [
                        .text(operation.entity.rawValue), SQLValue(field),
                        .text((field == nil ? SettledChange.Outcome.bothKept : .oneShown).rawValue), .text(sender), SQLValue(now),
                    ])
                }
            }
        }
    }

    /// Puts every entity in the outbox in full. Merging something twice changes
    /// nothing, so this is safe however much the other devices already have.
    func enqueueEverything() throws {
        try db.transaction {
            try db.execute("DELETE FROM outbox")
            for (id, document) in try db.query("SELECT id, doc FROM entities ORDER BY id", [], { (EntityID(rawValue: $0.string(0)), $0.data(1)) }) {
                try enqueue(EntityOperation(entity: id, changes: document))
                for tombstone in try tombstones(of: id) { try enqueue(EntityOperation(entity: id, tombstone: tombstone)) }
            }
        }
    }

    /// The log entry a tombstone travelled in, needed to know when every device
    /// has seen it. Not always written by the device that did the deleting.
    struct Arrival: Codable, Sendable {
        var device: String
        var number: Int
    }

    struct Snapshot: Codable, Sendable {
        struct Entry: Codable, Sendable {
            var entity: EntityID
            var document: Data
            var tombstones: [Tombstone]
            var arrivals: [Arrival]
        }
        var entries: [Entry]
        /// The random names of entities that were erased. An older snapshot, or
        /// a device that was away, may still have them.
        var erased: [EntityID]?
    }

    func snapshot() throws -> Snapshot {
        try db.transaction {
            Snapshot(entries: try db.query("SELECT id, doc FROM entities ORDER BY id", [], { (EntityID(rawValue: $0.string(0)), $0.data(1)) }).map { id, document in
                let stones = try numberedTombstones(of: id)
                return .init(entity: id, document: document, tombstones: stones.map(\.0), arrivals: stones.map(\.1))
            }, erased: try db.query("SELECT entity FROM erased ORDER BY entity") { EntityID(rawValue: $0.string(0)) })
        }
    }

    func apply(_ snapshot: Snapshot) throws {
        try db.transaction {
            try eraseWhatOthersErased(snapshot)
            for entry in snapshot.entries where try !isErased(entry.entity) {
                let incoming = try Document(entry.document)
                let document: Document
                if let existing = try load(entry.entity) {
                    try existing.merge(other: incoming)
                    document = existing
                } else {
                    document = incoming
                }
                for (tombstone, arrival) in zip(entry.tombstones, entry.arrivals) {
                    try insert(tombstone, entity: entry.entity, arrival: arrival)
                }
                try save(entry.entity, document, tombstones: tombstones(of: entry.entity))
            }
        }
    }

    /// Erases what the device that wrote the snapshot had erased. Returns
    /// whether that was anything.
    @discardableResult
    func eraseWhatOthersErased(_ snapshot: Snapshot) throws -> Bool {
        try db.transaction {
            var changed = false
            for id in snapshot.erased ?? [] where try !isErased(id) {
                changed = try load(id) != nil || changed
                try erase(id)
            }
            return changed
        }
    }

    private func erase(_ id: EntityID) throws {
        if id.kind == .event { try onEvent(id, nil) }
        for (table, column) in [("entities", "id"), ("tombstones", "entity"), ("settled", "entity")] {
            try db.execute("DELETE FROM \(table) WHERE \(column) = ?", [.text(id.rawValue)])
        }
        // One with a name that isn't random, such as a phone number's link, may
        // be made again at any time.
        if UUID(uuidString: id.name) != nil { try db.execute("INSERT OR IGNORE INTO erased(entity) VALUES(?)", [.text(id.rawValue)]) }
    }

    private func isErased(_ id: EntityID) throws -> Bool {
        try !db.query("SELECT 1 FROM erased WHERE entity = ?", [.text(id.rawValue)]) { _ in true }.isEmpty
    }

    /// Forgets that tombstones came in logs of `device` after `number`, because
    /// those logs don't count. The next log that carries them does.
    func forgetArrivals(from device: String, after number: Int) throws {
        try db.execute("UPDATE tombstones SET via = NULL, number = NULL WHERE via = ? AND number > ?", [.text(device), SQLValue(number)])
    }

    /// Erases deleted entities for good once every device has seen the deletion.
    /// Returns how many were erased.
    @discardableResult
    func purge(seenEverywhere: (_ device: String, _ number: Int) -> Bool) throws -> Int {
        try db.transaction {
            let dead = try db.query("SELECT id FROM entities WHERE live = 0") { EntityID(rawValue: $0.string(0)) }
            var erased = 0
            for id in dead {
                let rows = try db.query("SELECT via, number FROM tombstones WHERE entity = ?", [.text(id.rawValue)]) {
                    ($0.string(0), $0.isNull(1) ? nil : $0.int(1))
                }
                guard rows.allSatisfy({ row in row.1.map { seenEverywhere(row.0, $0) } ?? false }) else { continue }
                try erase(id)
                erased += 1
            }
            return erased
        }
    }

    /// A digest of every live entity, for checking that two devices agree.
    func fingerprint() throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try db.query("SELECT id, doc, live FROM entities", []) { row in
            (row.string(0), try Document(row.data(1)).heads().raw().hex + (row.bool(2) ? " live" : " deleted"))
        })
    }

    // MARK: Internals

    private func enqueue(_ operation: EntityOperation) throws {
        try db.execute("INSERT INTO outbox(operation) VALUES(?)", [.blob(try Wire.encode(operation))])
    }

    private func load(_ id: EntityID) throws -> Document? {
        try db.query("SELECT doc FROM entities WHERE id = ?", [.text(id.rawValue)]) { try Document($0.data(0)) }.first
    }

    private func insert(_ tombstone: Tombstone, entity: EntityID, arrival: Arrival?) throws {
        try db.execute("""
        INSERT INTO tombstones(id, entity, heads, at, device, via, number) VALUES(?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET via = excluded.via, number = excluded.number WHERE number IS NULL
        """, [
            .text(tombstone.id), .text(entity.rawValue), .blob(tombstone.heads), SQLValue(tombstone.deletedAt), .text(tombstone.device),
            SQLValue(arrival?.device), SQLValue(arrival?.number),
        ])
    }

    private func tombstones(of id: EntityID) throws -> [Tombstone] {
        try db.query("SELECT id, heads, at, device FROM tombstones WHERE entity = ? ORDER BY id", [.text(id.rawValue)]) {
            Tombstone(id: $0.string(0), heads: $0.data(1), deletedAt: $0.date(2), device: $0.string(3))
        }
    }

    private func numberedTombstones(of id: EntityID) throws -> [(Tombstone, Arrival)] {
        try db.query("SELECT id, heads, at, device, via, number FROM tombstones WHERE entity = ? AND number IS NOT NULL ORDER BY id", [.text(id.rawValue)]) {
            (Tombstone(id: $0.string(0), heads: $0.data(1), deletedAt: $0.date(2), device: $0.string(3)), Arrival(device: $0.string(4), number: $0.int(5)))
        }
    }

    /// Edits arrive in an order where a tombstone never precedes the edits it
    /// names, so the entity is dead exactly when no head is outside that set.
    private func covers(_ tombstone: Tombstone, _ heads: Set<ChangeHash>) -> Bool {
        tombstone.heads.heads().map { heads.isSubset(of: $0) } ?? false
    }

    @discardableResult
    private func save(_ id: EntityID, _ document: Document, tombstones: [Tombstone]) throws -> EntityRecord? {
        let heads = document.heads()
        let live = !heads.isEmpty && !tombstones.contains { covers($0, heads) }
        let record = try project(id, document, tombstones: live ? tombstones : [])
        try db.execute("""
        INSERT INTO entities(id, kind, doc, record, live) VALUES(?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET doc = excluded.doc, record = excluded.record, live = excluded.live
        """, [.text(id.rawValue), .text(id.kind?.rawValue ?? ""), .blob(document.save()), .blob(try Wire.encode(record)), SQLValue(live)])
        if id.kind == .event { try onEvent(id, live ? record : nil) }
        return live ? record : nil
    }

    private func project(_ id: EntityID, _ document: Document, tombstones: [Tombstone]) throws -> EntityRecord {
        var record = EntityRecord(id: id, fields: [:], conflicts: [:], dispute: nil)
        for key in document.keys(obj: .ROOT) {
            guard let shown = try document.get(obj: .ROOT, key: key).flatMap({ Self.fieldValue($0, in: document) }) else { continue }
            record.fields[key] = shown
            let others = try Set(document.getAll(obj: .ROOT, key: key).compactMap { Self.fieldValue($0, in: document) })
            if others.count > 1 {
                let versions = try others.map { try version(of: key, value: $0, in: document) }
                record.conflicts[key] = versions.sorted {
                    ($0.value == shown ? 0 : 1, $1.changedAt, $0.device) < ($1.value == shown ? 0 : 1, $0.changedAt, $1.device)
                }
            }
        }
        let open = tombstones.filter { !record[flag: Field.acknowledged($0.id)] }
        if let latest = open.max(by: { ($0.deletedAt, $0.id) < ($1.deletedAt, $1.id) }) {
            let known = open.reduce(into: Set<ChangeHash>()) { $0.formUnion($1.heads.heads() ?? []) }
            let edit = document.heads().subtracting(known).compactMap { document.change(hash: $0) }.max { $0.timestamp < $1.timestamp }
            record.dispute = DeletionDispute(
                tombstones: open.map(\.id), deletedOn: latest.device, deletedAt: latest.deletedAt,
                editedOn: edit.map { Self.device(of: $0) } ?? "", editedAt: edit?.timestamp ?? latest.deletedAt
            )
        }
        return record
    }

    /// Finds which device gave a field this value, and when.
    private func version(of key: String, value: FieldValue, in document: Document) throws -> FieldVersion {
        for hash in document.getHistory().reversed() {
            guard let change = document.change(hash: hash),
                  try Self.fieldValue(document.getAt(obj: .ROOT, key: key, heads: [hash]), in: document) == value else { continue }
            let earlier = try change.deps.contains {
                try document.getAllAt(obj: .ROOT, key: key, heads: [$0]).contains { Self.fieldValue($0, in: document) == value }
            }
            if !earlier { return FieldVersion(value: value, device: Self.device(of: change), changedAt: change.timestamp) }
        }
        return FieldVersion(value: value, device: "", changedAt: .distantPast)
    }

    private static func device(of change: Change) -> String {
        // The description is the hex form of the bytes the actor was made from.
        // The device's ID comes first in those.
        let actor = Data(hex: change.actorId.description).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return String(actor.prefix { $0 != "/" })
    }

    private static func fieldValue(_ value: Value?, in document: Document) -> FieldValue? {
        switch value {
        case let .Scalar(.String(string)): .string(string)
        case let .Scalar(.F64(number)): .number(number)
        case let .Scalar(.Boolean(bool)): .bool(bool)
        case let .Object(object, .Text): (try? document.text(obj: object)).map(FieldValue.string)
        default: nil
        }
    }
}
