import Foundation

public enum Channel: String, Codable, Sendable, CaseIterable {
    case message, email, signal, linkedin, phone, facetime, facetimeAudio, signalCall, meeting, inPerson
}

/// One message, call, meeting or email that was imported from somewhere else.
public struct HistoryItem: Sendable, Equatable, Identifiable {
    public enum Direction: String, Codable, Sendable { case incoming, outgoing, none }

    /// Made from the source and the source's own identifier, so that importing
    /// the same thing twice, on any Mac, gives the same item.
    public var id: String
    public var channel: Channel
    public var direction: Direction
    public var date: Date
    public var participants: [Identity]
    /// Set for group chats and large meetings, which don't count as contact.
    public var group: String?
    public var title: String?
    public var text: String?
    public var duration: TimeInterval?
    /// A call nobody picked up.
    public var missed: Bool
    /// What the calendar calls an event, which every repeat of it shares.
    public var series: String?
    /// Nil for something that happens once.
    public var recurrence: Recurrence?

    public init(id: String, channel: Channel, direction: Direction, date: Date, participants: [Identity], group: String? = nil,
                title: String? = nil, text: String? = nil, duration: TimeInterval? = nil, missed: Bool = false, series: String? = nil, recurrence: Recurrence? = nil) {
        self.id = id
        self.channel = channel
        self.direction = direction
        self.date = date
        self.participants = participants
        self.group = group
        self.title = title
        self.text = text
        self.duration = duration
        self.missed = missed
        self.series = series
        self.recurrence = recurrence
    }

    /// More people than this makes a meeting an event, not contact with each of them.
    public static let largeMeeting = 6

    /// Whether this is contact with one person, in either direction.
    public var isDirect: Bool { group == nil && !missed }

