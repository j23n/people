import Foundation

/// Something in the calendar.
public struct Event: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let place: String?
    public let date: Date
    public let end: Date?
    public let isAllDay: Bool
    /// The people you know who are invited.
    public let people: [EntityID]
    /// The last contact with the first of them before it.
    public let lastContact: LastContact?
    /// The latest note about the first of them.
    public let note: String?
}

public struct UpcomingBirthday: Identifiable, Sendable, Hashable {
    public let person: EntityID
    public let name: String
    public let date: Date
    /// How old they get, when the year is known.
    public let age: Int?
    public var id: EntityID { person }
}

/// What is ahead and what just happened. What to do about it is in `Digest`.
public struct Agenda: Sendable, Equatable {
    /// From today on, for a week.
    public var events: [Event] = []
    /// Everyone's, soonest first.
    public var birthdays: [UpcomingBirthday] = []
    /// Since yesterday morning.
    public var recent: [TimelineEntry] = []
    public init() {}
}

extension PeopleStore {
    public static let agendaDays = 7

    public func agenda(now: Date = Date(), calendar: Calendar = .current) throws -> Agenda {
        let graph = try graph()
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: Self.agendaDays, to: today) ?? today
        let contacts = lastContacts(graph, latest: try history.latestDirect(until: now), phrases: Phrases(now: now, calendar: calendar))
        var agenda = Agenda()
        agenda.events = try history.meetings(from: today, before: end).map { item in
            var people: [EntityID] = []
            for identity in item.participants { if let owner = graph.owner(of: identity), !people.contains(owner) { people.append(owner) } }
            return Event(id: item.id, title: item.title ?? "Meeting", place: item.text, date: item.date, end: item.duration.map(item.date.addingTimeInterval),
                         isAllDay: item.duration == nil, people: people, lastContact: people.first.flatMap { contacts[$0] },
                         note: people.first.flatMap { graph.notes[$0]?.filter { !$0.text.isEmpty }.max { $0.date < $1.date }?.text })
        }
        agenda.birthdays = graph.people.values.compactMap { person in
            person.birthday.map { birthday in
                let date = birthday.next(onOrAfter: now, calendar: calendar)
                return UpcomingBirthday(person: person.id, name: person.name, date: date, age: birthday.year.map { calendar.component(.year, from: date) - $0 })
            }
        }.sorted { ($0.date, $0.name) < ($1.date, $1.name) }
        agenda.recent = try log(since: calendar.date(byAdding: .day, value: -1, to: today), now: now, calendar: calendar).entries
        return agenda
    }

    /// How often you were in touch this year, such as "55 messages, 3 emails".
    public func contactThisYear(_ subject: PersonSummary.Subject, now: Date = Date(), calendar: Calendar = .current) throws -> String {
        let graph = try graph()
        guard let (identities, _) = Self.participant(subject, in: graph), let start = calendar.dateInterval(of: .year, for: now)?.start else { return "" }
        var counts: [TimelineEntry.Kind: Int] = [:]
        for (channel, count) in try history.counts(with: identities, since: start, until: now) { counts[.init(channel), default: 0] += count }
        if case let .person(id) = subject, let id = graph.resolve(id) {
            for note in graph.notes[id] ?? [] where note.date >= start && note.date <= now { if let channel = note.channel { counts[.init(channel), default: 0] += 1 } }
        }
        let nouns: [(TimelineEntry.Kind, String)] = [(.messages, "message"), (.email, "email"), (.call, "call"), (.met, "meeting")]
        let parts = nouns.compactMap { kind, noun in counts[kind].map { "\($0) \(noun)\($0 == 1 ? "" : "s")" } }
        return parts.isEmpty ? "Nothing this year" : parts.joined(separator: ", ") + " this year"
    }
}
