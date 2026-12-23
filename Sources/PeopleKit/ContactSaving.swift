import Foundation

/// One contact as this device has it.
public struct AddressBookEntry: Identifiable, Sendable, Equatable {
    /// Apple's identifier, which is different on every device.
    public let id: String
    public var contact: ImportedContact
    public var name: String { contact.name.isEmpty ? contact.organisation ?? "" : contact.name }

    public init(id: String, contact: ImportedContact) {
        self.id = id
        self.contact = contact
    }
}

/// What the app can save to Apple Contacts, besides a name.
public struct ContactDetails: Sendable, Equatable {
    /// Only phone numbers, email addresses and a LinkedIn profile.
    public var identities: [Identity]
    public var birthday: Birthday?
    public var address: String?
    public var photo: Photo?
    public var isEmpty: Bool { identities.isEmpty && birthday == nil && address == nil && photo == nil }
    /// Whether it has what makes a contact of its own worth having.
    var reachesSomeone: Bool { identities.contains { [.phone, .email].contains($0.kind) } }

    public init(identities: [Identity] = [], birthday: Birthday? = nil, address: String? = nil, photo: Photo? = nil) {
        self.identities = identities
        self.birthday = birthday
        self.address = address
        self.photo = photo
    }

    /// What a contact lacks. A birthday, an address, a LinkedIn profile or a
    /// photo that is already there stays, even when it is a different one.
    public func missing(from contacts: [ImportedContact]) -> ContactDetails {
        let there = Set(contacts.flatMap { $0.identities.map(\.identity) }), hasProfile = there.contains { $0.kind == .linkedin }
        return ContactDetails(
            identities: identities.filter { !there.contains($0) && !(hasProfile && $0.kind == .linkedin) }, birthday: contacts.contains { $0.birthday != nil } ? nil : birthday,
            address: contacts.contains { $0.address != nil } ? nil : address, photo: contacts.contains(where: \.hasPhoto) ? nil : photo
        )
    }
}

/// Something about one person that Apple Contacts doesn't have.
public struct ContactChange: Identifiable, Sendable, Equatable {
    public enum Target: Sendable, Equatable {
        case new
        case existing(AddressBookEntry)
        /// Any of these could be this person, and only the user knows.
        case unclear([AddressBookEntry])
    }

    public let person: EntityID
    public let name: String
    public var details: ContactDetails
    public var target: Target
    public var id: EntityID { person }

    public init(person: EntityID, name: String, details: ContactDetails, target: Target) {
        self.person = person
        self.name = name
        self.details = details
        self.target = target
    }

    /// Only what was just added, for offering to save that to a contact. A new
    /// contact gets everything there is.
    public func limited(to added: ContactDetails) -> ContactChange? {
        guard case .existing = target else { return self }
        var change = self
        change.details = ContactDetails(
            identities: details.identities.filter(added.identities.contains), birthday: added.birthday == nil ? nil : details.birthday, address: added.address == nil ? nil : details.address,
            photo: added.photo == nil ? nil : details.photo
        )
        return change.details.isEmpty ? nil : change
    }
}

/// This device's contacts, arranged for finding people in them.
public struct AddressBook: Sendable {
    public let entries: [AddressBookEntry]
    private var byIdentity: [Identity: [Int]] = [:]
    private var byName: [String: [Int]] = [:]

    public init(_ entries: [AddressBookEntry]) {
        self.entries = entries
        for (index, entry) in entries.enumerated() {
            for identity in Set(entry.contact.identities.map(\.identity)) { byIdentity[identity, default: []].append(index) }
            byName[Matching.key(entry.name), default: []].append(index)
        }
        byName[""] = nil
    }

