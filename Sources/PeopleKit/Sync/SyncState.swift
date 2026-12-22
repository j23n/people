import Foundation

/// What sync has to remember between runs, in the encrypted database.
struct SyncState: Sendable {
    let db: Database

    init(db: Database) throws {
        self.db = db
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS applied(device TEXT PRIMARY KEY, number INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS uploads(seq INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, body BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS seen(device TEXT PRIMARY KEY, number INTEGER NOT NULL, body BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS snapshots(name TEXT PRIMARY KEY, covers BLOB NOT NULL, at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS packs(name TEXT PRIMARY KEY, info BLOB NOT NULL, loaded INTEGER NOT NULL);
        """)
    }

    // MARK: How far each device's log has been applied

    func applied() throws -> [String: Int] {
        Dictionary(uniqueKeysWithValues: try db.query("SELECT device, number FROM applied") { ($0.string(0), $0.int(1)) })
    }

    func setApplied(_ device: String, _ number: Int) throws {
        try db.execute("INSERT INTO applied(device, number) VALUES(?, ?) ON CONFLICT(device) DO UPDATE SET number = excluded.number", [.text(device), SQLValue(number)])
    }

    // MARK: Objects waiting to be uploaded

    func enqueue(_ name: String, _ body: Data) throws {
        try db.execute("INSERT INTO uploads(name, body) VALUES(?, ?)", [.text(name), .blob(body)])
    }

    func nextUpload() throws -> (name: String, body: Data)? {
        try db.query("SELECT name, body FROM uploads ORDER BY seq LIMIT 1") { ($0.string(0), $0.data(1)) }.first
    }

    func finishUpload(_ name: String) throws { try db.execute("DELETE FROM uploads WHERE name = ?", [.text(name)]) }

    // MARK: What the other devices have read

    struct Seen: Codable, Sendable {
        var applied: [String: Int]
        var index: Int
        var at: Date
    }

    func seen() throws -> [String: (number: Int, body: Seen)] {
        Dictionary(uniqueKeysWithValues: try db.query("SELECT device, number, body FROM seen") {
            ($0.string(0), ($0.int(1), try Wire.decode(Seen.self, from: $0.data(2))))
        })
    }

    func setSeen(_ device: String, _ number: Int, _ body: Seen) throws {
        try db.execute("INSERT INTO seen(device, number, body) VALUES(?, ?, ?) ON CONFLICT(device) DO UPDATE SET number = excluded.number, body = excluded.body", [
            .text(device), SQLValue(number), .blob(try Wire.encode(body)),
        ])
    }

    // MARK: Snapshots

    struct SnapshotInfo: Sendable {
        var name: String
        var covers: [String: Int]
        var at: Date
    }

    func snapshots() throws -> [SnapshotInfo] {
        try db.query("SELECT name, covers, at FROM snapshots ORDER BY at, name") {
            SnapshotInfo(name: $0.string(0), covers: try Wire.decode([String: Int].self, from: $0.data(1)), at: $0.date(2))
        }
    }

    func setSnapshot(_ info: SnapshotInfo) throws {
        try db.execute("INSERT OR REPLACE INTO snapshots(name, covers, at) VALUES(?, ?, ?)", [.text(info.name), .blob(try Wire.encode(info.covers)), SQLValue(info.at)])
    }

    func forgetSnapshot(_ name: String) throws { try db.execute("DELETE FROM snapshots WHERE name = ?", [.text(name)]) }

    // MARK: Packs of history

    func packs() throws -> [(info: PackInfo, loaded: Bool)] {
        try db.query("SELECT info, loaded FROM packs") { (try Wire.decode(PackInfo.self, from: $0.data(0)), $0.bool(1)) }
    }

    func setPack(_ info: PackInfo, loaded: Bool) throws {
        try db.execute("INSERT INTO packs(name, info, loaded) VALUES(?, ?, ?) ON CONFLICT(name) DO UPDATE SET info = excluded.info, loaded = MAX(loaded, excluded.loaded)", [
            .text(info.name), .blob(try Wire.encode(info)), SQLValue(loaded),
        ])
    }

    func forgetPack(_ name: String) throws { try db.execute("DELETE FROM packs WHERE name = ?", [.text(name)]) }

    /// Forgets everything tied to a vault, for joining one again as a new device.
    func reset() throws {
        try db.executeScript("DELETE FROM applied; DELETE FROM uploads; DELETE FROM seen; DELETE FROM snapshots; DELETE FROM packs")
    }
}

/// One pack of imported history, as the index lists it.
struct PackInfo: Codable, Sendable, Equatable {
    var name: String
    /// "2026-12", in UTC.
    var month: String
    var count: Int
    var bytes: Int
}

struct PackIndex: Codable, Sendable {
    var packs: [PackInfo]
    /// Names that calendars and mail gave to addresses, by identity.
    var names: [String: String]
}

struct LogBody: Codable, Sendable {
    /// How far the writer had read every log, so edits are applied after the
    /// ones they build on.
    var after: [String: Int]
    var operations: [EntityOperation]
}

struct SnapshotBody: Codable, Sendable {
    var covers: [String: Int]
    var at: Date
    var entities: EntityStore.Snapshot
}
