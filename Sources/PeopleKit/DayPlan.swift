import Foundation

/// The people of a day: whom you see and what to have in mind for each, and
/// what is coming up in everyone's lives.
///
/// Nothing here is stored. It's worked out from the calendar, the messages and
/// the notes, and goes away with them.
public struct DayPlan: Sendable, Equatable {
    /// Something you wrote about someone, or they wrote to you.
    public struct Line: Identifiable, Sendable, Equatable {
        public enum Kind: Sendable { case message, note, goodToKnow }
        public let id: String
        /// Whom it is about first. For a note about several people, that may be
        /// someone else than whom you see.
        public let person: EntityID
        public let kind: Kind
        public let text: String
        /// Nil for what is good to know whenever.
        public let date: Date?
    }

    public struct Meeting: Identifiable, Sendable, Equatable {
        public let event: Event
        public internal(set) var lines: [Line]
        /// Of the first of them who has one soon.
        public let birthday: UpcomingBirthday?
        public var id: String { event.id }
    }

    /// Something that is on for someone, on a day or some time in a month.
    public struct News: Identifiable, Sendable, Equatable {
        /// What it's dismissed under. One that isn't from a note has no
        /// dismissal of its own.
        public let id: String
        public let person: EntityID
        public let text: String
        public let date: Date
        public let precision: NoteReading.Day.Precision
        /// The note that says so.
        public let note: EntityID?
        /// The last day it can be on.
        let end: Date
    }

    /// Today's events with people that aren't over.
    public var meetings: [Meeting] = []
    /// Those of the next day that has some.
    public var next: [Meeting] = []
    /// Whether there was nobody to see all day. It stays as it was in the
    /// morning, so that the page doesn't change once the last event is over.
    public var isFree = true
    /// What to have in mind for whoever is up today.
    public var lines: [EntityID: [Line]] = [:]
    /// Soonest first.
    public var news: [News] = []

    public init() {}

    static let linesEach = 2
    /// How soon a birthday is worth a word when you meet.
    static let birthdayDays = 14
    /// How far ahead notes are of interest.
    static let newsDays = 183
    /// How long a note may name a day before it is there (``NoteReader``).
    static let noteDays = 400
}

extension PeopleStore {
    public func dayPlan(for daily: Daily, now: Date = Date(), calendar: Calendar = .current) throws -> DayPlan {
        let graph = try graph(), phrases = Phrases(now: now, calendar: calendar), today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), let end = calendar.date(byAdding: .day, value: Self.agendaDays, to: today) else { return DayPlan() }
        let contacts = lastContacts(graph, latest: try history.latestDirect(until: now), phrases: phrases)
        let events = events(try history.meetings(from: today, before: end), graph, contacts: contacts).filter { !($0.people.isEmpty && $0.suggestions.isEmpty) }

        func meeting(_ event: Event) throws -> DayPlan.Meeting {
            let people = event.people.compactMap(graph.person)
            // Everyone at a larger one gets a line, and a note about two of them
            // is there once.
            let each = people.count > 1 ? 1 : DayPlan.linesEach
            let lines = try people.prefix(3).reduce(into: [DayPlan.Line]()) { lines, person in
                let known = Set(lines.map(\.id))
                lines += try self.lines(about: person, graph, now: now, calendar: calendar).filter { !known.contains($0.id) }.prefix(each)
            }
            return DayPlan.Meeting(event: event, lines: lines,
                                   birthday: people.lazy.compactMap { Self.birthday(of: $0, within: DayPlan.birthdayDays, phrases) }.first)
        }
        var plan = DayPlan()
        plan.isFree = !events.contains { $0.date < tomorrow }
        plan.meetings = try daily.seeing.map(meeting)
        if let next = events.first(where: { $0.date >= tomorrow }) {
            plan.next = try events.filter { calendar.isDate($0.date, inSameDayAs: next.date) }.map(meeting)
        }
        for pick in daily.picks { if let person = graph.person(pick.id) { plan.lines[pick.id] = try lines(about: person, graph, now: now, calendar: calendar) } }
        if plan.isFree {
            // They are all on the page then.
            let shown = Set(plan.lines.values.joined().map(\.id))
            for index in plan.next.indices { plan.next[index].lines.removeAll { shown.contains($0.id) } }
        }

