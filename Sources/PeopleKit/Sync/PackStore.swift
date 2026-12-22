import Foundation

/// How much of the history has arrived, by month.
public struct HistoryProgress: Sendable, Equatable {
    public struct Month: Sendable, Equatable, Identifiable {
        /// Such as "2026-12".
        public let id: String
        public let loaded: Int
        public let total: Int
        public var isReady: Bool { loaded == total }

        public init(id: String, loaded: Int, total: Int) { (self.id, self.loaded, self.total) = (id, loaded, total) }
    }

    /// Newest first.
    public var months: [Month] = []
    public var isReady: Bool { months.allSatisfy(\.isReady) }
    public init() {}
}

/// Which packs the history is in. A pack holds up to 4 MB of one month's items
/// and never changes: when an item in it does, the others move to a new one.
struct PackStore {
    struct Pack: Sendable {
        var name: String
        var month: String
        /// What SyncKit calls its content. Nil while it's being written.
        var reference: String?
        var bytes: Int
        var hasNames: Bool { month == PackStore.names }
    }

    /// Stands in for the month of the pack with the names that sources gave to
    /// numbers and addresses.
    static let names = "names"
    static let packBytes = 4_000_000, smallPacksPerMonth = 30
    private static let columns = "name, month, reference, bytes"

    let store: PeopleStore
    private var db: Database { store.db }

    func known() throws -> Set<String> { Set(try db.query("SELECT name FROM history_packs") { $0.string(0) }) }
    func pack(reference: String) throws -> Pack? { try packs("reference = ?", [.text(reference)]).first }

    /// Forgets a pack. Its items wait for a new one.
    func open(_ name: String) throws {
        try db.transaction {
            try db.execute("UPDATE items SET pack = NULL WHERE pack = ?", [.text(name)])
            try db.execute("DELETE FROM history_packs WHERE name = ?", [.text(name)])
        }
    }

    // MARK: Writing

    /// Packs whose writing was cut short.
    func unfinished() throws -> [Pack] { try packs("reference IS NULL") }

    /// Packs that nothing is in any more.
    func unused() throws -> [Pack] {
        try packs("loaded = 1 AND reference IS NOT NULL AND month <> '\(Self.names)' AND name NOT IN (SELECT pack FROM items WHERE pack IS NOT NULL)")
    }

    /// Puts items in line for a new pack: those of packs that no longer say
    /// what is here, and those of small ones, which new messages travel in. Once
    /// a month is over, or has many of them, they become a large one.
    func openOldPacks(now: Date) throws {
        let current = now.formatted(Date.ISO8601FormatStyle(timeZone: .gmt).year().month())
        try db.transaction {
            var open = try packs("stale = 1 AND loaded = 1 AND reference IS NOT NULL")
            for (month, packs) in Dictionary(grouping: try packs("loaded = 1 AND reference IS NOT NULL AND month <> '\(Self.names)'"), by: \.month) {
                let small = packs.filter { $0.bytes < Self.packBytes / 2 }
                if small.count > 1, month < current || small.count >= Self.smallPacksPerMonth { open += small }
            }
            for pack in open { try db.execute("UPDATE items SET pack = NULL WHERE pack = ?", [.text(pack.name)]) }
        }
    }

    /// The months with items that are in no pack, newest first.
    func openMonths() throws -> [String] {
        try db.query("SELECT DISTINCT strftime('%Y-%m', at, 'unixepoch') FROM items WHERE pack IS NULL ORDER BY 1 DESC") { $0.string(0) }
    }

    /// Begins a pack with the next items of a month. An item that changes from
    /// here on makes it stale.
    func begin(month: String) throws -> (pack: Pack, items: [HistoryItem])? {
        guard let start = try? Date(month + "-01T00:00:00Z", strategy: .iso8601), let end = Calendar.gmt.date(byAdding: .month, value: 1, to: start) else { return nil }
        return try db.transaction {
            var bytes = 0, items: [HistoryItem] = [], rows: [Int] = []
            for (row, item) in try db.query("SELECT row, \(HistoryStore.columns) FROM items WHERE pack IS NULL AND at >= ? AND at < ? ORDER BY at DESC LIMIT 20000", [SQLValue(start), SQLValue(end)], { ($0.int(0), HistoryStore.item($0, from: 1)) }) {
                let size = Self.size(of: item)
                if bytes > 0, bytes + size > Self.packBytes { break }
                bytes += size
                items.append(item)
                rows.append(row)
            }
            guard !items.isEmpty else { return nil }
            let pack = Pack(name: UUID().uuidString.lowercased(), month: month, reference: nil, bytes: bytes)
            try begin(pack)
            for row in rows { try db.execute("UPDATE items SET pack = ? WHERE row = ?", [.text(pack.name), SQLValue(row)]) }
            return (pack, items)
        }
    }

