import Foundation

/// Whom to get in touch with today, and what else is on.
///
/// The people are worked out from how things were in the morning, so every
/// device shows the same ones, and they stay while they are ticked off.
public struct Daily: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case open, done
        /// Put off until another day.
        case later
    }

    public struct Pick: Identifiable, Sendable, Equatable {
        /// Why today.
        public let nudge: Nudge
        public let state: State
        public var id: EntityID { nudge.person }
    }

    /// Everyone to get in touch with today: up to ``limit``, and whoever else
    /// has something that can't wait for a free day.
    public var picks: [Pick] = []
    /// Today's events with people, without those that are over.
    public var seeing: [Event] = []
    /// Meetings that nobody wrote anything about.
    public var missingNotes: [Nudge] = []
    /// What comes after today, soonest first, one line for each person and day.
    public var next: [UpcomingNudge] = []

    public init() {}

    /// Few enough to do them all. Reminders, birthdays and death days of today
    /// go beyond it.
    public static let limit = 3
    /// Nobody has to call someone they see this soon.
    static let seeingDays = 3
    static let nextDays = 30

    /// The next one to get in touch with.
    public var current: Pick? { picks.first { $0.state == .open } }
    public var doneCount: Int { picks.count { $0.state == .done } }

    /// The next one to get in touch with after someone in the row, or else the first.
    public func next(after id: EntityID) -> Pick? {
        guard let index = picks.firstIndex(where: { $0.id == id }) else { return current }
        return picks[(index + 1)...].first { $0.state == .open } ?? current
    }

    /// Whether someone was ticked off or put off.
    public func hasSettled(_ id: EntityID, since before: Daily) -> Bool {
        func state(_ daily: Daily) -> State? { daily.picks.first { $0.id == id }?.state }
        return state(before) == .open && state(self) != .open && state(self) != nil
    }
}

extension PeopleStore {
    public func daily(now: Date = Date(), calendar: Calendar = .current) throws -> Daily {
        let graph = try graph(), morning = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: morning), let soon = calendar.date(byAdding: .day, value: Daily.seeingDays, to: morning),
              let end = calendar.date(byAdding: .day, value: Self.agendaDays, to: morning) else { return Daily() }
        let engine = try nudgeEngine(graph, now: now, calendar: calendar), morningEngine = try nudgeEngine(graph, now: now, calendar: calendar, asOf: morning)
        let current = engine.digest(), before = morningEngine.digest()
        let events = events(try history.meetings(from: morning, before: end), graph, contacts: engine.lastContact)
        let seen = Set(events.filter { $0.date < soon }.flatMap(\.people))

        var daily = Daily()
        let isOpen = Set(current.nudges.map(\.id))
        func state(_ nudge: Nudge) -> Daily.State {
            if let until = graph.dismissals[nudge.id], until > now { return until == .distantFuture ? .done : .later }
            guard isOpen.contains(nudge.id) else { return .done }
            // A birthday stays one after you wrote.
            return nudge.kind == .birthday && engine.lastContact[nudge.person].map { $0.date >= morning } ?? false ? .done : .open
        }
        // What has a day or was said counts more than how long it has been, and
        // so does a day that they were put off to.
        var reasons: [EntityID: Nudge] = [:]
        let cameBack = Set(before.nudges.map(\.id).filter(morningEngine.hasComeBack))
        for nudge in before.nudges where nudge.kind != .afterMeeting && (nudge.kind != .keepInTouch || cameBack.contains(nudge.id)) {
            if let known = reasons[nudge.person], known.kind.weight <= nudge.kind.weight { continue }
            reasons[nudge.person] = nudge
        }
        func weight(_ nudge: Nudge) -> Int { cameBack.contains(nudge.id) ? Nudge.Kind.promise.weight : nudge.kind.weight }
        let timed = reasons.values.sorted { (weight($0), $0.date, $0.id) < (weight($1), $1.date, $1.id) }
        func overdue(_ nudge: Nudge) -> Double {
            let days = graph.person(nudge.person)?.intervalDays ?? 1
            return Double(engine.phrases.days(from: nudge.date, to: now)) / Double(days)
        }
        let silent = before.nudges.filter { $0.kind == .keepInTouch && reasons[$0.person] == nil && !seen.contains($0.person) }.sorted { (overdue($1), $0.id) < (overdue($0), $1.id) }
        // The longest silence is always among them, or it would never be broken.
        let places = silent.isEmpty ? Daily.limit : Daily.limit - 1
        var picks = silent.prefix(1) + timed.prefix(places) + timed.dropFirst(places).filter { $0.isForToday || cameBack.contains($0.id) }
        picks += silent.dropFirst().prefix(max(0, Daily.limit - picks.count))
        daily.picks = picks.map { Daily.Pick(nudge: $0, state: state($0)) }

        let picked = Set(picks.map(\.person))
        daily.seeing = events.filter { $0.date < tomorrow && ($0.isAllDay || ($0.end ?? $0.date) > now) && !($0.people.isEmpty && $0.suggestions.isEmpty) }
        daily.missingNotes = current.nudges.filter { $0.kind == .afterMeeting }.sorted { ($0.date, $1.id) > ($1.date, $0.id) }

        let last = calendar.date(byAdding: .day, value: Daily.nextDays, to: morning) ?? end
        let ahead = events.filter { $0.date >= tomorrow }.flatMap { event in
            event.people.map { UpcomingNudge(id: "event:\(event.id):\($0.name)", person: $0, date: event.date, text: event.title, event: event.id) }
        }
        // Someone who is up today has no due date after that.
        let nudges = current.upcoming.filter { $0.date <= last && !($0.id.hasPrefix("touch:") && (picked.contains($0.person) || seen.contains($0.person))) }
        daily.next = (nudges + ahead).sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        return daily
    }

    /// The latest note about someone you see today, to have it in mind.
    public func noteToRecall(for daily: Daily) throws -> (event: Event, note: Note)? {
        let graph = try graph()
        for event in daily.seeing {
            let notes = event.people.flatMap { graph.notes[$0] ?? [] }.filter { !$0.text.isEmpty }
            if let note = notes.max(by: { ($0.date, $0.id) < ($1.date, $1.id) }) { return (event, note) }
        }
        return nil
    }
}

private extension Nudge {
    /// Whether it can't wait for a day with fewer people.
    var isForToday: Bool { reminder != nil || kind == .birthday || kind == .remembrance }
}

private extension Nudge.Kind {
    /// The lower, the sooner it has to be done.
    var weight: Int {
        switch self {
        case .promise: 0
        case .birthday, .remembrance: 1
        case .plan: 2
        case .replyOwed: 3
        case .keepInTouch: 4
        case .afterMeeting: 5
        }
    }
}
