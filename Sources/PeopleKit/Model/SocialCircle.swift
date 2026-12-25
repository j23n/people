import Foundation

/// How close someone is, and with that how often to be in touch.
public enum SocialCircle: String, Sendable, CaseIterable, Identifiable, Comparable {
    case inner, close, wider

    public var id: Self { self }

    /// What ``Field/circle`` holds for someone without a circle, once that was
    /// decided.
    static let none = "none"

    /// How many days may pass without contact.
    public var intervalDays: Int {
        switch self { case .inner: 14; case .close: 60; case .wider: 182 }
    }

    public var title: String {
        switch self { case .inner: "Inner circle"; case .close: "Close"; case .wider: "Wider" }
    }

    /// The circle that fits someone you are in touch with this often. Earlier
    /// versions of the app only knew the days.
    static func fitting(days: Int) -> SocialCircle { days <= 21 ? .inner : days <= 100 ? .close : .wider }

    public static func < (a: SocialCircle, b: SocialCircle) -> Bool { a.intervalDays < b.intervalDays }
}

/// How much of the time until you should be in touch again is left.
public enum Ring: Sendable, Hashable {
    /// Without a circle.
    case none
    /// From 1, right after contact, to 0.
    case left(Double)
    /// It has been longer than you wanted.
    case over
}

extension PersonSummary {
    public func ring(at now: Date, calendar: Calendar = .current) -> Ring {
        guard let intervalDays else { return .none }
        // Nothing to count from yet.
        guard let lastContact else { return .left(0) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: lastContact.date), to: calendar.startOfDay(for: now)).day ?? 0
        return days >= intervalDays ? .over : .left(1 - Double(max(0, days)) / Double(intervalDays))
    }
}

/// Everyone in one circle.
public struct CircleSection: Identifiable, Sendable, Equatable {
    /// Nil for the people without one.
    public let circle: SocialCircle?
    public let people: [PersonSummary]
    public var id: String { circle?.rawValue ?? SocialCircle.none }

    /// One section for every circle that has someone. Those you haven't been
    /// in touch with for too long come first, the longest first, then the ones
    /// with a next step, then the latest contact.
    public static func sections(_ people: [PersonSummary], next: Set<EntityID> = [], now: Date, calendar: Calendar = .current) -> [CircleSection] {
        func order(_ person: PersonSummary) -> (group: Int, value: Double) {
            let since = person.lastContact.map { now.timeIntervalSince($0.date) } ?? .greatestFiniteMagnitude
            if person.ring(at: now, calendar: calendar) == .over, let days = person.intervalDays { return (0, -since / Double(days)) }
            if case let .person(id) = person.id, next.contains(id) { return (1, since) }
            return (2, since)
        }
        func sorted(_ members: [PersonSummary]) -> [PersonSummary] {
            let ordered = members.map { (order: order($0), person: $0) }
            return ordered.sorted { a, b in
                if a.order == b.order { return a.person.name.localizedStandardCompare(b.person.name) == .orderedAscending }
                return a.order < b.order
            }.map(\.person)
        }
        let groups = Dictionary(grouping: people, by: \.circle)
        let circles: [SocialCircle?] = SocialCircle.allCases + [nil]
        return circles.compactMap { circle in groups[circle].map { CircleSection(circle: circle, people: sorted($0)) } }
    }
}

extension PeopleStore {
    /// Puts someone in a circle, or in none, which stops the reminders.
    ///
    /// The days are written as well: they are what the reminders go by, also in
    /// earlier versions of the app.
    public func setCircle(_ circle: SocialCircle?, of person: EntityID) throws {
        try edit(person) {
            $0.set(Field.circle, circle?.rawValue ?? SocialCircle.none)
            $0.set(Field.intervalDays, circle?.intervalDays ?? 0)
        }
    }

    /// Gives one person a rhythm of their own. They stay in their circle.
    public func setInterval(_ days: Int, of person: EntityID) throws {
        let circle = try graph().person(person)?.circle ?? .fitting(days: days)
        try edit(person) {
            $0.set(Field.circle, circle.rawValue)
            $0.set(Field.intervalDays, days)
        }
    }

    /// Whether someone is there for work or not. Nil goes by what is known.
    public func setIsWork(_ isWork: Bool?, of person: EntityID) throws {
        try edit(person) { $0.set(Field.isWork, to: isWork.map(FieldValue.bool)) }
    }
}

extension Phrases {
    /// The rhythms to choose from, for one person.
    public static let intervals = [7, 14, 30, 42, 60, 91, 122, 182, 365]

    /// The next rhythm from here, or nil at the end.
    public static func interval(after days: Int, isMoreOften: Bool) -> Int? {
        isMoreOften ? intervals.last { $0 < days } : intervals.first { $0 > days }
    }