    /// Everything Contacts lacks, by name.
    public func changes(for graph: PeopleGraph) -> [ContactChange] {
        graph.people.values.compactMap { change(for: $0, in: graph) }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.person < $1.person : order == .orderedAscending
        }
    }

    /// What Contacts lacks about one person, or nil when it has everything.
    public func change(for person: Person, in graph: PeopleGraph) -> ContactChange? {
        // What was in Contacts once and is gone was taken out there.
        let kept = person.identities.filter { !person.contactIdentities.contains($0) }
        let details = ContactDetails(
            identities: kept.filter { [.phone, .email].contains($0.kind) } + kept.filter { $0.kind == .linkedin }.prefix(1),
            birthday: person.birthday, address: person.address, photo: person.hasContactPhoto ? nil : person.accountPhoto
        )
        func change(_ details: ContactDetails, _ target: ContactChange.Target) -> ContactChange? {
            details.isEmpty ? nil : ContactChange(person: person.id, name: person.name, details: details, target: target)
        }

        let names = Set((person.contactNames + [person.name]).map(Matching.key))
        let sharing = Set(person.identities.flatMap { identity in
            // One that was taken off someone else can still be on their contact.
            let others = Set((graph.unlinked[identity] ?? []).compactMap(graph.person).filter { $0.id != person.id }.flatMap { $0.contactNames + [$0.name] }.map(Matching.key))
            return (byIdentity[identity] ?? []).filter { !others.contains(Matching.key(entries[$0].name)) }
        }).sorted().map { entries[$0] }
        // A number can be on the contacts of a whole family.
        let named = sharing.filter { names.contains(Matching.key($0.name)) }
        let linked = named.isEmpty ? sharing : named
        if !linked.isEmpty {
            return change(details.missing(from: linked.map(\.contact)), linked.count == 1 ? .existing(linked[0]) : .unclear(linked))
        }

        let namesakes = Set(names.flatMap { byName[$0] ?? [] }).sorted().map { entries[$0] }.filter { entry in
            !entry.contact.identities.contains { graph.owner(of: $0.identity).flatMap(graph.person).map { graph.areDistinct($0, person) } ?? false }
        }
        // The import ties a contact without numbers to a person by its name.
        if let entry = namesakes.first, namesakes.count == 1, person.contactNames.map(Matching.key).contains(Matching.key(entry.name)),
           !entry.contact.identities.contains(where: { graph.owner(of: $0.identity).map { $0 != person.id } ?? false }) {
            return change(details.missing(from: [entry.contact]), .existing(entry))
        }
        if !namesakes.isEmpty { return change(details, .unclear(namesakes)) }

        // Someone who was in Contacts and isn't any more was deleted there. A
        // contact without a name, number or address would help nobody, and the
        // next import couldn't tell whose it is.
        guard person.contactNames.isEmpty, details.reachesSomeone, !Matching.key(person.name).isEmpty,
              !person.identities.contains(where: { $0.formatted == person.name }) else { return nil }
        return change(details, .new)
    }
}

extension PeopleStore {
    /// Notes which picture the app put on someone's contact.
    public func rememberContactPhoto(_ photo: Photo, of person: EntityID) throws {
        try change {
            _ = try entities.edit(person) {
                $0.set(Field.contacts(Field.hasPhoto), true)
                $0.set(Field.contacts(Field.savedPhoto), SavedPhoto(photo).text)
            }
        }
    }

    /// Forgets that something was in Contacts, after the app took it out again.
    /// Otherwise it would count as deleted by the user.
    public func forgetContact(of person: EntityID, identities: [Identity], photo: Bool = false, wasNew: Bool) throws {
        try change {
            if photo {
                for member in try graph().person(person)?.members ?? [person] where try entities.record(member) != nil {
                    _ = try entities.edit(member) { draft in for field in [Field.hasPhoto, Field.savedPhoto] { draft.set(Field.contacts(field), to: nil) } }
                }
            }
            for identity in identities where try entities.record(identity.linkID)?[flag: Field.fromContacts] == true {
                _ = try entities.edit(identity.linkID) { $0.set(Field.fromContacts, to: nil) }
            }
            guard wasNew, try entities.record(person)?[flag: Field.fromContacts] == true else { return }
            _ = try entities.edit(person) { draft in
                draft.set(Field.fromContacts, to: nil)
                for field in [Field.name, Field.birthday, Field.address] { draft.set(Field.contacts(field), to: nil) }
            }
        }
    }
}
