import Foundation

/// Something only the person can decide.
public enum ReviewItem: Identifiable, Sendable, Hashable {
    /// One number or address was linked to different people on two devices.
    case identity(Identity, choices: [Choice])
    /// Something was deleted on one device and edited on the other.
    case deletion(EntityID, title: String, preview: String, dispute: DeletionDispute, person: EntityID?)
    /// Two people have the same name but share no number or address.
    case samePerson(Person, Person)
    /// An address without a person carries the same name as someone known.
    case knownName(Identity, name: String, Person)

    public struct Choice: Sendable, Hashable {
        public let person: Person
        public let device: String
        public let changedAt: Date
    }

    public var id: String {
        switch self {
        case let .identity(identity, _): "identity \(identity.key)"
        case let .deletion(id, _, _, _, _): "deletion \(id)"
        case let .samePerson(a, b): "same \(a.id) \(b.id)"
        case let .knownName(identity, _, person): "name \(identity.key) \(person.id)"
        }
    }

    /// Whether two devices disagree, as opposed to a possible match.
    public var isConflict: Bool {
        switch self {
        case .identity, .deletion: true
        case .samePerson, .knownName: false
        }
    }
}

public enum Matching {
    public static func isSame(_ a: String, _ b: String) -> Bool { key(a) == key(b) }

    /// Makes "Nováková, Clara" and "clara novakova" compare equal.
    static func key(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
            .split { !$0.isLetter }.sorted().joined(separator: " ")
    }

    /// People who might be the same. A shared name is never enough to link
    /// anyone by itself, so these go to the review list.
    static func candidates(in graph: PeopleGraph, unlinked: [Identity: String]) -> [ReviewItem] {
        // One word is too common to be worth asking about.
        let named = graph.people.values.filter { key($0.name).contains(" ") }.sorted { $0.id < $1.id }
        let groups = Dictionary(grouping: named) { key($0.name) }
        var result: [ReviewItem] = []
        for (_, group) in groups.sorted(by: { $0.key < $1.key }) where group.count > 1 {
            for (index, first) in group.enumerated() {
                for second in group.dropFirst(index + 1) where !graph.areDistinct(first, second) { result.append(.samePerson(first, second)) }
            }
        }
        for (identity, name) in unlinked.sorted(by: { $0.key < $1.key }) {
            guard let person = groups[key(name)]?.first(where: { !graph.isUnlinked(identity, from: $0) }), graph.dismissals["name:\(identity.key)"] == nil else { continue }
            result.append(.knownName(identity, name: name, person))
        }
        return result
    }
}
