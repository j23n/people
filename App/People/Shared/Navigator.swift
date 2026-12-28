import PeopleKit
import SwiftUI

/// The places any screen can lead to.
enum Route: Hashable {
    /// Someone, beside the list where there is room.
    case subject(PersonSummary.Subject)
    /// Someone's own page.
    case page(EntityID)
    /// Everything with someone.
    case history(PersonSummary.Subject)
    case review
    static func person(_ id: EntityID) -> Route { .subject(.person(id)) }
}

/// What Today shows beside its list.
enum BesideToday: Equatable {
    /// Someone's card among those to get in touch with.
    case card(EntityID)
    /// Someone's page.
    case page(EntityID)
}

#if os(macOS)
/// Where the window is.
@Observable
final class Navigator {
    enum Place: Hashable {
        case today, people, notes, review
        /// The people in one group.
        case group(String)

        /// Whether it is the table of people.
        var isPeople: Bool {
            switch self { case .people, .group: true; default: false }
        }
    }

    var place: Place? = .today {
        didSet {
            guard place != oldValue else { return }
            (path, picked) = ([], nil)
            if place?.isPeople != oldValue?.isPeople { selected = nil }
        }
    }
    /// Shown beside the people, or beside the ones to review.
    var selected: PersonSummary.Subject?
    /// Whoever was picked on Today, and not who is next.
    var picked: BesideToday?
    /// The pages on top of the place, the last one in front.
    private(set) var path: [Route] = []
    var event: OpenedEvent?

    func open(_ route: Route) {
        switch route {
        case let .subject(subject):
            if case .unnamed = subject {
                place = .review
                (selected, path) = (subject, [])
            } else if place?.isPeople == true, path.isEmpty { selected = subject } else if case let .person(id) = subject { push(.page(id)) }
        case .review: place = .review
        case .page, .history: push(route)
        }
    }

    private func push(_ route: Route) { if path.last != route { path.append(route) } }
    func back() { _ = path.popLast() }

    /// Goes from a number to the person it turned out to be.
    func replace(with person: EntityID) {
        place = .people
        (selected, path) = (.person(person), [])
    }

    /// Goes back from someone who is no longer listed.
    func leave() { (selected, path) = (nil, []) }
}
#else
/// Where one tab is.
@Observable
final class Navigator {
    var path: [Route] = []
    /// Shown beside the people where an iPad has room for both.
    private(set) var selected: PersonSummary.Subject?
    /// Whoever was picked on a wide Today, and not who is next.
    var picked: BesideToday?
    var event: OpenedEvent?

    /// Whether the tab shows someone beside its list. Whoever is open moves
    /// there, or gets a page of their own again.
    var hasRoomBeside = false {
        didSet {
            guard hasRoomBeside != oldValue else { return }
            if hasRoomBeside {
                guard case let .subject(subject) = path.first else { return }
                selected = subject
                path.removeFirst()
            } else if let subject = selected {
                path.insert(.subject(subject), at: 0)
                selected = nil
            }
        }
    }

    func open(_ route: Route) {
        if hasRoomBeside, path.isEmpty, case let .subject(subject) = route { selected = subject } else { path.append(route) }
    }

    /// Goes from a number to the person it turned out to be.
    func replace(with person: EntityID) {
        if path.isEmpty { selected = .person(person) } else { path[path.count - 1] = .person(person) }
    }

    /// Goes back from someone who is no longer listed.
    func leave() { if path.popLast() == nil { selected = nil } }
}
#endif
