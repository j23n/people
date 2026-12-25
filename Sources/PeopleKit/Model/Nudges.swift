import Foundation

/// A reason to get in touch with someone, stated as a fact.
public struct Nudge: Identifiable, Sendable, Hashable {
    public enum Kind: Int, Sendable, Comparable {
        case plan, promise, replyOwed, birthday
        /// The birthday or the death day of someone who died.
        case remembrance
        case keepInTouch, afterMeeting
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Action: Sendable, Hashable { case pickDate, write, call, addNote, markDone }

    /// Changes whenever the situation does, so putting off one nudge doesn't
    /// silence the next one.
    public let id: String
    public let kind: Kind
    public let person: EntityID
    public let title: String
    public let detail: String
    public let action: Action
    public let date: Date
    public var reminder: EntityID?
    /// Whom to write to instead of someone who died.
    public var others: [EntityID] = []
}

/// Something that will become a nudge on a later day.
public struct UpcomingNudge: Identifiable, Sendable, Hashable {
    public let id: String
    public let person: EntityID
    public let date: Date
    public let text: String
    /// Set for reminders, which can be ticked off early.
    public var reminder: EntityID?
    /// Set for calendar events.
    public var event: String?
}

public struct Digest: Sendable, Equatable {
    public var nudges: [Nudge] = []
    public var upcoming: [UpcomingNudge] = []
    public init() {}
}

/// Works out who to contact from the timeline alone. A nudge isn't stored
/// anywhere: it disappears once the thing that caused it no longer holds.
struct NudgeEngine {
    /// How long a question may wait before it counts as unanswered.
    static let replyAfterDays = 2
    /// How long a suggested plan stays relevant.
    static let planDays = 45
    static let meetingDays = 3
    static let upcomingDays = 60

    let graph: PeopleGraph
    let phrases: Phrases
    /// The latest contact per person, from any source.
    let lastContact: [EntityID: LastContact]
    /// Recent direct items with people whose messages may be read, newest first.
    let readable: [EntityID: [(HistoryItem, MessageSignal)]]
    let recentMeetings: [EntityID: HistoryItem]
    /// Set to see what there was to do before anything was done today.
    var morning: Date?

    private var now: Date { phrases.now }
    private var calendar: Calendar { phrases.calendar }
    private var today: Date { calendar.startOfDay(for: now) }

    func digest() -> Digest {
        var digest = Digest()
        for person in graph.people.values {
            for nudge in nudges(for: person) where !isDismissed(nudge.id) { digest.nudges.append(nudge) }
            digest.upcoming += upcoming(for: person)
        }
        digest.nudges.sort { ($0.kind, $0.date, $0.id) < ($1.kind, $1.date, $1.id) }
        digest.upcoming.sort { ($0.date, $0.id) < ($1.date, $1.id) }
        return digest
    }

    private func isDismissed(_ id: String) -> Bool {
        guard let until = graph.dismissals[id], until > now else { return false }
        return !wasToday(graph.dismissedAt[id])
    }

    private func wasToday(_ date: Date?) -> Bool { morning.map { morning in date.map { $0 >= morning } ?? false } ?? false }

    /// Whether a reminder is still to be done. One to talk again has done its
    /// job once you talked, unless that was closer to when it was made.
    private func isOpen(_ reminder: Reminder, _ person: Person) -> Bool {
        guard reminder.doneAt == nil || wasToday(reminder.doneAt), !wasToday(reminder.createdAt) || calendar.startOfDay(for: reminder.date) > today else { return false }
        if person.hasDied, reminder.source == Reminder.talk { return false }
        guard reminder.source == Reminder.talk, let made = reminder.createdAt, let last = lastContact[person.id]?.date else { return true }
        return last < made.addingTimeInterval(reminder.date.timeIntervalSince(made) / 2)
    }

