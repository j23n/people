import PeopleKit
import SwiftUI

/// The places any screen can lead to.
enum Route: Hashable {
    case subject(PersonSummary.Subject)
    /// Everything with someone.
    case history(PersonSummary.Subject)
    case review

    static func person(_ id: EntityID) -> Route { .subject(.person(id)) }
}

#if os(macOS)
/// Where the window is.
@Observable
final class Navigator {
    enum Place: Hashable { case today, people, log, review, accounts, sync, settings }

    var place: Place? = .today { didSet { if place != oldValue { history = nil } } }
    /// Shown beside the list of people, or beside the ones to review.
    var selected: PersonSummary.Subject?
    var event: OpenedEvent?
    var history: PersonSummary.Subject?

    func open(_ route: Route) {
        switch route {
        case let .subject(subject):
            selected = subject
            if case .unnamed = subject { place = .review } else { place = .people }
            if history != subject { history = nil }
        case let .history(subject): history = subject
        case .review: place = .review
        }
    }

    /// Goes from a number to the person it turned out to be.
    func replace(with person: EntityID) { open(.person(person)) }
    /// Goes back from someone who is no longer listed.
    func leave() { (selected, history) = (nil, nil) }
}
#else
/// Where one tab is.
@Observable
final class Navigator {
    var path: [Route] = []
    var event: OpenedEvent?

    func open(_ route: Route) { path.append(route) }
    /// Goes from a number to the person it turned out to be.
    func replace(with person: EntityID) { path = path.dropLast() + [.person(person)] }
    /// Goes back from someone who is no longer listed.
    func leave() { _ = path.popLast() }
}
#endif
