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
    public var reachesSomeone: Bool { identities.contains { [.phone, .email].contains($0.kind) } }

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

/// What the app put on someone's contact from an account that turned out not to
/// be theirs.
public struct ContactLeftover: Sendable, Equatable {
    public let person: EntityID
    /// The contacts it may be on.
    public let contacts: [AddressBookEntry]
    public let details: ContactDetails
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

    /// What is still on contacts from accounts that people no longer have.
    public func leftovers(for graph: PeopleGraph) -> [EntityID: ContactLeftover] { graph.people.compactMapValues(leftover) }

    private func leftover(of person: Person) -> ContactLeftover? {
        let profile = person.savedProfile.flatMap { person.identities.contains($0) ? nil : $0 }
        // Someone who has a photo of their own in Contacts got it since.
        let photo = person.photos.contains { $0.source == .contacts } ? nil : person.savedPhoto.flatMap { person.identities.contains($0.identity) ? nil : $0.photo }
        guard profile != nil || photo != nil else { return nil }
        let names = Set((person.contactNames + [person.name]).map(Matching.key))
        let found = names.flatMap { byName[$0] ?? [] } + (person.identities + [profile].compactMap { $0 }).flatMap { byIdentity[$0] ?? [] }.filter { names.contains(Matching.key(entries[$0].name)) }
        let contacts = Set(found).sorted().map { entries[$0] }
        let details = ContactDetails(
            identities: [profile].compactMap { $0 }.filter { profile in contacts.contains { $0.contact.identities.contains { $0.identity == profile } } },
            photo: contacts.contains(where: \.contact.hasPhoto) ? photo : nil
        )
        return details.isEmpty ? nil : ContactLeftover(person: person.id, contacts: contacts, details: details)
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
    /// Notes which photo and which profile the app put on someone's contact.
    public func rememberSaved(_ details: ContactDetails, of person: EntityID) throws {
        let profile = details.identities.first { $0.kind == .linkedin }
        guard details.photo != nil || profile != nil else { return }
        try change {
            _ = try entities.edit(person) { draft in
                if let photo = details.photo {
                    draft.set(Field.contacts(Field.hasPhoto), true)
                    draft.set(Field.contacts(Field.savedPhoto), SavedPhoto(photo).text)
                }
                if let profile { draft.set(Field.contacts(Field.savedProfile), profile.key) }
            }
        }
    }

    /// Leaves on the contact what the app put there, as if the user had.
    public func keepLeftover(_ leftover: ContactLeftover) throws {
        try change { try clear([Field.savedPhoto, Field.savedProfile], of: leftover.person) }
    }

    private func clear(_ fields: [String], of person: EntityID) throws {
        for member in try graph().person(person)?.members ?? [person] {
            guard let record = try entities.record(member), fields.contains(where: { record.fields[Field.contacts($0)] != nil }) else { continue }
            _ = try entities.edit(member) { draft in for field in fields { draft.set(Field.contacts(field), to: nil) } }
        }
    }

    /// Forgets that something was in Contacts, after the app took it out again.
    /// Otherwise it would count as deleted by the user.
    public func forgetContact(of person: EntityID, identities: [Identity], photo: Bool = false, wasNew: Bool) throws {
        try change {
            if photo { try clear([Field.hasPhoto, Field.savedPhoto], of: person) }
            if identities.contains(where: { $0.kind == .linkedin }) { try clear([Field.savedProfile], of: person) }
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
