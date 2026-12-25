#if os(iOS)
import Foundation
import PeopleKit
import UserNotifications

/// One quiet notification a morning, only on days with someone new or with a
/// reminder, and one after a meeting to write something down. They are planned
/// a week ahead on this iPhone, so nothing has to reach a server.
enum DailyReminder {
    nonisolated static let hour = 9
    nonisolated static let days = 7
    /// The system keeps 64 in all.
    nonisolated static let mostMeetings = 40
    nonisolated static let eventKey = "event"
    nonisolated static let nothing = "nothing"
    private nonisolated static let meeting = "meeting"
    private static var planning: Task<Void, Never>?

    static var meetingCategory: UNNotificationCategory {
        UNNotificationCategory(identifier: meeting, actions: [
            UNNotificationAction(identifier: "write", title: "Write a note", options: .foreground),
            UNNotificationAction(identifier: nothing, title: "Nothing"),
        ], intentIdentifiers: [])
    }

    /// Plans the week again after something changed.
    static func reschedule(store: PeopleStore, asksAfterMeetings: Bool) {
        planning?.cancel()
        planning = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let now = Date()
            let plans = await Task.detached { ((try? mornings(store: store, from: now)) ?? []) + (asksAfterMeetings ? (try? meetings(store: store, from: now)) ?? [] : []) }.value
            guard !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            // Asked only once there is something to remind about.
            if !plans.isEmpty { guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return } }
            let planned = await center.pendingNotificationRequests().map(\.identifier)
            guard !Task.isCancelled else { return }
            center.removePendingNotificationRequests(withIdentifiers: planned)
            for plan in plans {
                let content = UNMutableNotificationContent()
                (content.title, content.body) = (plan.title, plan.body)
                if let event = plan.event { (content.categoryIdentifier, content.userInfo) = (meeting, [eventKey: event]) }
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: plan.date)
                try? await center.add(UNNotificationRequest(identifier: plan.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
            }
        }
    }

    nonisolated struct Plan: Sendable {
        var id: String
        var date: Date
        var title: String
        var body: String
        var event: String?
    }

    /// Whom to get in touch with, on days with someone who wasn't up the day
    /// before. A reminder is new on its day whoever it is about, comes first,
    /// and is there as well when Today has no room for it.
    nonisolated static func mornings(store: PeopleStore, from now: Date, calendar: Calendar = .current) throws -> [Plan] {
        let graph = try store.graph()
        var known: Set<String> = []
        func key(_ nudge: Nudge) -> String { nudge.reminder?.rawValue ?? nudge.person.rawValue }
        var plans: [Plan] = []
        for day in 0...days {
            guard let start = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: now)),
                  let morning = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start) else { continue }
            let daily = try store.daily(now: max(now, morning))
            let all = daily.picks.filter { $0.state == .open }.map(\.nudge) + daily.waiting.filter { $0.reminder != nil }
            let nudges = all.filter { $0.reminder != nil } + all.filter { $0.reminder == nil }
            let isNew = nudges.contains { !known.contains(key($0)) }
            known = Set(nudges.map(key))
            // Early in the day, this morning's haven't been shown yet.
            guard morning > now, isNew, let first = nudges.first else { continue }
            let names = nudges.compactMap { graph.person($0.person)?.firstName }
            let why = first.kind == .keepInTouch ? first.detail.prefix(1).lowercased() + first.detail.dropFirst() : first.title
            plans.append(Plan(id: "morning-\(day)", date: morning, title: names.formatted(.list(type: .and)), body: first.reminder != nil ? first.title : names.count > 1 ? "\(names[0]) first: \(why)" : sentence(why)))
        }
        return plans
    }

    /// Right after everything in the calendar with someone you know.
    nonisolated static func meetings(store: PeopleStore, from now: Date, calendar: Calendar = .current) throws -> [Plan] {
        var plans: [Plan] = []
        for day in 0..<days {
            guard let start = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: now)) else { continue }
            for event in try store.daily(now: max(now, start)).seeing {
                // Not after what is on every day.
                guard !event.isAllDay, let end = event.end, end > now, !event.people.isEmpty, event.recurrence != .daily else { continue }
                plans.append(Plan(id: "meeting-\(event.id)", date: end, title: event.title, body: "What do you want to remember?", event: event.id))
            }
        }
        return Array(plans.sorted { $0.date < $1.date }.prefix(mostMeetings))
    }
}

extension AppModel {
    /// Does what was tapped on a notification about a meeting.
    func answer(_ answer: AppDelegate.Answer) async {
        let store = store, now = now
        let found = await Task.detached { (try? store.digest(now: now).nudges.filter { $0.kind == .afterMeeting && $0.id.hasPrefix("meeting:\(answer.event):") }) ?? [] }.value
        guard answer.writes else {
            perform { for nudge in found { try store.dismiss(nudge, at: now) } }
            return
        }
        guard let event = await event(answer.event), !event.people.isEmpty else { return }
        open(NoteDraft(.meeting(event.title), about: event.people, on: event.date))
    }
}
#endif