    func nudges(for person: Person) -> [Nudge] {
        var result: [Nudge] = []
        let name = person.firstName
        let last = lastContact[person.id]

        for reminder in graph.reminders[person.id] ?? [] where isOpen(reminder, person) && calendar.startOfDay(for: reminder.date) <= today {
            result.append(Nudge(id: "reminder:\(reminder.id.name)", kind: .promise, person: person.id, title: reminder.title,
                                detail: "Reminder for \(phrases.days(from: reminder.date, to: now) < 2 ? relative(reminder.date) : phrases.long(reminder.date))", action: .markDone, date: reminder.date, reminder: reminder.id))
        }

        guard !person.hasDied else { return result + remembrances(of: person) }

        if let birthday = person.birthday {
            let date = birthday.next(onOrAfter: now, calendar: calendar)
            let away = phrases.days(from: now, to: date)
            if away <= person.birthdayLeadDays {
                let when = when(date)
                let age = birthday.year.map { calendar.component(.year, from: date) - $0 }
                let title = age.map { "\(name) turns \($0) \(when)" } ?? "\(possessive(name)) birthday is \(when)"
                let detail = last.map { phrases.since($0.date) } ?? "No contact yet"
                result.append(Nudge(id: "birthday:\(person.id.name):\(calendar.component(.year, from: date))", kind: .birthday,
                                    person: person.id, title: title, detail: detail, action: .write, date: date))
            }
        }

        let messages = readable[person.id] ?? []
        // Answering a suggestion settles the message it came from as well.
        let reminded = Set((graph.reminders[person.id] ?? []).filter { !wasToday($0.createdAt) }.compactMap(\.source))
        func isHandled(_ item: HistoryItem) -> Bool { reminded.contains(item.id) || isDismissed("plan:\(item.id)") }
        if let (item, signal) = messages.first(where: { $0.1.plan != nil && phrases.days(from: $0.0.date, to: now) <= Self.planDays }),
           let plan = signal.plan, !isHandled(item), !hasMet(person, since: item.date) {
            let who = item.direction == .outgoing ? "You" : name
            result.append(Nudge(id: "plan:\(item.id)", kind: .plan, person: person.id, title: "Plan \(plan.activity) with \(name)",
                                detail: "\(who) suggested \(plan.time ?? "it on \(phrases.long(item.date))")",
                                action: .pickDate, date: item.date))
        } else if let (item, signal) = messages.first, item.direction == .incoming, signal.asksForAnswer, !isHandled(item),
                  last.map({ $0.date <= item.date }) ?? true, phrases.days(from: item.date, to: now) >= Self.replyAfterDays {
            result.append(Nudge(id: "reply:\(item.id)", kind: .replyOwed, person: person.id, title: "Answer \(name)",
                                detail: "\(name) asked you something on \(phrases.long(item.date))", action: .write, date: item.date))
        }

        if let due = dueDate(person), due <= today {
            let detail = last.map { phrases.since($0.date) } ?? "No contact yet"
            result.append(Nudge(id: "touch:\(person.id.name):\(last.map { Int($0.date.timeIntervalSince1970) } ?? 0)", kind: .keepInTouch,
                                person: person.id, title: "Catch up with \(name)", detail: detail, action: .call, date: due))
        }

        // A note has a day, but its time is only when it was written.
        if let meeting = recentMeetings[person.id], phrases.days(from: meeting.date, to: now) <= Self.meetingDays, end(of: meeting) <= now,
           !(graph.notes[person.id] ?? []).contains(where: { phrases.days(from: meeting.date, to: $0.date) >= 0 }) {
            result.append(Nudge(id: "meeting:\(meeting.id):\(person.id.name)", kind: .afterMeeting, person: person.id,
                                title: "Add a note about \(name)", detail: "\(meeting.title ?? "Meeting"), \(lowercasedFirst(phrases.ago(meeting.date)))",
                                action: .addNote, date: meeting.date))
        }
        return result
    }

    /// The days on which to think of someone who died, and of the people who
    /// were close to them.
    private func remembrances(of person: Person) -> [Nudge] {
        let days = days(of: person).filter { phrases.days(from: now, to: $0.date) <= person.birthdayLeadDays }
        guard !days.isEmpty else { return [] }
        let others = graph.whoKnew(person)
        let names = others.prefix(3).map(\.firstName).formatted(.list(type: .or, width: .standard).locale(phrases.locale))
        return days.map { day in
            let when = when(day.date), name = person.firstName
            let title = switch (day.isBirthday, day.years) {
            case let (true, years?): "\(name) would have turned \(years) \(when)"
            case (true, nil): "\(possessive(name)) birthday is \(when)"
            case let (false, years?): "\(name) died \(phrases.years(years)) ago \(when)"
            case (false, nil): "The day \(name) died is \(when)"
            }
            return Nudge(id: "\(day.isBirthday ? "birthday" : "deathday"):\(person.id.name):\(calendar.component(.year, from: day.date))", kind: .remembrance, person: person.id,
                         title: title, detail: "A good day to write to \(others.isEmpty ? "those close to them" : names)", action: .markDone, date: day.date, others: others.map(\.id))
        }
    }

