import Foundation

/// People as an address book lists them: by name, and by circle before that if
/// the person wants it.
public struct AddressBookSection: Identifiable, Sendable, Equatable {
    public struct Row: Identifiable, Sendable, Equatable {
        public let person: PersonSummary
        /// What the name starts with, on the first row of the section that has it.
        public let letter: String?
        public var id: PersonSummary.Subject { person.id }
    }

    public enum Kind: Hashable, Sendable {
        case everyone
        /// Nil for the people without one.
        case circle(SocialCircle?)
    }

    public let kind: Kind
    public let rows: [Row]
    public var id: Kind { kind }

    /// One section, or one for every circle that has someone. `people` are in
    /// the order of ``PersonSummary/byName(_:)``.
    public static func sections(_ people: [PersonSummary], byCircle: Bool) -> [AddressBookSection] {
        guard byCircle else { return people.isEmpty ? [] : [AddressBookSection(kind: .everyone, rows: rows(people))] }
        let groups = Dictionary(grouping: people, by: \.circle)
        let circles: [SocialCircle?] = SocialCircle.allCases + [nil]
        return circles.compactMap { circle in groups[circle].map { AddressBookSection(kind: .circle(circle), rows: rows($0)) } }
    }

    private static func rows(_ people: [PersonSummary]) -> [Row] {
        var last: String?
        return people.map { person in
            let letter = person.letter
            defer { last = letter }
            return Row(person: person, letter: letter == last ? nil : letter)
        }
    }
}

extension PersonSummary {
    /// What the name starts with, without accents: "E" for Élise. "#" for what
    /// isn't a letter.
    var letter: String {
        guard let first = name.first(where: { !$0.isWhitespace }), first.isLetter else { return "#" }
        return String(first).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en")).uppercased()
    }

    /// In alphabetical order, with the names that don't start with a letter last.
    public static func byName(_ people: [PersonSummary]) -> [PersonSummary] {
        let named = people.map { (letter: $0.letter, person: $0) }
        return named.sorted { a, b in
            if a.letter != b.letter {
                if a.letter == "#" || b.letter == "#" { return b.letter == "#" }
                let order = a.letter.localizedStandardCompare(b.letter)
                return order == .orderedSame ? a.letter < b.letter : order == .orderedAscending
            }
            let order = a.person.name.localizedStandardCompare(b.person.name)
            return order == .orderedSame ? a.person.key < b.person.key : order == .orderedAscending
        }.map(\.person)
    }

    /// Keeps two people with the same name in the same order.
    private var key: String {
        switch id { case let .person(id): id.rawValue; case let .unnamed(identity): identity.key }
    }
}

// MARK: Several people at once

/// What an edit of several people changed, so that it can be undone.
public struct PeopleChange: Sendable {
    /// The fields it changed, as they were before and as it left them.
    fileprivate var fields: [EntityID: [String: (before: FieldValue?, after: FieldValue?)]] = [:]
}

extension PeopleStore {
    /// Puts people in a circle, or in none. Everyone gets the circle's rhythm.
    public func setCircle(_ circle: SocialCircle?, of people: Set<EntityID>) throws -> PeopleChange {
        try edit(people) { _, draft in Self.set(circle, in: draft) }
    }

    /// Gives people a rhythm. They stay in their circle, and those without one
    /// get the one that fits.
    public func setInterval(_ days: Int, of people: Set<EntityID>) throws -> PeopleChange {
        try edit(people) { person, draft in Self.set(days, of: person, in: draft) }
    }

    /// Whether people are there for work or not.
    public func setIsWork(_ isWork: Bool, of people: Set<EntityID>) throws -> PeopleChange {
        try edit(people) { _, draft in draft.set(Field.isWork, isWork) }
    }

    /// Adds people to a group, or takes them out of it.
    public func setMembers(_ people: Set<EntityID>, of group: String, to isMember: Bool) throws -> PeopleChange {
        // A merged person shows everyone's groups, so it comes off them all.
        try edit(people, withMembers: !isMember) { person, draft in
            if !isMember || !person.tags.contains(group) { draft.set(Field.tag(group), to: isMember ? .bool(true) : nil) }
        }
    }

    /// Takes an edit back, except where something was changed again since.
    public func undo(_ made: PeopleChange) throws {
        try change {
            for (id, fields) in made.fields.sorted(by: { $0.key < $1.key }) where try entities.record(id) != nil {
                try entities.edit(id) { draft in
                    for (field, value) in fields.sorted(by: { $0.key < $1.key }) where draft[field] == value.after { draft.set(field, to: value.before) }
                }
            }
        }
    }

    /// Edits everyone in one step, so that all of them change or nobody does.
    private func edit(_ people: Set<EntityID>, withMembers: Bool = false, _ body: (Person, EntityStore.Draft) -> Void) throws -> PeopleChange {
        let graph = try graph()
        var made = PeopleChange()
        try change {
            for person in Set(people.compactMap(graph.resolve)).sorted().compactMap(graph.person) {
                for id in withMembers ? person.members : [person.id] {
                    let before = try entities.record(id)?.fields ?? [:]
                    let after = try entities.edit(id) { body(person, $0) }?.fields ?? [:]
                    for field in Set(before.keys).union(after.keys) where before[field] != after[field] { made.fields[id, default: [:]][field] = (before[field], after[field]) }
                }
            }
        }
        return made
    }
}
