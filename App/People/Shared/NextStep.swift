import PeopleKit
import SwiftUI

/// The next thing with someone, in the table and on their page.
nonisolated struct NextStep: Sendable, Hashable {
    let text: String
    /// Nil for what can happen any time from now on.
    let date: Date?

    /// One for everyone who has any: what is due, then what comes first. How
    /// long it has been is shown elsewhere.
    static func all(in digest: Digest, _ daily: Daily) -> [EntityID: NextStep] {
        var steps: [EntityID: NextStep] = [:]
        for nudge in digest.nudges where nudge.kind != .keepInTouch && steps[nudge.person] == nil {
            steps[nudge.person] = nudge.kind == .birthday ? NextStep(text: "Birthday", date: nudge.date) : NextStep(text: nudge.title, date: nil)
        }
        for event in daily.seeing { for person in event.people where steps[person] == nil { steps[person] = NextStep(text: event.title, date: event.date) } }
        for next in daily.next where steps[next.person] == nil && !next.id.hasPrefix("touch:") { steps[next.person] = NextStep(text: next.text, date: next.date) }
        return steps
    }
}
