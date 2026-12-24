import Foundation

extension PeopleStore {
    /// Deletes someone, everyone merged into them, and the notes and reminders
    /// about them. Their messages stay, because the next import would only
    /// bring them back.
    ///
    /// The links stay too and still say whose they were. An import from
    /// Contacts then doesn't add the same person again. Nobody is asked whose
    /// numbers and accounts these are.
    public func deletePerson(_ id: EntityID) throws {
        guard let person = try graph().person(id) else { return }
        let members = Set(person.members)
        try change {
            for record in try entities.records(.note, .reminder, .relationship, .outreach, .distinct)
            where [Field.person, Field.other].contains(where: { record[entity: $0].map(members.contains) ?? false }) {
                try entities.delete(record.id)
            }
            for identity in person.identities { try ignore(identity) }
            for member in person.members { try entities.delete(member) }
        }
    }
}
