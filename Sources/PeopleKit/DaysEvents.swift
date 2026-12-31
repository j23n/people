import Crypto
import Foundation

/// The events that Days, the calendar app, shares. It writes this as its
/// `EventsSnapshot`, and its docs/PEOPLE.md is the specification.
public struct DaysEvents: Decodable, Sendable, Equatable {
    static let version = 1
    public static let fileName = "events-1.sealed"

    /// It has every event of these days, so one that isn't there is gone.
    var from: Day
    var to: Day
    var events: [Item]

    /// How many times something is on.
    public var count: Int { events.count }

    /// A version of Days that is newer than this app wrote the file.
    public struct Newer: Error, CustomStringConvertible {
        public var description: String { "This version of People can’t read them. Update People." }
    }

    /// The file was damaged, or sealed with another key. Turning sharing off and on
    /// makes a new one.
    public struct Damaged: Error, CustomStringConvertible {
        public var description: String { "Their file is damaged. Turn sharing off and on again in Days’ settings." }
    }

    /// A day such as `2026-12-22`, which is the same one in every time zone.
    struct Day: Decodable, Sendable, Equatable {
        var text: String
        private var parts: DateComponents

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            text = try container.decode(String.self)
            let numbers = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            guard numbers.count == 3, let year = numbers[0], let month = numbers[1], let day = numbers[2], (1...12).contains(month), (1...31).contains(day) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a day")
            }
            parts = DateComponents(year: year, month: month, day: day)
        }

        /// Its first moment.
        func start(in zone: TimeZone) -> Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.date(from: parts).map(calendar.startOfDay) ?? .distantPast
        }
    }

    struct Guest: Decodable, Sendable, Equatable {
        var name: String
        var email: String?
        /// `person:…`, or `-` for nobody the person knows.
        var person: String?
    }

    /// One time that something is on. A series has one for each of its days.
    struct Item: Decodable, Sendable, Equatable {
        /// The same for all days of a series, and after it moved.
        var event: String
        /// For a series: the day the rule has it on, also after that one moved.
        var day: Day?
        /// What calendar files and Apple's calendar call it.
        var uid: String
        var title: String
        var place: String?
        var start: Date
        var end: Date
        var firstDay: Day
        var isAllDay: Bool
        var repeats: String?
        var guests: [Guest]
    }

    /// Opens the file that Days sealed.
    init(sealed: Data, key: Data) throws {
        struct Version: Decodable { var version: Int }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let json = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key), authenticating: Data(Self.fileName.utf8))
            guard try decoder.decode(Version.self, from: json).version == Self.version else { throw Newer() }
            self = try decoder.decode(Self.self, from: json)
        } catch let error as Newer { throw error } catch { throw Damaged() }
    }
}

extension HistoryItem {
    /// What the ID of an event from Days starts with. The rest is what Days
    /// calls it.
    static let daysPrefix = "days:"

    /// An event of Days in the form of one from Apple's calendar.
    init(_ item: DaysEvents.Item, _ graph: PeopleGraph, zone: TimeZone) {
        var guests: [Identity] = []
        for guest in item.guests.compactMap({ Identity($0, graph) }) where !guests.contains(guest) { guests.append(guest) }
        let id = Self.daysPrefix + item.event + (item.day.map { "/" + $0.text } ?? "")
        self.init(
            id: id, channel: .meeting, direction: .none, date: item.isAllDay ? item.firstDay.start(in: zone) : item.start, participants: guests,
            group: guests.count > Self.largeMeeting ? "event:\(id)" : nil, title: item.title, text: item.place?.replacingOccurrences(of: "\n", with: ", "),
            duration: item.isAllDay ? nil : max(0, item.end.timeIntervalSince(item.start)),
            // The same as for Apple's calendar, so an answer about it counts for both.
            series: StableID.make("calendar", item.uid), recurrence: item.day == nil ? nil : item.repeats.flatMap(Recurrence.init) ?? .other)
    }

    /// Whether everyone at it was said to be nobody you know.
    var isWithStrangers: Bool { !participants.isEmpty && participants.allSatisfy { $0.kind == .sender } }
}

private extension Identity {
    /// Who a guest is: the person that was picked in Days, or whoever has the
    /// address. A name alone can be anyone, so it never says who it is.
    init?(_ guest: DaysEvents.Guest, _ graph: PeopleGraph) {
        let name = guest.name.split(whereSeparator: \.isWhitespace).joined(separator: " "), email = guest.email.flatMap { $0.contains("@") ? Identity($0, region: "DE") : nil }
        if guest.person == "-" {
            guard let called = name.isEmpty ? email?.value : name else { return nil }
            self.init(.sender, called)
        } else if let person = guest.person.map(EntityID.init(rawValue:)), person.kind == .person, graph.resolve(person) != nil {
            self.init(person: person)
        } else if let email {
            self = email
        } else if !name.isEmpty {
            self.init(.name, name)
        } else { return nil }
    }
}

