#if os(iOS)
import Foundation
import PeopleKit
import UserNotifications

/// One quiet notification a morning, only on days with something new. They are
/// planned a week ahead on this iPhone, so nothing has to reach a server.
enum DailyReminder {
    nonisolated static let hour = 9
    nonisolated static let days = 7
    private static var planning: Task<Void, Never>?

    /// Plans the week again after something changed.
    static func reschedule(store: PeopleStore) {
        planning?.cancel()
        planning = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let plans = await Task.detached { (try? plan(store: store, from: Date())) ?? [] }.value
            guard !Task.isCancelled else { return }
            let centre = UNUserNotificationCenter.current()
            // Asked only once there is something to remind about.
            if !plans.isEmpty { guard (try? await centre.requestAuthorization(options: [.alert, .sound])) == true else { return } }
            centre.removePendingNotificationRequests(withIdentifiers: (0...days).map { "morning-\($0)" })
            for (index, plan) in plans.enumerated() {
                let content = UNMutableNotificationContent()
                content.title = plan.titles[0]
                let others = plan.titles.count - 1
                content.body = others == 0 ? "" : others == 1 ? plan.titles[1] : "And \(others) more today"
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: plan.date)
                try? await centre.add(UNNotificationRequest(identifier: "morning-\(index)", content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
            }
        }
    }

    nonisolated struct Plan: Sendable {
        var date: Date
        var titles: [String]
    }

    nonisolated static func plan(store: PeopleStore, from now: Date, calendar: Calendar = .current) throws -> [Plan] {
        var known = Set(try store.digest(now: now).nudges.map(\.id))
        var plans: [Plan] = []
        for day in 0...days {
            guard let start = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: now)),
                  let morning = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start) else { continue }
            // Early in the day, this morning's list hasn't been shown yet.
            if morning <= now { continue }
            let nudges = try store.digest(now: morning).nudges
            let fresh = day == 0 ? nudges : nudges.filter { !known.contains($0.id) }
            known.formUnion(nudges.map(\.id))
            if !fresh.isEmpty { plans.append(Plan(date: morning, titles: fresh.map(\.title))) }
        }
        return plans
    }
}
#endif
