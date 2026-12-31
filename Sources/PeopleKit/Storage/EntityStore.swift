import Automerge
import Foundation
import SyncKit

/// Something that edits an entity: what to set, in order.
struct EntityEdit: Codable, Sendable {
    enum Step: Codable, Sendable, Equatable {
        case set(String, FieldValue?)
        /// Text that merges word by word: what it was, and what it is now.
        case text(String, was: String, now: String)

        var key: String { switch self { case let .set(key, _), let .text(key, _, _): key } }
    }

    var steps: [Step] = []
    var deletes = false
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

/// The entity was deleted. One with a random name can't come back.
public struct DeletedError: Error, CustomStringConvertible {
    public let description = "This was deleted."
}

/// Everything the person can edit, as this device shows it.
///
/// SyncKit holds the entities themselves and merges them (``EntitySync``). This
/// has a record of each, for reading, and the edits that SyncKit doesn't have
/// yet. An edit shows at once and is safe when it's made: both go into the
/// database together. The records can always be worked out again.
public final class EntityStore: Sendable {
    let db: Database

    /// Told about every event that changes, whichever device changed it, and
    /// about nil when it is deleted.
    private let onEvent: @Sendable (EntityID, EntityRecord?) throws -> Void

    init(db: Database, onEvent: @escaping @Sendable (EntityID, EntityRecord?) throws -> Void = { _, _ in }) throws {
        self.db = db
        self.onEvent = onEvent
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS records(id TEXT PRIMARY KEY, synced TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, record BLOB NOT NULL, heads BLOB NOT NULL, live INTEGER NOT NULL);
        CREATE INDEX IF NOT EXISTS records_kind ON records(kind, live);
        CREATE TABLE IF NOT EXISTS edits(seq INTEGER PRIMARY KEY AUTOINCREMENT, entity TEXT NOT NULL, edit BLOB);
        CREATE INDEX IF NOT EXISTS edits_entity ON edits(entity);
        CREATE TABLE IF NOT EXISTS batch(id INTEGER PRIMARY KEY, number INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS settled(id INTEGER PRIMARY KEY, entity TEXT NOT NULL, field TEXT, outcome TEXT NOT NULL, device TEXT NOT NULL, at REAL NOT NULL);
        """)
        try moveOldEntities()
    }

    /// Earlier versions kept the documents here and synced them on their own.
    /// Makes everything they show again as new edits.
    private func moveOldEntities() throws {
        guard try !db.columns(of: "entities").isEmpty else { return }
        try db.transaction {
            try makeAgain(db.query("SELECT record FROM entities WHERE live = 1 ORDER BY id", [], { try Wire.decode(EntityRecord.self, from: $0.data(0)) }))
            for table in ["entities", "tombstones", "outbox", "erased", "settled"] { try db.execute("DROP TABLE IF EXISTS \(table)") }
            try db.executeScript("CREATE TABLE settled(id INTEGER PRIMARY KEY, entity TEXT NOT NULL, field TEXT, outcome TEXT NOT NULL, device TEXT NOT NULL, at REAL NOT NULL)")
        }
    }

    /// Makes everything that shows here again as new edits, for when SyncKit's
    /// copy is gone. Edits that it never had are part of that. Where devices
    /// disagreed, what shows here counts.
    func makeAllAgain() throws {
        try db.transaction {
            // Which Mac imports is up to the devices that sync from now on.
            let shown = try db.query("SELECT record FROM records WHERE live = 1 ORDER BY id", [], { try Wire.decode(EntityRecord.self, from: $0.data(0)) }).filter { $0.id != .importer }
            for table in ["edits", "batch"] { try db.execute("DELETE FROM \(table)") }
            try db.execute("DELETE FROM records WHERE live = 1")
            try makeAgain(shown)
        }
    }

    private func makeAgain(_ records: [EntityRecord]) throws {
        for record in records {
            try edit(record.id) { draft in
                // What SyncKit called a picture means nothing to a new copy (``PhotoStore/pickAgain(_:)``).
                for (key, value) in record.fields.sorted(by: { $0.key < $1.key }) where key != Field.keptAfter && !key.hasPrefix("acknowledged.") && !key.hasPrefix(Field.blob) {
                    if Field.mergesWords.contains(key), let text = value.string { draft.setText(key, text) } else { draft.set(key, to: value) }
                }
            }
        }
    }

    // MARK: Reading

    public func record(_ id: EntityID) throws -> EntityRecord? {
        try db.query("SELECT record FROM records WHERE id = ? AND live = 1", [.text(id.rawValue)]) {
            try Wire.decode(EntityRecord.self, from: $0.data(0))
        }.first
    }

    func isDeleted(_ id: EntityID) throws -> Bool {
        try db.query("SELECT live FROM records WHERE id = ?", [.text(id.rawValue)]) { !$0.bool(0) }.first ?? false
    }

    public func records(_ kinds: EntityID.Kind...) throws -> [EntityRecord] {
        try kinds.flatMap { kind in
            try db.query("SELECT record FROM records WHERE kind = ? AND live = 1 ORDER BY id", [.text(kind.rawValue)]) {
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

    /// Edits that no other device can have yet.
    public var waitingEdits: Int {
        get throws { try db.query("SELECT COUNT(*) FROM edits") { $0.int(0) }.first ?? 0 }
    }

    // MARK: Editing

    /// The entity as it is being edited. Setting a field to what it already
    /// holds does nothing, so importing the same contacts twice adds no edits.
    public final class Draft {
        fileprivate(set) var record: EntityRecord
        fileprivate var steps: [EntityEdit.Step] = []

        fileprivate init(_ record: EntityRecord) { self.record = record }

        public subscript(_ key: String) -> FieldValue? {
            get { record.fields[key] }
            set { set(key, to: newValue) }
        }

        public func set(_ key: String, to value: FieldValue?) {
            // Setting a field that two devices changed settles it, also to
            // the value it shows.
            guard record.fields[key] != value || record.conflicts[key] != nil else { return }
            steps.append(.set(key, value))
            record.apply(steps[steps.count - 1])
        }

        /// Takes a field out, also when it isn't here: SyncKit may be setting
        /// it right now.
        func remove(_ key: String) {
            steps.append(.set(key, nil))
            record.apply(steps[steps.count - 1])
        }

        public func set(_ key: String, _ value: String?) { set(key, to: value.map(FieldValue.string)) }
        public func set(_ key: String, _ value: Bool) { set(key, to: .bool(value)) }
        public func set(_ key: String, _ value: Int?) { set(key, to: value.map { .number(Double($0)) }) }
        public func set(_ key: String, _ value: Date?) { set(key, to: value.map { .number($0.timeIntervalSince1970) }) }
        public func set(_ key: String, _ value: EntityID?) { set(key, value?.rawValue) }

        /// Sets text that merges word by word instead of as one value.
        public func setText(_ key: String, _ value: String) {
            guard record.fields[key]?.string != value else { return }
            steps.append(.text(key, was: record.fields[key]?.string ?? "", now: value))
            record.apply(steps[steps.count - 1])
        }
    }

    @discardableResult
    public func edit(_ id: EntityID, _ body: (Draft) throws -> Void) throws -> EntityRecord? {
        try db.transaction {
            let known = try record(id)
            guard try known != nil || !(id.synced.isRandom && isDeleted(id)) else { throw DeletedError() }
            let draft = Draft(known ?? EntityRecord(id: id, fields: [:], conflicts: [:], dispute: nil))
            try body(draft)
            guard !draft.steps.isEmpty else { return known }
            try enqueue(EntityEdit(steps: draft.steps), for: id)
            try save(draft.record)
            return draft.record
        }
    }

    public func delete(_ id: EntityID) throws {
        try db.transaction {
            guard try record(id) != nil else { return }
            try enqueue(EntityEdit(deletes: true), for: id)
            try saveDeleted(id)
        }
    }

    /// Settles a disputed deletion by keeping the entity.
    public func keep(_ id: EntityID) throws {
        guard let dispute = try record(id)?.dispute else { return }
        try edit(id) { $0.set(Field.keptAfter, dispute.deletedAt) }
    }

    /// Brings back what was deleted, from the record it had. One with a random
    /// name gets a new one, because other devices may have erased the old one,
    /// and what pointed to it points to the copy.
    @discardableResult
    public func restore(_ record: EntityRecord) throws -> EntityID {
        try db.transaction {
            guard try self.record(record.id) == nil else { return record.id }
            let id = record.id.synced.isRandom ? record.id.kind.map(EntityID.new) ?? record.id : record.id
            try edit(id) { draft in
                for (key, value) in record.fields.sorted(by: { $0.key < $1.key }) where key != Field.keptAfter {
                    if Field.mergesWords.contains(key), let text = value.string { draft.setText(key, text) } else { draft.set(key, to: value) }
                }
            }
            guard id != record.id, id.kind == .person else { return id }
            for other in try records(.link, .note, .reminder, .relationship, .outreach, .person, .distinct) {
                let fields = other.fields.filter { $0.value.string == record.id.rawValue }.keys
                if !fields.isEmpty { try edit(other.id) { draft in for field in fields { draft.set(field, id) } } }
                if let isThere = other.fields[Field.also(record.id)] {
                    try edit(other.id) { draft in
                        draft.set(Field.also(record.id), to: nil)
                        draft.set(Field.also(id), to: isThere)
                    }
                }
            }
            return id
        }
    }

    // MARK: Passing edits on

    /// Edits to make in one go: these, and then the deletions.
    struct Batch {
        /// The last edit in it.
        var number = 0
        var edits: [(id: EntityID, steps: [EntityEdit.Step])] = []
        var deletions: [EntityID] = []
    }

    /// The next edits that SyncKit doesn't have, or nil. It's the same batch
    /// until ``handedOver(through:_:)``, also after the app was stopped, and
    /// has one step for each field: SyncKit may have it already, and making the
    /// same steps again changes nothing then.
    func nextBatch(limit: Int = 500) throws -> Batch? {
        try db.transaction {
            let started = try db.query("SELECT number FROM batch") { $0.int(0) }.first
            let rows = try db.query("SELECT seq, entity, edit FROM edits WHERE edit IS NOT NULL AND seq <= ? ORDER BY seq LIMIT ?", [SQLValue(started ?? .max), SQLValue(limit)]) {
                (number: $0.int(0), id: EntityID(rawValue: $0.string(1)), edit: try Wire.decode(EntityEdit.self, from: $0.data(2)))
            }
            guard !rows.isEmpty else { return nil }
            var batch = Batch(), places: [EntityID: Int] = [:]
            for row in rows {
                if row.edit.deletes { batch.deletions.append(row.id) } else {
                    // Deletions come last, so an edit after one has to wait.
                    guard batch.deletions.isEmpty else { break }
                    let place = places[row.id] ?? batch.edits.count
                    if place == batch.edits.count { batch.edits.append((row.id, [])) }
                    places[row.id] = place
                    for step in row.edit.steps { batch.edits[place].steps.add(step) }
                }
                batch.number = row.number
            }
            try db.execute("INSERT OR REPLACE INTO batch(id, number) VALUES(1, ?)", [SQLValue(batch.number)])
            return batch
        }
    }

    /// Notes that SyncKit has the edits up to a number, and shows what it made
    /// of them. They still count as waiting until ``sent(through:)``.
    func handedOver(through number: Int, _ entities: [SyncedEntity]) throws {
        try db.transaction {
            try db.execute("UPDATE edits SET edit = NULL WHERE seq <= ?", [SQLValue(number)])
            try db.execute("DELETE FROM batch")
            for entity in entities { try show(entity) }
        }
    }

    /// The number of the last edit that SyncKit has.
    var lastHandedOver: Int { get throws { try db.query("SELECT MAX(seq) FROM edits WHERE edit IS NULL") { $0.int(0) }.first ?? 0 } }

    func sent(through number: Int) throws { try db.execute("DELETE FROM edits WHERE seq <= ? AND edit IS NULL", [SQLValue(number)]) }

    /// Shows what other devices changed.
    func receive(_ entities: [SyncedEntity], at now: Date = Date()) throws {
        try db.transaction {
            for entity in entities {
                let known = try db.query("SELECT id, record, heads, live FROM records WHERE synced = ?", [.text(entity.id.description)]) {
                    (conflicts: try Set(Wire.decode(EntityRecord.self, from: $0.data(1)).conflicts.keys), heads: $0.data(2).heads(), isLive: $0.bool(3))
                }.first
                try show(entity)
                // Both sides still being heads means neither edit knew the other.
                guard let known, known.isLive, let before = known.heads, !before.isEmpty, let content = entity.content, let after = content.heads.heads(),
                      before.isSubset(of: after), before != after, let kind = content.record.id.kind, ![.link, .event].contains(kind) else { continue }
                let fresh = Set(content.record.conflicts.keys).subtracting(known.conflicts).sorted()
                for field in fresh.isEmpty ? [nil] : fresh.map(Optional.some) {
                    try db.execute("INSERT INTO settled(entity, field, outcome, device, at) VALUES(?, ?, ?, ?, ?)", [
                        .text(content.record.id.rawValue), SQLValue(field),
                        .text((field == nil ? SettledChange.Outcome.bothKept : .oneShown).rawValue), .text(content.lastEditor ?? ""), SQLValue(now),
                    ])
                }
            }
        }
    }

    /// Puts an entity as SyncKit has it into the records, with the edits that
    /// SyncKit doesn't have yet on top.
    private func show(_ entity: SyncedEntity) throws {
        let known = try db.query("SELECT id FROM records WHERE synced = ?", [.text(entity.id.description)]) { EntityID(rawValue: $0.string(0)) }.first
        guard let id = entity.content?.record.id ?? known else { return }
        var record = entity.content?.record
        for edit in try db.query("SELECT edit FROM edits WHERE entity = ? AND edit IS NOT NULL ORDER BY seq", [.text(id.rawValue)], { try Wire.decode(EntityEdit.self, from: $0.data(0)) }) {
            if edit.deletes { record = nil; continue }
            // Deleted elsewhere meanwhile: this edit is dropped when its turn comes.
            if record == nil, id.synced.isRandom, known != nil { continue }
            var edited = record ?? EntityRecord(id: id, fields: [:], conflicts: [:], dispute: nil)
            for step in edit.steps { edited.apply(step) }
            record = edited
        }
        if let record { try save(record, heads: entity.content?.heads) } else { try saveDeleted(id) }
    }

    // MARK: Internals

    private func enqueue(_ edit: EntityEdit, for id: EntityID) throws {
        try db.execute("INSERT INTO edits(entity, edit) VALUES(?, ?)", [.text(id.rawValue), .blob(try Wire.encode(edit))])
    }

    private func save(_ record: EntityRecord, heads: Data? = nil) throws {
        try db.execute("""
        INSERT INTO records(id, synced, kind, record, heads, live) VALUES(?1, ?2, ?3, ?4, IFNULL(?5, X''), 1)
        ON CONFLICT(id) DO UPDATE SET record = ?4, heads = IFNULL(?5, heads), live = 1
        """, [.text(record.id.rawValue), .text(record.id.synced.description), .text(record.id.kind?.rawValue ?? ""), .blob(try Wire.encode(record)), SQLValue(heads)])
        if record.id.kind == .event { try onEvent(record.id, record) }
    }

    /// Keeps that it was there, but nothing of what it held.
    private func saveDeleted(_ id: EntityID) throws {
        let empty = EntityRecord(id: id, fields: [:], conflicts: [:], dispute: nil)
        try db.execute("""
        INSERT INTO records(id, synced, kind, record, heads, live) VALUES(?1, ?2, ?3, ?4, X'', 0)
        ON CONFLICT(id) DO UPDATE SET record = ?4, heads = X'', live = 0
        """, [.text(id.rawValue), .text(id.synced.description), .text(id.kind?.rawValue ?? ""), .blob(try Wire.encode(empty))])
        try db.execute("DELETE FROM settled WHERE entity = ?", [.text(id.rawValue)])
        if id.kind == .event { try onEvent(id, nil) }
    }
}

extension [EntityEdit.Step] {
    /// Adds a step in place of an earlier one for the same field.
    fileprivate mutating func add(_ step: EntityEdit.Step) {
        guard let place = firstIndex(where: { $0.key == step.key }) else { return append(step) }
        if case let .text(_, was, _) = self[place], case let .text(key, _, now) = step { self[place] = .text(key, was: was, now: now) } else { self[place] = step }
    }
}

extension EntityRecord {
    fileprivate mutating func apply(_ step: EntityEdit.Step) {
        switch step {
        case let .set(key, value):
            fields[key] = value
            conflicts[key] = nil
            if key == Field.keptAfter, let kept = value?.number, let dispute, dispute.deletedAt.timeIntervalSince1970 <= kept { self.dispute = nil }
        case let .text(key, _, now):
            fields[key] = .string(now)
            conflicts[key] = nil
        }
    }
}