    func begin(_ pack: Pack) throws {
        try db.execute("INSERT INTO history_packs(name, month, reference, bytes, loaded, listed, stale) VALUES(?, ?, NULL, ?, 1, 1, 0)", [.text(pack.name), .text(pack.month), SQLValue(pack.bytes)])
    }

    /// Notes that SyncKit has the pack.
    func finish(_ pack: Pack, reference: String) throws {
        try db.execute("UPDATE history_packs SET reference = ? WHERE name = ?", [.text(reference), .text(pack.name)])
    }

    private static func size(of item: HistoryItem) -> Int {
        120 + (item.text?.utf8.count ?? 0) + (item.title?.utf8.count ?? 0) + item.participants.count * 24
    }

    // MARK: Reading

    func list(_ name: String, month: String, reference: String) throws {
        try db.execute("INSERT OR IGNORE INTO history_packs(name, month, reference, bytes, loaded, listed, stale) VALUES(?, ?, ?, 0, 0, 1, 0)", [.text(name), .text(month), .text(reference)])
    }

    /// Notes that a pack was deleted.
    func unlist(_ name: String) throws {
        try db.execute("UPDATE history_packs SET listed = 0 WHERE name = ? AND reference IS NOT NULL", [.text(name)])
    }

    /// The packs that aren't here yet: the names, then the newest month first.
    func missing() throws -> [Pack] { try packs("loaded = 0 AND listed = 1") }

    /// Takes in a pack's items. On the Mac that imports, what it has itself
    /// counts, and the pack is written again.
    func load(_ pack: Pack, _ items: [HistoryItem], importsHistory: Bool) throws {
        try db.transaction {
            let exclusions = try store.graph().exclusions
            var wanted = items.filter { !store.isExcluded($0, by: exclusions) }
            if importsHistory { wanted = try wanted.filter { item in try store.history.item(item.id).map { $0 == item } ?? true } }
            try store.history.save(wanted, pack: pack.name)
            try db.execute("UPDATE history_packs SET loaded = 1, bytes = ?, stale = ? WHERE name = ?", [SQLValue(items.reduce(0) { $0 + Self.size(of: $1) }), SQLValue(wanted.count < items.count), .text(pack.name)])
        }
    }

    func load(_ pack: Pack, _ names: [Identity: String], importsHistory: Bool) throws {
        try db.transaction {
            try store.history.replaceNames(with: importsHistory ? names.merging(store.history.names()) { $1 } : names)
            try db.execute("UPDATE history_packs SET loaded = 1 WHERE name = ?", [.text(pack.name)])
        }
    }

    /// Deletes what is in no listed pack any more, once everything that may
    /// have taken its place is here. Returns whether that was anything. The Mac
    /// that imports keeps it and writes it again, because its history came from
    /// nowhere else.
    func dropWhatIsGone(importsHistory: Bool) throws -> Bool {
        try db.transaction {
            var changed = false
            for pack in try packs("listed = 0 AND month NOT IN (SELECT month FROM history_packs WHERE loaded = 0 AND listed = 1)") {
                if !importsHistory {
                    try db.execute("DELETE FROM items WHERE pack = ?", [.text(pack.name)])
                    changed = changed || db.changedRows > 0
                }
                try open(pack.name)
            }
            return changed
        }
    }

    func namePacks() throws -> [Pack] { try packs("month = '\(Self.names)' AND listed = 1 AND loaded = 1 AND reference IS NOT NULL") }

    func progress() throws -> HistoryProgress {
        var progress = HistoryProgress()
        progress.months = try db.query("SELECT month, SUM(loaded), COUNT(*) FROM history_packs WHERE listed = 1 AND month <> '\(Self.names)' GROUP BY month ORDER BY month DESC") {
            .init(id: $0.string(0), loaded: $0.int(1), total: $0.int(2))
        }
        return progress
    }

    private func packs(_ condition: String, _ values: [SQLValue] = []) throws -> [Pack] {
        try db.query("SELECT \(Self.columns) FROM history_packs WHERE \(condition) ORDER BY month DESC, name", values) {
            Pack(name: $0.string(0), month: $0.string(1), reference: $0.optionalString(2), bytes: $0.int(3))
        }
    }
}

private extension Calendar {
    static let gmt = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
}