extension PeopleStore {
    /// Takes in what Days shares on this device. An event goes only if this
    /// device had it from Days before: Days on another device may know more.
    /// Returns whether anything changed.
    @discardableResult
    public func take(_ shared: DaysEvents, zone: TimeZone = .current) throws -> Bool {
        let graph = try graph(), exclusions = graph.exclusions
        let items = shared.events.map { HistoryItem($0, graph, zone: zone) }.filter { !isExcluded($0, by: exclusions) }
        let names = Dictionary(shared.events.flatMap(\.guests).compactMap { guest in
            Identity(guest, graph).flatMap { $0.kind == .email ? ($0, guest.name) : nil }
        }, uniquingKeysWith: { a, _ in a })
        // A day's margin, because this device may be in another time zone by now.
        let from = shared.from.start(in: zone).addingTimeInterval(86400), to = shared.to.start(in: zone)
        let changed = try db.transaction {
            try history.saveNames(names, replacing: false)
            let gone = try history.noteDaysEvents(shared.events.map { HistoryItem.daysPrefix + $0.event + ($0.day.map { "/" + $0.text } ?? "") }, from: from, to: to)
            let double = try history.otherCalendars(items, zone: zone)
            try history.delete(gone + double)
            return try history.save(items) + gone.count + double.count
        }
        if changed > 0 { didChange() }
        return changed > 0
    }

    /// Days doesn't share its events here any more. What was still to come goes,
    /// because nobody would say when it changes. What is over stays.
    /// - Parameter importsHistory: whether this device is the one whose history
    ///   the others get. On the others, what came from there stays.
    public func dropDaysEvents(after now: Date = Date(), importsHistory: Bool) throws {
        let changed = try db.transaction {
            let ahead = try history.forgetDaysEvents(after: now, evenShared: importsHistory)
            try history.delete(ahead)
            return ahead.count
        }
        if changed > 0 { didChange() }
    }

    /// Without the events that Days shares too, which count once, as Days has them.
    public func withoutDaysEvents(_ items: [HistoryItem], zone: TimeZone = .current) throws -> [HistoryItem] {
        let known = try history.daysEvents()
        guard !known.isEmpty else { return items }
        let days = Set(known.compactMap { SeriesDay($0, zone) })
        return items.filter { item in SeriesDay(item, zone).map { !days.contains($0) } ?? true }
    }
}

/// One day of an event, by what every calendar calls it.
private struct SeriesDay: Hashable {
    let series: String, day: Date

    init?(_ item: HistoryItem, _ zone: TimeZone) {
        guard let series = item.series else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        (self.series, day) = (series, calendar.startOfDay(for: item.date))
    }
}

extension HistoryStore {
    /// The events from Days that are here.
    func daysEvents() throws -> [HistoryItem] {
        try db.query("SELECT \(Self.columns) FROM items WHERE id GLOB '\(HistoryItem.daysPrefix)*'") { Self.item($0) }
    }

    /// Notes which events Days shares on this device, and returns those here
    /// that it did before and now doesn't. They stay noted, because another
    /// device that doesn't know yet can bring them back.
    fileprivate func noteDaysEvents(_ ids: [String], from: Date, to: Date) throws -> [String] {
        for id in ids { try db.execute("INSERT OR IGNORE INTO days_events(id) VALUES(?)", [.text(id)]) }
        let shared = Set(ids)
        return try db.query("SELECT id FROM items WHERE id IN (SELECT id FROM days_events) AND at >= ? AND at < ?", [SQLValue(from), SQLValue(to)]) { $0.string(0) }.filter { !shared.contains($0) }
    }

    /// Events of Apple's calendar that are among these.
    fileprivate func otherCalendars(_ items: [HistoryItem], zone: TimeZone) throws -> [String] {
        let days = Set(items.compactMap { SeriesDay($0, zone) })
        return try db.query("SELECT \(Self.columns) FROM items WHERE channel = 'meeting' AND series IS NOT NULL AND id NOT GLOB '\(HistoryItem.daysPrefix)*'") { Self.item($0) }
            .filter { SeriesDay($0, zone).map(days.contains) ?? false }.map(\.id)
    }

    /// Forgets that Days shared what is still to come, and returns what to delete.
    fileprivate func forgetDaysEvents(after now: Date, evenShared: Bool) throws -> [String] {
        let ahead = try db.query("SELECT id, pack IS NULL FROM items WHERE id IN (SELECT id FROM days_events) AND at > ?", [SQLValue(now)]) { (id: $0.string(0), isOnlyHere: $0.bool(1)) }
        for event in ahead { try db.execute("DELETE FROM days_events WHERE id = ?", [.text(event.id)]) }
        return ahead.filter { evenShared || $0.isOnlyHere }.map(\.id)
    }
}
