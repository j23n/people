import Foundation

/// A notification that this device plans ahead.
public struct Notice: Identifiable, Sendable, Equatable {
    /// Each can be turned off on its own.
    public enum Kind: String, CaseIterable, Sendable {
        /// Whom to write to or call, in one for the whole day.
        case getInTouch
        /// One for each birthday, and for each day to remember someone who died.
        case birthdays
        /// One for each reminder, on its day.
        case reminders
        /// Asks for a note after a meeting.
        case meetings
    }

    public let id: String
    public let kind: Kind
    public let date: Date
    public let title: String
    public let body: String
    /// The meeting to write about.
    public var event: String?

    public static let hour = 9
    public static let days = 7
    /// The system keeps 64 in all: these, and one a day to get in touch.
    static let mostMeetings = 40
    static let mostSpecific = 64 - mostMeetings - (days + 1)
}

extension Nudge.Kind {
    var notice: Notice.Kind {
        switch self {
        case .keepInTouch, .plan, .replyOwed: .getInTouch
        case .birthday, .remembrance: .birthdays
        case .promise: .reminders
        case .afterMeeting: .meetings
        }
    }
}

extension PeopleStore {
    /// The notifications of these kinds for the week from `now`.
    public func notices(_ kinds: Set<Notice.Kind>, from now: Date = Date(), calendar: Calendar = .current) throws -> [Notice] {
        var notices: [Notice] = []
        if kinds.contains(.getInTouch) { notices += try getInTouch(from: now, calendar: calendar) }
        let specific = kinds.intersection([.birthdays, .reminders])
        if !specific.isEmpty { notices += try self.specific(specific, from: now, calendar: calendar) }
        if kinds.contains(.meetings) { notices += try meetings(from: now, calendar: calendar) }
        return notices
    }

    /// The mornings of the week, and when to look at what is up: today's may be
    /// over. The first one is yesterday's, so that what was up then isn't new.
    private func mornings(from now: Date, calendar: Calendar) -> [(day: Int, date: Date, time: Date)] {
        (-1...Notice.days).compactMap { day in
            guard let start = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: now)),
                  let morning = calendar.date(bySettingHour: Notice.hour, minute: 0, second: 0, of: start) else { return nil }
            return (day, morning, day == 0 ? max(now, morning) : morning)
        }
    }

    /// Whom to get in touch with, on days with someone who wasn't up the day before.
    private func getInTouch(from now: Date, calendar: Calendar) throws -> [Notice] {
        let graph = try graph()
        var known: Set<EntityID> = [], notices: [Notice] = []
        for (day, morning, time) in mornings(from: now, calendar: calendar) {
            let nudges = try daily(now: time, calendar: calendar).picks.filter { $0.state == .open && $0.nudge.kind.notice == .getInTouch }.map(\.nudge)
            let isNew = nudges.contains { !known.contains($0.person) }
            known = Set(nudges.map(\.person))
            guard morning > now, isNew, let first = nudges.first else { continue }
            let names = nudges.compactMap { graph.person($0.person)?.firstName }
            let why = first.kind == .keepInTouch ? first.detail.prefix(1).lowercased() + first.detail.dropFirst() : first.title
            let body = names.count > 1 ? "\(names[0]) first: \(why)" : why.prefix(1).uppercased() + why.dropFirst()
            notices.append(Notice(id: "touch-\(day)", kind: .getInTouch, date: morning, title: names.formatted(.list(type: .and)), body: body))
        }
        return notices
    }

    /// One for everything that has a day, on the first morning it is up. It
    /// is there as well when their card on Today is about something else.
    private func specific(_ kinds: Set<Notice.Kind>, from now: Date, calendar: Calendar) throws -> [Notice] {
        let graph = try graph()
        var known: Set<String> = [], notices: [Notice] = []
        for (day, morning, time) in mornings(from: now, calendar: calendar) {
            let nudges = try digest(now: time, calendar: calendar).nudges.filter { kinds.contains($0.kind.notice) }
            for nudge in nudges where morning > now && !known.contains(nudge.id) {
                // You already wrote on the birthday itself.
                if nudge.kind == .birthday, nudge.date <= time, let last = try lastContact(nudge.person, now: now), last.date >= calendar.startOfDay(for: time) { continue }
                let body = nudge.kind == .promise ? graph.person(nudge.person)?.name ?? "" : nudge.detail
                notices.append(Notice(id: "\(nudge.id)-\(day)", kind: nudge.kind.notice, date: morning, title: nudge.title, body: body))
            }
            known = Set(nudges.map(\.id))
        }
        return Array(notices.prefix(Notice.mostSpecific))
    }

    /// Right after everything in the calendar with someone you know.
    private func meetings(from now: Date, calendar: Calendar) throws -> [Notice] {
        var notices: [Notice] = []
        for day in 0..<Notice.days {
            guard let start = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: now)) else { continue }
            for event in try daily(now: max(now, start), calendar: calendar).seeing {
                // Not after what is on every day.
                guard !event.isAllDay, let end = event.end, end > now, !event.people.isEmpty, event.recurrence != .daily else { continue }
                notices.append(Notice(id: "meeting-\(event.id)", kind: .meetings, date: end, title: event.title, body: "What do you want to remember?", event: event.id))
            }
        }
        return Array(notices.sorted { $0.date < $1.date }.prefix(Notice.mostMeetings))
    }
}
