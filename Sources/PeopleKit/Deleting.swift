import Foundation

extension PeopleStore {
    /// Deletes someone, everyone merged into them, and the notes and reminders
    /// about them. A note that is about others too stays with them. Their messages stay, because the next import would only
    /// bring them back.
    ///
    /// The links stay too and still say whose they were. An import from
    /// Contacts then doesn't add the same person again. Nobody is asked whose
    /// numbers and accounts these are.
    public func deletePerson(_ id: EntityID) throws { try deletePeople([id]) }

    /// Deletes several people in one step, so that all of them go or nobody does.
    public func deletePeople(_ ids: Set<EntityID>) throws {
        let graph = try graph()
        let deleted = Set(ids.compactMap(graph.resolve)), people = deleted.sorted().compactMap(graph.person)
        guard !people.isEmpty else { return }
        let members = Set(people.flatMap(\.members))
        try change {
            for record in try entities.records(.note) {
                let others = record.others { $0.flatMap(graph.resolve) }.filter { !deleted.contains($0.key) }
                let isFirst = record[entity: Field.person].map(members.contains) ?? false
                guard isFirst || record.fields.keys.contains(where: { Field.person(ofAlso: $0).map(members.contains) ?? false }) else { continue }
                // A note about others too stays with them.
                guard let first = isFirst ? others.min(by: { ($0.value ? 0 : 1, $0.key) < ($1.value ? 0 : 1, $1.key) })?.key : graph.resolve(record[entity: Field.person]) else {
                    try entities.delete(record.id)
                    continue
                }
                try entities.edit(record.id) {
                    // Whoever it only mentions wasn't there.
                    if isFirst, others[first] == false { $0.set(Field.channel, to: nil) }
                    PeopleStore.setPeople(first, others.filter { $0.key != first }, in: $0, graph)
                }
            }
            for record in try entities.records(.reminder, .relationship, .outreach, .distinct)
            where [Field.person, Field.other].contains(where: { record[entity: $0].map(members.contains) ?? false }) {
                try entities.delete(record.id)
            }
            for person in people {
                for identity in person.identities { try ignore(identity) }
                for member in person.members {
                    try photos.unpick(member)
                    try photos.removePortrait(of: member)
                    try entities.delete(member)
                }
            }
            try dropUnusedPhotos()
        }
    }
}
