import Foundation
import PeopleKit

public enum ImportProblem: Error, Equatable, Sendable {
    /// The person hasn't allowed access, or took it back.
    case notAllowed
    /// The data isn't laid out the way this version of the app expects.
    case unreadable(String)
}

public enum ImportSource: String, CaseIterable, Sendable, Identifiable {
    case contacts, messages, calls, calendar
    public var id: String { rawValue }
}

public struct ImportReport: Sendable, Equatable {
    public var contacts = 0
    public var newItems = 0
    public var problems: [ImportSource: ImportProblem] = [:]
    public init() {}
}

/// A meeting with the names its invitation gave to addresses.
public struct ImportedMeetings: Sendable {
    public var items: [HistoryItem]
    public var names: [Identity: String]
    public init(items: [HistoryItem], names: [Identity: String]) {
        self.items = items
        self.names = names
    }
}

/// Copies what is new on this Mac into the app. One source failing never
/// keeps the others from being read.
public struct Importer: Sendable {
    let store: PeopleStore
    let region: String
    var messagesPath = MessagesReader.defaultPath
    var callsPath = CallsReader.defaultPath
    var contacts: @Sendable () throws -> [ImportedContact]
    var meetings: @Sendable (_ since: Date, _ until: Date) throws -> ImportedMeetings

    static let firstCalendarYears = 4
    static let calendarOverlap: TimeInterval = 30 * 86400
    /// How far ahead events are read, so the iPhone has them while offline.
    static let calendarAhead: TimeInterval = 30 * 86400
    /// Goes up when more is read from every event, so that old ones are read again.
    static let calendarVersion = 2

    init(store: PeopleStore, region: String, messagesPath: String, callsPath: String,
         contacts: @escaping @Sendable () throws -> [ImportedContact],
         meetings: @escaping @Sendable (Date, Date) throws -> ImportedMeetings) {
        self.store = store
        self.region = region
        self.messagesPath = messagesPath
        self.callsPath = callsPath
        self.contacts = contacts
        self.meetings = meetings
    }

    /// `progress` gets the number of new items so far.
    public func run(now: Date = Date(), progress: (@Sendable (Int) -> Void)? = nil) -> ImportReport {
        var report = ImportReport()
        func attempt(_ source: ImportSource, _ body: () throws -> Void) {
            do { try body() } catch let problem as ImportProblem {
                report.problems[source] = problem
            } catch {
                // SQLite can't open a file that macOS keeps from the app.
                report.problems[source] = error is DatabaseError && !isReadable(source) ? .notAllowed : .unreadable(source.rawValue)
            }
        }
        attempt(.contacts) {
            let found = try contacts()
            try store.importContacts(found)
            report.contacts = found.count
        }
        attempt(.messages) { try importMessages(now: now, &report, progress) }
        attempt(.calls) { report.newItems += try save(CallsReader(path: callsPath, region: region).calls()) }
        attempt(.calendar) { try importMeetings(now: now, &report) }
        store.didChange()
        return report
    }

    private func isReadable(_ source: ImportSource) -> Bool {
        FileManager.default.isReadableFile(atPath: source == .calls ? callsPath : messagesPath)
    }

    private func save(_ items: [HistoryItem]) throws -> Int {
        let exclusions = try store.graph().exclusions
        return try store.history.save(items.filter { !store.isExcluded($0, by: exclusions) })
    }

    private func importMessages(now: Date, _ report: inout ImportReport, _ progress: (@Sendable (Int) -> Void)?) throws {
        let reader = try MessagesReader(path: messagesPath, region: region)
        var cursor: Int = try store.setting("import.messages") ?? 0
        while true {
            let batch = try reader.batch(after: cursor)
            // The position is saved with the messages, so stopping halfway
            // neither skips nor repeats any.
            report.newItems += try store.db.transaction {
                try store.setSetting("import.messages", to: batch.cursor)
                return try save(batch.items)
            }
            cursor = batch.cursor
            progress?(report.newItems)
            if batch.isLast { break }
        }
        let last: Date? = try store.setting("import.messagesAt")
        report.newItems += try save(reader.edited(since: (last ?? now).addingTimeInterval(-3600)))
        try store.history.delete(reader.deleted())
        try store.setSetting("import.messagesAt", to: now)
    }

    private func importMeetings(now: Date, _ report: inout ImportReport) throws {
        let version: Int = try store.setting("import.calendarVersion") ?? 1
        let last: Date? = version < Self.calendarVersion ? nil : try store.setting("import.calendarAt")
        let start = last?.addingTimeInterval(-Self.calendarOverlap)
            ?? Calendar.current.date(byAdding: .year, value: -Self.firstCalendarYears, to: now) ?? now
        let end = now.addingTimeInterval(Self.calendarAhead)
        var found = try meetings(start, end)
        found.items = try store.withoutDaysEvents(found.items)
        report.newItems += try save(found.items)
        try store.history.saveNames(found.names)
        // The calendar is asked for the whole period, so a meeting that is no
        // longer in it was moved or cancelled. Those from Days were never in it.
        let ids = Set(found.items.map(\.id))
        let stored = try store.db.query("SELECT id FROM items WHERE channel = 'meeting' AND id NOT GLOB 'days:*' AND at >= ? AND at <= ?", [SQLValue(start), SQLValue(end)]) { $0.string(0) }
        try store.history.delete(stored.filter { !ids.contains($0) })
        try store.setSetting("import.calendarAt", to: now)
        try store.setSetting("import.calendarVersion", to: Self.calendarVersion)
    }
}