    /// "every 2 weeks", "every month", "every 45 days"
    public func every(days: Int) -> String {
        switch days {
        case 7: "every week"
        case 30: "every month"
        case 42: "every 6 weeks"
        case 60, 61: "every 2 months"
        case 90, 91: "every 3 months"
        case 122: "every 4 months"
        case 182: "every 6 months"
        case 365: "every year"
        case let days where days % 7 == 0 && days < 63: "every \(days / 7) weeks"
        default: "every \(days) days"
        }
    }

    /// "7 months since you talked", "You talked yesterday"
    public func since(_ last: Date) -> String {
        switch days(from: last, to: now) {
        case ..<1: "You talked today"
        case 1: "You talked yesterday"
        case let days: "\(span(days: days)) since you talked"
        }
    }
}

// MARK: Saying how close everyone is

/// Someone without a circle, and what helps to decide on one.
public struct Placing: Identifiable, Sendable, Equatable {
    public let person: EntityID
    /// About how many days there were between contact in the last year.
    public let everyDays: Int?
    public let meeting: HistoryItem?
    public let note: Note?
    public let suggestion: SocialCircle?
    public var id: EntityID { person }
}

extension PeopleStore {
    /// How many people are asked about in one go.
    public static let placingLimit = 22
    /// Whoever you were in touch with on fewer days in the last year isn't
    /// asked about.
    static let placingDays = 3

    /// The people you are in touch with most who nobody has put in a circle.
    public func toPlace(now: Date = Date(), calendar: Calendar = .current) throws -> [Placing] {
        let graph = try graph()
        let open = graph.people.values.filter { !$0.isPlaced && !$0.hasDied }
        guard !open.isEmpty else { return [] }
        let days = try contactDays(graph, since: now.addingTimeInterval(-365 * 86400), now: now, calendar: calendar)
        let most = open.compactMap { person in days[person.id].map { (person: person, days: $0) } }.filter { $0.days.count >= Self.placingDays }
            .sorted { ($0.days.count, $1.person.name) > ($1.days.count, $0.person.name) }.prefix(Self.placingLimit)
        return try most.map { person, days in
            // Someone you met in autumn wasn't silent before that.
            let span = max(1, (days.max() ?? 0) - (days.min() ?? 0)), every = max(1, Int((Double(span) / Double(days.count - 1)).rounded()))
            return Placing(person: person.id, everyDays: every,
                           meeting: try history.items(with: person.traces, channels: [.meeting], directOnly: true, before: now, limit: 1).first,
                           note: graph.notes[person.id]?.filter { !$0.text.isEmpty }.max { $0.date < $1.date }, suggestion: .fitting(days: every))
        }
    }

    /// The days on which you were in touch with everyone, counted from 1970.
    func contactDays(_ graph: PeopleGraph, since start: Date, now: Date, calendar: Calendar) throws -> [EntityID: Set<Int>] {
        var result: [EntityID: Set<Int>] = [:]
        let offset = calendar.timeZone.secondsFromGMT(for: now)
        func day(_ date: Date) -> Int { Int(((date.timeIntervalSince1970 + Double(offset)) / 86400).rounded(.down)) }
        for (identity, days) in try history.contactDays(since: start, until: now, offset: offset) {
            if let owner = graph.owner(of: identity) { result[owner, default: []].formUnion(days) }
        }
        for (person, notes) in graph.notes {
            for note in notes where note.isContact(with: person) && note.date >= start && note.date <= now { result[person, default: []].insert(day(note.date)) }
        }
        for (person, outreach) in graph.outreach {
            for one in outreach where one.date >= start && one.date <= now { result[person, default: []].insert(day(one.date)) }
        }
        return result
    }

    /// On how many days you were in touch with someone in each of the last
    /// twelve months, oldest first. The last is the current month.
    public func monthsInTouch(with person: EntityID, now: Date = Date(), calendar: Calendar = .current) throws -> [(month: Date, days: Int)] {
        let graph = try graph()
        guard let person = graph.person(person), let current = calendar.dateInterval(of: .month, for: now)?.start,
              let start = calendar.date(byAdding: .month, value: -11, to: current) else { return [] }
        var days: Set<Date> = []
        for item in try history.items(with: person.traces, directOnly: true, before: now, since: start, limit: 100_000) { days.insert(calendar.startOfDay(for: item.date)) }
        for note in graph.notes[person.id] ?? [] where note.isContact(with: person.id) && note.date >= start && note.date <= now { days.insert(calendar.startOfDay(for: note.date)) }
        for one in graph.outreach[person.id] ?? [] where one.date >= start && one.date <= now { days.insert(calendar.startOfDay(for: one.date)) }
        let counts = Dictionary(grouping: days) { calendar.dateInterval(of: .month, for: $0)?.start ?? $0 }.mapValues(\.count)
        return (0..<12).compactMap { calendar.date(byAdding: .month, value: $0, to: start) }.map { ($0, counts[$0] ?? 0) }
    }
}