        // Whom you see gets their birthday there already.
        let known = Set((plan.meetings + plan.next).compactMap(\.birthday?.person))
        let dated = daily.next.compactMap { next -> DayPlan.News? in
            let isBirthday = next.id.hasPrefix("birthday:")
            guard next.reminder != nil || next.id.hasPrefix("deathday:") || isBirthday && !known.contains(next.person) else { return nil }
            return DayPlan.News(id: next.id, person: next.person, text: next.text, date: next.date, precision: .day, note: nil, end: calendar.startOfDay(for: next.date))
        }
        let seen = events.flatMap { event in event.people.map { DayOf(person: $0, day: calendar.startOfDay(for: event.date)) } }
        let taken = Set(seen + dated.map { DayOf(person: $0.person, day: $0.end) })
        plan.news = (dated + news(inNotesOf: graph, contacts: contacts, now: now, calendar: calendar).filter { $0.precision != .day || !taken.contains(DayOf(person: $0.person, day: $0.end)) })
            // Something in March comes after March 13.
            .sorted { ($0.end, $0.person, $0.id) < ($1.end, $1.person, $1.id) }
        return plan
    }

    private struct DayOf: Hashable { let person: EntityID; let day: Date }

    /// Stops showing something that a note says.
    public func dismiss(_ news: DayPlan.News) throws {
        try change { _ = try entities.edit(EntityID(.dismissal, news.id)) { $0.set(Field.until, .distantFuture as Date) } }
    }

    private static func birthday(of person: Person, within days: Int, _ phrases: Phrases) -> UpcomingBirthday? {
        guard !person.hasDied, let birthday = person.birthday else { return nil }
        let date = birthday.next(onOrAfter: phrases.now, calendar: phrases.calendar)
        guard phrases.days(from: phrases.now, to: date) <= days else { return nil }
        return UpcomingBirthday(person: person.id, name: person.name, date: date, age: birthday.year.map { phrases.calendar.component(.year, from: date) - $0 })
    }

    /// What they wrote since yesterday, then the latest notes, then what is
    /// good to know, then the notes about someone else that name them.
    private func lines(about person: Person, _ graph: PeopleGraph, now: Date, calendar: Calendar) throws -> [DayPlan.Line] {
        var lines: [DayPlan.Line] = []
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))
        let written = try history.items(with: person.identities, channels: TimelineEntry.Kind.messages.channels, directOnly: true, before: now, since: yesterday, limit: 10)
        if let message = written.filter({ $0.direction == .incoming && $0.text?.isEmpty == false }).max(by: { ($0.date, $0.id) < ($1.date, $1.id) }), let text = message.text {
            lines.append(.init(id: message.id, person: person.id, kind: .message, text: text, date: message.date))
        }
        let notes = (graph.notes[person.id] ?? []).filter { !$0.plain.isEmpty }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        func line(_ note: Note) -> DayPlan.Line { .init(id: note.id.rawValue, person: note.person, kind: .note, text: note.plain, date: note.date) }
        lines += notes.filter { $0.person == person.id }.prefix(DayPlan.linesEach).map(line)
        if let known = person.goodToKnow { lines.append(.init(id: "known:\(person.id.name)", person: person.id, kind: .goodToKnow, text: known, date: nil)) }
        lines += notes.filter { $0.person != person.id }.prefix(DayPlan.linesEach).map(line)
        return Array(lines.prefix(DayPlan.linesEach))
    }

    // MARK: What the notes say is coming

    private func news(inNotesOf graph: PeopleGraph, contacts: [EntityID: LastContact], now: Date, calendar: Calendar) -> [DayPlan.News] {
        let today = calendar.startOfDay(for: now)
        guard let oldest = calendar.date(byAdding: .day, value: -DayPlan.noteDays, to: today), let latest = calendar.date(byAdding: .day, value: DayPlan.newsDays, to: today) else { return [] }
        let titles = TitleReader(graph: graph, contacts: contacts)
        /// The same words about the same time are there once.
        struct Said: Hashable { let person: EntityID, end: Date, text: String }
        var said: Set<Said> = []
        var news: [DayPlan.News] = []
        for note in graph.allNotes where note.date >= oldest && note.date <= now && !note.text.isEmpty {
            let people = note.people.compactMap(graph.resolve)
            // "In spring" is the one after the note was written.
            for day in NoteReader(titles: titles, now: note.date, calendar: calendar).read(note.text).days where !day.isPast && day.date <= latest {
                guard let end = calendar.end(of: day), end >= today, !calendar.isDate(note.date, equalTo: day.date, toGranularity: .month) || day.precision != .month,
                      let person = graph.person(day.person.flatMap { people.contains($0) ? $0 : nil } ?? people.first), !person.hasDied else { continue }
                let on = calendar.dateComponents([.year, .month, .day], from: day.date), text = day.isLimit ? day.sentence : day.title
                // The same wherever the device is.
                let id = "news:\(note.id.name):\(on.year ?? 0)-\(on.month ?? 0)-\(on.day ?? 0)"
                guard graph.dismissals[id] == nil, said.insert(Said(person: person.id, end: end, text: text.lowercased())).inserted else { continue }
                news.append(.init(id: id, person: person.id, text: text, date: day.date, precision: day.precision, note: note.id, end: end))
            }
        }
        return news
    }
}

