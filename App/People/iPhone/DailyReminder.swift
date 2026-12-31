#if os(iOS)
import Foundation
import PeopleKit
import UserNotifications

/// Quiet notifications in the morning, one for whom to get in touch with and
/// one for each birthday and reminder, and one after a meeting to write
/// something down. They are planned a week ahead on this iPhone, so nothing has
/// to reach a server.
enum DailyReminder {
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
    static func reschedule(store: PeopleStore, kinds: Set<Notice.Kind>) {
        planning?.cancel()
        planning = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let now = Date()
            // What is planned stays when the store can't be read.
            guard let plans = await Task.detached(operation: { try? store.notices(kinds, from: now) }).value, !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            // Asked only once there is something to remind about.
            if !plans.isEmpty { guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return } }
            let planned = await center.pendingNotificationRequests().map(\.identifier)
            guard !Task.isCancelled else { return }
            center.removePendingNotificationRequests(withIdentifiers: planned)
            for plan in plans {
                let content = UNMutableNotificationContent()
                (content.title, content.body, content.threadIdentifier) = (plan.title, plan.body, plan.kind.rawValue)
                if let event = plan.event { (content.categoryIdentifier, content.userInfo) = (meeting, [eventKey: event]) }
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: plan.date)
                try? await center.add(UNNotificationRequest(identifier: plan.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
            }
        }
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
        guard let event = try? await event(answer.event), !event.people.isEmpty else { return }
        open(NoteDraft(.meeting(event.title), about: event.people, on: event.date))
    }
}
#endif
