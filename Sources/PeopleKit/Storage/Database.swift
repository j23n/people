import Foundation

#if canImport(SQLCipher)
import SQLCipher
#else
import CSQLite
#endif

public enum SQLValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    public init(_ value: String?) { self = value.map(SQLValue.text) ?? .null }
    public init(_ value: Double?) { self = value.map(SQLValue.real) ?? .null }
    public init(_ value: Int?) { self = value.map { .integer(Int64($0)) } ?? .null }
    public init(_ value: Data?) { self = value.map(SQLValue.blob) ?? .null }
    public init(_ value: Bool) { self = .integer(value ? 1 : 0) }
    public init(_ value: Date?) { self = value.map { .real($0.timeIntervalSince1970) } ?? .null }
}

public struct DatabaseError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String
    public let sql: String?
    public var description: String { "SQLite \(code): \(message)" + (sql.map { " in \($0)" } ?? "") }
}

/// One row of a result. Only valid inside the closure that receives it.
public struct Row {
    let statement: OpaquePointer

    public func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    public func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    public func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    public func bool(_ column: Int32) -> Bool { int(column) != 0 }
    public func string(_ column: Int32) -> String { optionalString(column) ?? "" }
    public func date(_ column: Int32) -> Date { Date(timeIntervalSince1970: double(column)) }

    public func optionalString(_ column: Int32) -> String? {
        guard let text = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: text)
    }

    public func optionalDouble(_ column: Int32) -> Double? { isNull(column) ? nil : double(column) }

    public func data(_ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
}

/// A small wrapper around one SQLite connection, serialised by a lock.
///
/// On Apple platforms the library is SQLCipher, so a database opened with a key
/// is encrypted on disk. Opened without a key it reads ordinary SQLite files,
/// which is how the importers read the databases macOS keeps.
public final class Database: @unchecked Sendable {
    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private let lock = NSRecursiveLock()
    private var depth = 0

    public init(path: String, key: Data? = nil, readOnly: Bool = false) throws {
        let flags = readOnly
            ? SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
            : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK else {
            let error = lastError(status, sql: nil)
            sqlite3_close_v2(handle)
            throw error
        }
        sqlite3_busy_timeout(handle, 5000)
        if let key {
            #if canImport(SQLCipher)
            try executeScript("PRAGMA key = \"x'\(key.hex)'\"")
            // An SQLite build without encryption ignores the key silently.
            // Refuse to go on rather than write a readable database.
            let version = try query("PRAGMA cipher_version") { $0.string(0) }.first ?? ""
            guard !version.isEmpty else {
                throw DatabaseError(code: SQLITE_MISUSE, message: "SQLCipher is not linked", sql: nil)
            }
            #endif
        }
        if !readOnly {
            _ = try query("PRAGMA journal_mode = WAL") { $0.string(0) }
            // FULL, because with NORMAL a power cut can undo the last changes.
            // Other devices may have those already, and log numbers would be
            // used twice.
            try executeScript("PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON; PRAGMA secure_delete = ON")
        }
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close_v2(handle)
    }

    public func executeScript(_ sql: String) throws {
        try locked {
            let status = sqlite3_exec(handle, sql, nil, nil, nil)
            guard status == SQLITE_OK else { throw lastError(status, sql: sql) }
        }
    }

    public func execute(_ sql: String, _ arguments: [SQLValue] = []) throws {
        _ = try query(sql, arguments) { _ in () }
    }

    public func query<T>(_ sql: String, _ arguments: [SQLValue] = [], _ map: (Row) throws -> T) throws -> [T] {
        try locked {
            // Taking the statement out of the cache keeps a nested query with
            // the same SQL from resetting the one that is still running.
            let statement = try statements.removeValue(forKey: sql) ?? prepare(sql)
            defer {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                if let other = statements.updateValue(statement, forKey: sql) { sqlite3_finalize(other) }
            }
            for (index, value) in arguments.enumerated() { bind(value, to: statement, at: Int32(index + 1)) }
            var results: [T] = []
            while true {
                let status = sqlite3_step(statement)
                switch status {
                case SQLITE_ROW: results.append(try map(Row(statement: statement)))
                case SQLITE_DONE: return results
                default: throw lastError(status, sql: sql)
                }
            }
        }
    }

    public var lastInsertedID: Int { locked { Int(sqlite3_last_insert_rowid(handle)) } }
    public var changedRows: Int { locked { Int(sqlite3_changes(handle)) } }

    /// Runs `body` as one unit. Nested calls join the outer transaction.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try locked {
            if depth > 0 {
                depth += 1
                defer { depth -= 1 }
                return try body()
            }
            try executeScript("BEGIN IMMEDIATE")
            depth = 1
            defer { depth = 0 }
            do {
                let result = try body()
                try executeScript("COMMIT")
                return result
            } catch {
                try? executeScript("ROLLBACK")
                throw error
            }
        }
    }

    public func columns(of table: String) throws -> Set<String> {
        Set(try query("SELECT name FROM pragma_table_info(?)", [.text(table)]) { $0.string(0) })
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else { throw lastError(status, sql: sql) }
        return statement
    }

    private func bind(_ value: SQLValue, to statement: OpaquePointer, at index: Int32) {
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        switch value {
        case .null: sqlite3_bind_null(statement, index)
        case let .integer(number): sqlite3_bind_int64(statement, index, number)
        case let .real(number): sqlite3_bind_double(statement, index, number)
        case let .text(string): sqlite3_bind_text(statement, index, string, -1, copy)
        case let .blob(data):
            if data.isEmpty {
                sqlite3_bind_zeroblob(statement, index, 0)
            } else {
                data.withUnsafeBytes { _ = sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), copy) }
            }
        }
    }

    private func lastError(_ code: Int32, sql: String?) -> DatabaseError {
        DatabaseError(code: code, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open", sql: sql)
    }
}

extension Data {
    public var hex: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