private extension Calendar {
    /// The last day that a day in a note can mean. Nil for a year, which says
    /// too little.
    func end(of day: NoteReading.Day) -> Date? {
        func last(_ unit: Calendar.Component, _ count: Int) -> Date? { date(byAdding: unit, value: count, to: day.date).flatMap { date(byAdding: .day, value: -1, to: $0) } }
        return switch day.precision {
        case .day: startOfDay(for: day.date)
        case .week: last(.day, 7)
        case .month: dateInterval(of: .month, for: day.date).flatMap { date(byAdding: .day, value: -1, to: $0.end) }
        case .season: last(.month, 3)
        case .year: nil
        }
    }
}

extension Phrases {
    /// "Thu", "8 Jan", "Mar", "Spring"
    public func when(_ news: DayPlan.News) -> String {
        switch news.precision {
        case .day:
            switch days(from: now, to: news.date) { case ..<1: "Today"; case ..<7: weekday(news.date); default: format(.dateTime.day().month(.abbreviated), news.date) }
        case .season:
            // As ``NoteReader`` has them.
            switch calendar.component(.month, from: news.date) { case 3: "Spring"; case 6: "Summer"; case 9: "Autumn"; default: "Winter" }
        case .week, .month, .year: format(.dateTime.month(.abbreviated), news.date)
        }
    }

    /// "Turns 40 tomorrow", "Birthday in 12 days"
    public func soon(_ birthday: UpcomingBirthday) -> String {
        let when = switch days(from: now, to: birthday.date) {
        case ..<1: "today"
        case 1: "tomorrow"
        case let days where days < 7: "on \(weekdayName(birthday.date))"
        case let days: "in \(days) days"
        }
        return (birthday.age.map { "Turns \($0) " } ?? "Birthday ") + when
    }

    /// "1 h", "45 min", or nil for something that lasts all day.
    public func length(of event: Event) -> String? { event.isAllDay ? nil : event.end.map { shortDuration($0.timeIntervalSince(event.date)) } }
}