    /// All that an email says, on a line each.
    var subjectAndText: String? {
        let parts = [title, text].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

// Packs hold hundreds of thousands of these, so the names are short.
extension HistoryItem: Codable {
    enum CodingKeys: String, CodingKey {
        case id = "i", channel = "c", direction = "d", date = "t", participants = "p", group = "g", title = "n", text = "x", duration = "l", missed = "m", series = "s", recurrence = "r"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        channel = try values.decode(Channel.self, forKey: .channel)
        direction = try values.decode(Direction.self, forKey: .direction)
        date = Date(timeIntervalSince1970: try values.decode(Double.self, forKey: .date))
        participants = try values.decode([Identity].self, forKey: .participants)
        group = try values.decodeIfPresent(String.self, forKey: .group)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        text = try values.decodeIfPresent(String.self, forKey: .text)
        duration = try values.decodeIfPresent(Double.self, forKey: .duration)
        missed = try values.decodeIfPresent(Bool.self, forKey: .missed) ?? false
        series = try values.decodeIfPresent(String.self, forKey: .series)
        recurrence = try values.decodeIfPresent(String.self, forKey: .recurrence).map { Recurrence(rawValue: $0) ?? .other }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(channel, forKey: .channel)
        try values.encode(direction, forKey: .direction)
        try values.encode(date.timeIntervalSince1970, forKey: .date)
        try values.encode(participants, forKey: .participants)
        try values.encodeIfPresent(group, forKey: .group)
        try values.encodeIfPresent(title, forKey: .title)
        try values.encodeIfPresent(text, forKey: .text)
        try values.encodeIfPresent(duration, forKey: .duration)
        if missed { try values.encode(true, forKey: .missed) }
        try values.encodeIfPresent(series, forKey: .series)
        try values.encodeIfPresent(recurrence, forKey: .recurrence)
    }
}

public struct SearchHit: Sendable, Identifiable, Equatable {
    public let item: HistoryItem
    public var id: String { item.id }
}

/// Everything imported. Only one Mac writes it, so it never conflicts, and
/// every device keeps its own search index over it.
public final class HistoryStore: Sendable {
    let db: Database

    init(db: Database) throws {
        self.db = db
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS items(
            row INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, channel TEXT NOT NULL, direction TEXT NOT NULL, at REAL NOT NULL,
            participants TEXT NOT NULL, grp TEXT, title TEXT, text TEXT, duration REAL, missed INTEGER NOT NULL, pack TEXT, series TEXT, recurrence TEXT);
        CREATE INDEX IF NOT EXISTS items_pack ON items(pack);
        CREATE INDEX IF NOT EXISTS items_at ON items(at);
        CREATE TABLE IF NOT EXISTS participants(
            identity TEXT NOT NULL, direct INTEGER NOT NULL, at REAL NOT NULL, item INTEGER NOT NULL,
            PRIMARY KEY(identity, direct, at, item)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS participants_item ON participants(item);
        CREATE TABLE IF NOT EXISTS names(identity TEXT PRIMARY KEY, name TEXT NOT NULL);
        CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(title, text, content='items', content_rowid='row', tokenize='unicode61 remove_diacritics 2');
        CREATE TRIGGER IF NOT EXISTS items_insert AFTER INSERT ON items BEGIN
            INSERT INTO search(rowid, title, text) VALUES(new.row, new.title, new.text);
        END;
        CREATE TRIGGER IF NOT EXISTS items_delete AFTER DELETE ON items BEGIN
            INSERT INTO search(search, rowid, title, text) VALUES('delete', old.row, old.title, old.text);
            DELETE FROM participants WHERE item = old.row;
        END;
        CREATE TRIGGER IF NOT EXISTS items_update AFTER UPDATE OF title, text ON items BEGIN
            INSERT INTO search(search, rowid, title, text) VALUES('delete', old.row, old.title, old.text);
            INSERT INTO search(rowid, title, text) VALUES(new.row, new.title, new.text);
        END;
        CREATE TABLE IF NOT EXISTS history_packs(
            name TEXT PRIMARY KEY, month TEXT NOT NULL, reference TEXT, bytes INTEGER NOT NULL, loaded INTEGER NOT NULL, listed INTEGER NOT NULL, stale INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS days_events(id TEXT PRIMARY KEY) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS answers(event TEXT NOT NULL, identity TEXT NOT NULL, there INTEGER NOT NULL, PRIMARY KEY(event, identity)) WITHOUT ROWID;
        """)
        // Added after the first version.
        let known = try db.columns(of: "items")
        for column in ["series", "recurrence"] where !known.contains(column) { try db.executeScript("ALTER TABLE items ADD COLUMN \(column) TEXT") }
        try db.executeScript("CREATE INDEX IF NOT EXISTS items_series ON items(series) WHERE series IS NOT NULL")
        // Before SyncKit, the app's own sync kept packs.
        guard try !db.columns(of: "packs").isEmpty else { return }
        try db.transaction { try db.executeScript("UPDATE items SET pack = NULL; DROP TABLE packs; DROP TABLE IF EXISTS uploads;") }
    }

    // MARK: Writing

    /// Adds or updates items. Returns how many were new or changed.
    @discardableResult
    public func save(_ items: [HistoryItem], pack: String? = nil) throws -> Int {
        try db.transaction {
            var changed = 0
            for item in items {
                let existing = try db.query("SELECT row, \(Self.columns), pack FROM items WHERE id = ?", [.text(item.id)]) {
                    (row: $0.int(0), item: Self.item($0, from: 1), pack: $0.optionalString(13))
                }.first
                if let existing {
                    if existing.item == item {
                        if let pack, existing.pack != pack {
                            try db.execute("UPDATE items SET pack = ? WHERE row = ?", [.text(pack), SQLValue(existing.row)])
                        }
                        continue
                    }
                    try db.execute("DELETE FROM items WHERE row = ?", [SQLValue(existing.row)])
                    // The pack that held the old version has to be written again.
                    if pack == nil, let old = existing.pack { try markPackStale(old) }
                }
                try insert(item, pack: pack)
                changed += 1
            }
            return changed
        }
    }

    public func delete(_ ids: some Sequence<String>) throws {
        try db.transaction {
            for id in ids {
                let pack = try db.query("SELECT pack FROM items WHERE id = ?", [.text(id)]) { $0.optionalString(0) }.first
                guard let pack else { continue }
                if let pack { try markPackStale(pack) }
                try db.execute("DELETE FROM items WHERE id = ?", [.text(id)])
            }
        }
    }

    /// Removes one-to-one history with an identity, or a whole group chat.
    public func deleteAll(with identity: Identity) throws {
        try delete(try db.query("SELECT i.id FROM participants p JOIN items i ON i.row = p.item WHERE p.identity = ? AND i.grp IS NULL", [.text(identity.key)]) { $0.string(0) })
    }

    /// Empties it, as before anything was imported.
    func deleteAll() throws {
        try db.transaction { try db.executeScript("DELETE FROM items; DELETE FROM names; DELETE FROM history_packs; DELETE FROM days_events;") }
    }

    /// Forgets which packs the items are in, for when SyncKit's copy is gone.
    func forgetPacks() throws {
        try db.transaction { try db.executeScript("UPDATE items SET pack = NULL WHERE pack IS NOT NULL; DELETE FROM history_packs;") }
    }

    public func deleteAll(inGroup group: String) throws {
        try delete(try db.query("SELECT id FROM items WHERE grp = ?", [.text(group)]) { $0.string(0) })
    }

    /// Moves history and the name from one identity to another, for when a
    /// source tells whose number belongs to an account.
    func replace(_ old: Identity, with new: Identity) throws {
        try db.transaction {
            let items = try db.query("SELECT \(Self.columns) FROM items WHERE row IN (SELECT item FROM participants WHERE identity = ?)", [.text(old.key)]) { Self.item($0) }
            try save(items.map { item in
                var item = item
                item.participants = item.participants.map { $0 == old ? new : $0 }
                return item
            })
            try db.execute("DELETE FROM names WHERE identity = ?", [.text(old.key)])
        }
    }

    /// Names that a source gave to an address, such as a meeting invitation's.
    /// Old ones shouldn't replace what is known.
    public func saveNames(_ names: [Identity: String], replacing: Bool = true) throws {
        try db.transaction {
            for (identity, name) in names where !name.isEmpty && name.lowercased() != identity.value {
                try db.execute("INSERT INTO names(identity, name) VALUES(?, ?) ON CONFLICT(identity) DO \(replacing ? "UPDATE SET name = excluded.name" : "NOTHING")", [.text(identity.key), .text(name)])
            }
        }
    }

    /// Takes over the names that the Mac that imports has.
    func replaceNames(with names: [Identity: String]) throws {
        try db.transaction {
            try db.execute("DELETE FROM names")
            for (identity, name) in names { try db.execute("INSERT INTO names(identity, name) VALUES(?, ?)", [.text(identity.key), .text(name)]) }
        }
    }

    public func deleteNames(of kind: Identity.Kind) throws {
        try db.execute("DELETE FROM names WHERE identity LIKE ?", [.text("\(kind.rawValue):%")])
    }

    private func insert(_ item: HistoryItem, pack: String?) throws {
        try db.execute("INSERT INTO items(id, channel, direction, at, participants, grp, title, text, duration, missed, pack, series, recurrence) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", [
            .text(item.id), .text(item.channel.rawValue), .text(item.direction.rawValue), SQLValue(item.date),
            .text(item.participants.map(\.key).joined(separator: "\n")), SQLValue(item.group), SQLValue(item.title), SQLValue(item.text),
            SQLValue(item.duration), SQLValue(item.missed), SQLValue(pack), SQLValue(item.series), SQLValue(item.recurrence?.rawValue),
        ])
        try index(item, row: db.lastInsertedID)
    }

    /// Files an item under everyone it is with.
    private func index(_ item: HistoryItem, row: Int) throws {
        let guests: (all: [Identity], added: Set<Identity>) = item.channel == .meeting ? try item.guests(item.answerKeys.compactMap(answer).first ?? [:]) : (item.participants, [])
        for identity in Set(guests.all) {
            try db.execute("INSERT OR IGNORE INTO participants(identity, direct, at, item) VALUES(?, ?, ?, ?)", [
                .text(identity.key), SQLValue(item.isDirect || guests.added.contains(identity)), SQLValue(item.date), SQLValue(row),
            ])
        }
    }

    /// Nil if there is none. Every answer has a row without an identity, so that
    /// one that changes nothing is there too.
    private func answer(_ event: String) throws -> [Identity: Bool]? {
        let rows = Dictionary(uniqueKeysWithValues: try db.query("SELECT identity, there FROM answers WHERE event = ?", [.text(event)]) { (Identity(key: $0.string(0)), $0.bool(1)) })
        return rows.isEmpty ? nil : rows.filter { !$0.key.key.isEmpty }
    }

    /// Notes who is at an event, or a series, and files it under them. It may
    /// be here before the event itself.
    func setAnswer(_ changes: [Identity: Bool]?, for event: String) throws {
        try db.transaction {
            guard try answer(event) != changes else { return }
            try db.execute("DELETE FROM answers WHERE event = ?", [.text(event)])
            for (identity, isThere) in changes?.merging([Identity(key: ""): false], uniquingKeysWith: { $1 }) ?? [:] {
                try db.execute("INSERT INTO answers(event, identity, there) VALUES(?, ?, ?)", [.text(event), .text(identity.key), SQLValue(isThere)])
            }
            for (row, item) in try db.query("SELECT row, \(Self.columns) FROM items WHERE (id = ? OR series = ?) AND channel = 'meeting'", [.text(event), .text(event)], { ($0.int(0), Self.item($0, from: 1)) }) {
                try db.execute("DELETE FROM participants WHERE item = ?", [SQLValue(row)])
                try index(item, row: row)
            }
        }
    }

    /// The Mac that imports then writes its other items to a new one.
    private func markPackStale(_ pack: String) throws {
        try db.execute("UPDATE history_packs SET stale = 1 WHERE name = ?", [.text(pack)])
    }

    // MARK: Reading

    static let columns = "id, channel, direction, at, participants, grp, title, text, duration, missed, series, recurrence"

    static func item(_ row: Row, from start: Int32 = 0) -> HistoryItem {
        HistoryItem(
            id: row.string(start), channel: Channel(rawValue: row.string(start + 1)) ?? .message,
            direction: .init(rawValue: row.string(start + 2)) ?? .none, date: row.date(start + 3),
            participants: row.string(start + 4).split(separator: "\n").map { Identity(key: String($0)) },
            group: row.optionalString(start + 5), title: row.optionalString(start + 6), text: row.optionalString(start + 7),
            duration: row.optionalDouble(start + 8), missed: row.bool(start + 9),
            series: row.optionalString(start + 10), recurrence: row.optionalString(start + 11).map { Recurrence(rawValue: $0) ?? .other }
        )
    }

    public var count: Int { get throws { try db.query("SELECT COUNT(*) FROM items") { $0.int(0) }.first ?? 0 } }

    public func item(_ id: String) throws -> HistoryItem? {
        try db.query("SELECT \(Self.columns) FROM items WHERE id = ?", [.text(id)]) { Self.item($0) }.first
    }

    func contains(_ id: String) throws -> Bool { try !db.query("SELECT 1 FROM items WHERE id = ?", [.text(id)]) { $0.int(0) }.isEmpty }

    /// How much there is from each kind of source.
    public func counts() throws -> [Channel: Int] {
        let rows = try db.query("SELECT channel, COUNT(*) FROM items GROUP BY channel") { (Channel(rawValue: $0.string(0)), $0.int(1)) }
        return Dictionary(uniqueKeysWithValues: rows.compactMap { channel, count in channel.map { ($0, count) } })
    }

    public func names() throws -> [Identity: String] {
        Dictionary(uniqueKeysWithValues: try db.query("SELECT identity, name FROM names") { (Identity(key: $0.string(0)), $0.string(1)) })
    }

    /// The latest one-to-one contact with every identity. Meetings that are
    /// still to come don't count.
    public func latestDirect(until now: Date = Date()) throws -> [Identity: HistoryItem] {
        let rows = try db.query("""
        SELECT latest.identity, \(Self.columns.split(separator: ", ").map { "i.\($0)" }.joined(separator: ", "))
        FROM (SELECT identity, MAX(at) AS at, item FROM participants WHERE direct = 1 AND at <= ? GROUP BY identity) latest
        JOIN items i ON i.row = latest.item
        """, [SQLValue(now)]) { (Identity(key: $0.string(0)), Self.item($0, from: 1)) }
        return Dictionary(uniqueKeysWithValues: rows)
    }

    /// When each identity was last in touch one-to-one, by channel.
    public func lastUsed(until now: Date = Date()) throws -> [Identity: [Channel: Date]] {
        var result: [Identity: [Channel: Date]] = [:]
        for (identity, channel, date) in try db.query("""
        SELECT p.identity, i.channel, MAX(p.at) FROM participants p JOIN items i ON i.row = p.item
        WHERE p.direct = 1 AND p.at <= ? GROUP BY p.identity, i.channel
        """, [SQLValue(now)], { (Identity(key: $0.string(0)), Channel(rawValue: $0.string(1)), $0.date(2)) }) {
            if let channel { result[identity, default: [:]][channel] = date }
        }
        return result
    }

    /// Addresses and LinkedIn profiles that you wrote to and that wrote to you.
    func answered() throws -> Set<Identity> {
        Set(try db.query("""
        SELECT p.identity FROM items i JOIN participants p ON p.item = i.row
        WHERE i.channel IN ('email', 'linkedin') AND p.direct = 1 GROUP BY p.identity HAVING COUNT(DISTINCT i.direction) > 1
        """) { Identity(key: $0.string(0)) })
    }

    /// History with any of these identities, newest first.
    public func items(with identities: [Identity], channels: Set<Channel>? = nil, directOnly: Bool = false, before: Date? = nil, since: Date? = nil,
                      limit: Int = 200) throws -> [HistoryItem] {
        guard !identities.isEmpty else { return [] }
        let known = Self.isIn("channel", channels)
        return try db.query("""
        SELECT \(Self.columns) FROM items WHERE row IN (
            SELECT p.item FROM participants p \(channels == nil ? "" : "JOIN items i ON i.row = p.item")
            WHERE p.identity IN (\(Self.marks(identities.count))) AND p.direct >= ? AND p.at < ? AND p.at >= ?\(channels == nil ? "" : " AND i.\(known.sql)")
            ORDER BY p.at DESC LIMIT ?)
        ORDER BY at DESC, id
        """, identities.map { .text($0.key) } + [SQLValue(directOnly), SQLValue(before ?? .distantFuture), SQLValue(since ?? .distantPast)] + known.values + [SQLValue(limit)]) {
            Self.item($0)
        }
    }

    /// One-to-one history with everyone, newest first, and the large meetings
    /// someone was added to.
    func directItems(channels: Set<Channel>, until end: Date, limit: Int) throws -> [HistoryItem] {
        let known = Self.isIn("channel", channels)
        return try db.query("""
        SELECT \(Self.columns) FROM items WHERE at <= ? AND \(known.sql)
            AND (grp IS NULL OR channel = 'meeting' AND EXISTS(SELECT 1 FROM participants WHERE item = row AND direct = 1))
        ORDER BY at DESC, id LIMIT ?
        """, [SQLValue(end)] + known.values + [SQLValue(limit)]) { Self.item($0) }
    }

    /// Meetings of any size that start between two times, earliest first.
    func meetings(from start: Date, before end: Date) throws -> [HistoryItem] {
        try db.query("SELECT \(Self.columns) FROM items WHERE channel = 'meeting' AND at >= ? AND at < ? ORDER BY at, id", [SQLValue(start), SQLValue(end)]) { Self.item($0) }
    }

    /// How much one-to-one history there is of each kind.
    func counts(with identities: [Identity], since start: Date, until end: Date) throws -> [Channel: Int] {
        guard !identities.isEmpty else { return [:] }
        let rows = try db.query("""
        SELECT i.channel, COUNT(DISTINCT i.row) FROM participants p JOIN items i ON i.row = p.item
        WHERE p.identity IN (\(Self.marks(identities.count))) AND p.direct = 1 AND p.at >= ? AND p.at <= ? GROUP BY i.channel
        """, identities.map { .text($0.key) } + [SQLValue(start), SQLValue(end)]) { (Channel(rawValue: $0.string(0)), $0.int(1)) }
        return Dictionary(uniqueKeysWithValues: rows.compactMap { channel, count in channel.map { ($0, count) } })
    }

    /// The days with one-to-one contact, by identity. `offset` is how many
    /// seconds the time zone is ahead.
    func contactDays(since start: Date, until end: Date, offset: Int) throws -> [Identity: Set<Int>] {
        let rows = try db.query("""
        SELECT DISTINCT identity, CAST((at + ?) / 86400 AS INTEGER) FROM participants WHERE direct = 1 AND at >= ? AND at <= ?
        """, [SQLValue(offset), SQLValue(start), SQLValue(end)]) { (Identity(key: $0.string(0)), $0.int(1)) }
        return Dictionary(grouping: rows, by: \.0).mapValues { Set($0.map(\.1)) }
    }

    private static func marks(_ count: Int) -> String { Array(repeating: "?", count: count).joined(separator: ", ") }
    private static func isIn(_ column: String, _ channels: Set<Channel>?) -> (sql: String, values: [SQLValue]) {
        ("\(column) IN (\(marks(channels?.count ?? 0)))", (channels ?? []).map { .text($0.rawValue) })
    }

    /// Everything in a group between two times, newest first.
    func items(inGroup group: String, from start: Date, before end: Date) throws -> [HistoryItem] {
        try db.query("SELECT \(Self.columns) FROM items WHERE grp = ? AND at >= ? AND at < ? ORDER BY at DESC, id", [.text(group), SQLValue(start), SQLValue(end)]) { Self.item($0) }
    }

    /// The last channel used with these identities, among the given ones.
    public func lastChannel(with identities: [Identity], among channels: [Channel]) throws -> Channel? {
        try items(with: identities, directOnly: true, limit: 100).first { channels.contains($0.channel) }?.channel
    }

    /// Finds every item containing all the words, newest first. The last word
    /// may be unfinished, so results appear while typing.
    public func search(_ text: String, with identities: [Identity]? = nil, limit: Int = 100) throws -> [SearchHit] {
        let words = text.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        guard !words.isEmpty else { return [] }
        let expression = words.map { "\"\($0)\"" }.joined(separator: " ") + "*"
        return try db.query("""
        SELECT \(Self.columns.split(separator: ", ").map { "i.\($0)" }.joined(separator: ", "))
        FROM search JOIN items i ON i.row = search.rowid
        WHERE search MATCH ?\(identities.map { " AND i.row IN (SELECT item FROM participants WHERE identity IN (\(Self.marks($0.count))))" } ?? "")
        ORDER BY i.at DESC LIMIT ?
        """, [.text(expression)] + (identities ?? []).map { .text($0.key) } + [SQLValue(limit)]) { SearchHit(item: Self.item($0)) }
    }

    /// Every item, oldest first, for the export.
    public func forEach(_ body: (HistoryItem) throws -> Void) throws {
        _ = try db.query("SELECT \(Self.columns) FROM items ORDER BY at, id") { try body(Self.item($0)) }
    }
}