    /// The next birthday and death day of someone who died, and how many years
    /// it will have been, when that is known.
    private func days(of person: Person) -> [(isBirthday: Bool, date: Date, years: Int?)] {
        [(true, person.birthday), (false, person.deathday)].compactMap { isBirthday, day in
            guard let day else { return nil }
            let date = day.next(onOrAfter: now, calendar: calendar), years = day.year.map { calendar.component(.year, from: date) - $0 }
            // The day itself isn't one to remember yet.
            return years.map { $0 > 0 } ?? true ? (isBirthday, date, years) : nil
        }
    }

    /// When a keep-in-touch interval runs out. Nil without an interval, or when
    /// there has never been any contact to count from. A day you picked to talk
    /// again counts instead.
    func dueDate(_ person: Person) -> Date? {
        guard !(graph.reminders[person.id] ?? []).contains(where: { $0.source == Reminder.talk && isOpen($0, person) }), let interval = person.intervalDays, let last = lastContact[person.id] else { return nil }
        return calendar.date(byAdding: .day, value: interval, to: calendar.startOfDay(for: last.date))
    }

    private func upcoming(for person: Person) -> [UpcomingNudge] {
        guard let limit = calendar.date(byAdding: .day, value: Self.upcomingDays, to: today) else { return [] }
        var result: [UpcomingNudge] = []
        if let due = dueDate(person), due > today, due <= limit {
            result.append(.init(id: "touch:\(person.id.name)", person: person.id, date: due,
                                text: "\(phrases.span(days: phrases.days(from: lastContact[person.id]?.date ?? now, to: due))) since you talked"))
        }
        for day in person.hasDied ? days(of: person) : [] where phrases.days(from: now, to: day.date) > person.birthdayLeadDays && day.date <= limit {
            let text = day.isBirthday ? day.years.map { "Would have turned \($0)" } ?? "Birthday" : day.years.map { "Died \(phrases.years($0)) ago" } ?? "Death day"
            result.append(.init(id: "\(day.isBirthday ? "birthday" : "deathday"):\(person.id.name)", person: person.id, date: day.date, text: text))
        }
        if !person.hasDied, let date = person.birthday?.next(onOrAfter: now, calendar: calendar), phrases.days(from: now, to: date) > person.birthdayLeadDays, date <= limit {
            result.append(.init(id: "birthday:\(person.id.name)", person: person.id, date: date,
                                text: person.birthday?.year.map { "Turns \(calendar.component(.year, from: date) - $0)" } ?? "Birthday"))
        }
        for reminder in graph.reminders[person.id] ?? [] where isOpen(reminder, person) && reminder.date > now && reminder.date <= limit
            && calendar.startOfDay(for: reminder.date) > today {
            result.append(.init(id: reminder.id.rawValue, person: person.id, date: reminder.date, text: reminder.title, reminder: reminder.id))
        }
        return result
    }

    private func hasMet(_ person: Person, since date: Date) -> Bool {
        (graph.notes[person.id] ?? []).contains { $0.channel != nil && $0.date > date } || (recentMeetings[person.id].map { $0.date > date } ?? false)
    }

    private func end(of item: HistoryItem) -> Date { item.date.addingTimeInterval(item.duration ?? 0) }
    private func possessive(_ name: String) -> String { name + "’s" }
    private func lowercasedFirst(_ text: String) -> String { text.prefix(1).lowercased() + text.dropFirst() }

    private func when(_ date: Date) -> String {
        switch phrases.days(from: now, to: date) { case 0: "today"; case 1: "tomorrow"; default: "on \(phrases.long(date))" }
    }

    private func relative(_ date: Date) -> String {
        switch phrases.days(from: date, to: now) {
        case 0: "today"
        case 1: "yesterday"
        default: "on \(phrases.long(date))"
        }
    }
}

/// The most recent contact with someone, whatever recorded it.
public struct LastContact: Sendable, Hashable {
    public let date: Date
    /// What to show for it, such as the message text or "Phone call".
    public let headline: String
    public let channel: Channel
}
