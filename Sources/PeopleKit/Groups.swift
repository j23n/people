import Foundation

/// Groups are tags on people, so one exists for as long as someone is in it.
/// Every device can add someone to a group without the others getting in the way.
extension PeopleGraph {
    /// Every group's name, in alphabetical order.
    public var groups: [String] {
        Set(people.values.flatMap(\.tags)).sorted { Self.title(ofGroup: $0).localizedStandardCompare(Self.title(ofGroup: $1)) == .orderedAscending }
    }

    public func members(ofGroup group: String) -> Set<EntityID> { Set(people.values.filter { $0.tags.contains(group) }.map(\.id)) }

    /// Early versions had these two built in, under names of their own.
    public static func title(ofGroup group: String) -> String { ["personal", "work"].contains(group) ? group.capitalized : group }

    /// The existing group with this title, whatever its capitals.
    func group(titled title: String) -> String? { groups.first { Self.title(ofGroup: $0).caseInsensitiveCompare(title) == .orderedSame } }
}

extension PeopleStore {
    /// Creates a group, or changes the name and people of the one called
    /// `group`. Without any people it goes away.
    @discardableResult
    public func setGroup(_ group: String?, title: String, members: Set<EntityID>) throws -> String {
        let graph = try graph()
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Taking the name of another group joins the two.
        let name = group.flatMap { PeopleGraph.title(ofGroup: $0) == title ? $0 : nil } ?? graph.group(titled: title).flatMap { $0 == group ? nil : $0 } ?? title
        try change {
            for person in graph.people.values {
                let isMember = members.contains(person.id)
                if let group, group != name || !isMember, person.tags.contains(group) { try setTag(group, on: person, to: false) }
                if isMember, !person.tags.contains(name) { try setTag(name, on: person, to: true) }
            }
        }
        return name
    }

    public func setMember(_ person: EntityID, of group: String, to isMember: Bool) throws {
        guard let person = try graph().person(person) else { return }
        try change { try setTag(group, on: person, to: isMember) }
    }

    private func setTag(_ tag: String, on person: Person, to value: Bool) throws {
        // A merged person shows everyone's tags, so take it off them all.
        for member in value ? [person.id] : person.members where try entities.record(member)?[flag: Field.tag(tag)] ?? false != value {
            try entities.edit(member) { try $0.set(Field.tag(tag), to: value ? .bool(true) : nil) }
        }
    }
}
