import Foundation
import PeopleKit

/// Reads iMessage and SMS history from the database the Messages app keeps.
/// Apple doesn't document or support this, so columns that some versions of
/// macOS lack are checked for first.
public struct MessagesReader {
    public static var defaultPath: String { NSHomeDirectory() + "/Library/Messages/chat.db" }

    public struct Batch: Sendable {
        public var items: [HistoryItem] = []
        /// Pass this to the next call to continue where this batch ended.
        public var cursor: Int
        public var isLast: Bool
    }

    private let db: Database
    private let region: String
    private let columns: Set<String>
    private let hasRecentlyDeleted: Bool

    public init(path: String = defaultPath, region: String) throws {
        db = try Database(path: path, readOnly: true)
        self.region = region
        columns = try db.columns(of: "message")
        guard !columns.isEmpty else { throw ImportProblem.unreadable("Messages") }
        hasRecentlyDeleted = try !db.columns(of: "chat_recoverable_message_join").isEmpty
    }

    /// Messages added after `cursor`, oldest first.
    public func batch(after cursor: Int, limit: Int = 5000) throws -> Batch {
        let rows = try read("m.ROWID > ?", [SQLValue(cursor)], limit: limit)
        return Batch(items: rows.compactMap(\.item), cursor: rows.last?.row ?? cursor, isLast: rows.count < limit)
    }

    /// Messages whose text was changed after `date`.
    public func edited(since date: Date) throws -> [HistoryItem] {
        guard columns.contains("date_edited") else { return [] }
        return try read("m.date_edited > ?", [.integer(Self.stamp(date))], limit: 5000).compactMap(\.item)
    }

    /// Identifiers of messages the person deleted or unsent. Messages that
    /// macOS removed by itself, to save space, aren't among them.
    public func deleted() throws -> [String] {
        var guids: [String] = []
        if hasRecentlyDeleted {
            guids += try db.query("SELECT m.guid FROM chat_recoverable_message_join r JOIN message m ON m.ROWID = r.message_id") { $0.string(0) }
        }
        if columns.contains("date_retracted") { guids += try db.query("SELECT guid FROM message WHERE date_retracted > 0") { $0.string(0) } }
        return guids.map(Self.id)
    }

    private func read(_ condition: String, _ arguments: [SQLValue], limit: Int) throws -> [(row: Int, item: HistoryItem?)] {
        let retracted = columns.contains("date_retracted") ? "m.date_retracted" : "0"
        var seen: Set<Int> = []
        return try db.query("""
        SELECT m.ROWID, m.guid, m.text, m.attributedBody, m.date, m.is_from_me, m.cache_has_attachments, h.id,
               c.style, c.chat_identifier, c.display_name, m.item_type, m.associated_message_type, \(retracted)
        FROM message m
        JOIN chat_message_join j ON j.message_id = m.ROWID
        JOIN chat c ON c.ROWID = j.chat_id
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        WHERE \(condition) ORDER BY m.ROWID LIMIT ?
        """, arguments + [SQLValue(limit)]) { row in
            // Group events and reactions aren't messages, but still move the cursor.
            let isMessage = row.int(11) == 0 && row.int(12) == 0 && row.int(13) == 0
            return (row.int(0), isMessage && seen.insert(row.int(0)).inserted ? item(row) : nil)
        }
    }

    private func item(_ row: Row) -> HistoryItem? {
        let outgoing = row.bool(5)
        let isGroup = row.int(8) == 43
        let chat = row.string(9)
        // In a one-to-one chat the other person is the chat itself, because
        // messages you sent often don't say who they went to.
        let other = isGroup ? (outgoing ? nil : row.optionalString(7)) : (chat.isEmpty ? row.optionalString(7) : chat)
        let participants = other.flatMap { Identity($0, region: region) }.map { [$0] } ?? []
        guard isGroup || !participants.isEmpty else { return nil }

        var text = row.optionalString(2) ?? ""
        if text.isEmpty, !row.isNull(3) { text = TypedStream.text(in: row.data(3)) ?? "" }
        // Attachments leave a placeholder character in the text.
        text = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAttachment = row.bool(6)
        let title = isGroup ? row.optionalString(10).flatMap { $0.isEmpty ? nil : $0 } : (text.isEmpty && hasAttachment ? "Attachment" : nil)
        return HistoryItem(
            id: Self.id(row.string(1)), channel: .message, direction: outgoing ? .outgoing : .incoming, date: Self.date(row.int(4)),
            participants: participants, group: isGroup ? chat : nil, title: title, text: text.isEmpty ? nil : text
        )
    }

    static func id(_ guid: String) -> String { StableID.make("messages", guid) }

    /// Nanoseconds since 2001, or seconds in databases from before macOS 10.13.
    static func date(_ stamp: Int) -> Date {
        Date(timeIntervalSinceReferenceDate: stamp > 100_000_000_000 ? Double(stamp) / 1e9 : Double(stamp))
    }

    static func stamp(_ date: Date) -> Int64 { Int64(max(date.timeIntervalSinceReferenceDate, 0) * 1e9) }
}
