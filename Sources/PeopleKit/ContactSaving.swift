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
    public var deathday: Birthday?
    public var address: String?
    public var photo: Photo?
    /// What replaces something, or takes it out.
    public var edits: [ContactEdit]
    public var isEmpty: Bool { identities.isEmpty && birthday == nil && deathday == nil && address == nil && photo == nil && edits.isEmpty }
    /// Whether it takes something out for good.
    public var takesOut: Bool { edits.contains(where: \.takesOut) }
    public var onlyTakesOut: Bool { !edits.isEmpty && edits.allSatisfy(\.takesOut) && self == ContactDetails(edits: edits) }
    /// Whether it has what makes a contact of its own worth having.
    public var reachesSomeone: Bool { identities.contains { [.phone, .email].contains($0.kind) } }

    public init(identities: [Identity] = [], birthday: Birthday? = nil, deathday: Birthday? = nil, address: String? = nil, photo: Photo? = nil, edits: [ContactEdit] = []) {
        self.identities = identities
        self.birthday = birthday
        self.deathday = deathday
        self.address = address
        self.photo = photo
        self.edits = edits
    }

    /// What a contact lacks. A birthday, a death day, an address, a
    /// LinkedIn profile or a photo that is already there stays, even when it is
    /// a different one, unless it is what an edit replaces.
    public func missing(from contacts: [ImportedContact]) -> ContactDetails {
        let there = Set(contacts.flatMap { $0.identities.map(\.identity) }), hasProfile = there.contains { $0.kind == .linkedin }
        let edits = edits.filter { contacts.contains(where: $0.applies) }
        return ContactDetails(
            identities: identities.filter { new in !there.contains(new) && !edits.contains { if case .identity(_, new) = $0 { true } else { false } } && !(hasProfile && new.kind == .linkedin) }, birthday: contacts.contains { $0.birthday != nil } ? nil : birthday, deathday: contacts.contains { $0.deathday != nil } ? nil : deathday,
            address: contacts.contains { $0.address != nil } ? nil : address, photo: contacts.contains(where: \.hasPhoto) ? nil : photo, edits: edits
        )
    }
}

extension ContactDetails {
    /// Every detail that is different on the contact afterwards.
    var changed: [(detail: ContactEdit.Detail, old: String?, new: String?)] {
        edits.compactMap { if case let .detail(detail, old, new) = $0 { (detail, old, new) } else { nil } }
            + [birthday.map { (.birthday, nil, $0.text) }, deathday.map { (.deathday, nil, $0.text) }, address.map { (.address, nil, $0) }].compactMap { $0 }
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
            identities: details.identities.filter(added.identities.contains), birthday: added.birthday == nil ? nil : details.birthday, deathday: added.deathday == nil ? nil : details.deathday, address: added.address == nil ? nil : details.address,
            photo: added.photo == nil ? nil : details.photo, edits: details.edits.filter { edit in added.edits.contains(where: edit.hasSameResult) }
        )
        return change.details.isEmpty ? nil : change
    }
}

/// What the app put on someone's contact and no longer belongs there: it is from
/// an account that turned out not to be theirs, or a photo that was removed here.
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

    /// What is still on contacts from accounts that people no longer have, and
    /// of photos that were removed here.
    public func leftovers(for graph: PeopleGraph) -> [EntityID: ContactLeftover] { graph.people.compactMapValues(leftover) }

    private func leftover(of person: Person) -> ContactLeftover? {
        let profile = person.savedProfile.flatMap { person.identities.contains($0) ? nil : $0 }
        // Someone who has a photo of their own in Contacts got it since.
        let photo = person.photos.contains { $0.source == .contacts } ? nil : person.savedPhoto.flatMap { ($0.isPicked ? person.hasPickedPhoto : person.identities.contains($0.identity)) ? nil : $0.photo }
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

    /// What to do about something that was just added, changed or taken out. Only
    /// this ever takes anything out of Contacts.
    public func change(for person: Person, in graph: PeopleGraph, adding added: ContactDetails) -> ContactChange? {
        var change = change(for: person, in: graph, again: added)?.limited(to: added)
        // An edit alone is no reason for a new contact.
        if change?.details.edits.isEmpty == true, ContactDetails(edits: added.edits) == added { change = nil }
        let removals = added.edits.filter(\.takesOut), there = contacts(of: person, in: graph) { entry in removals.contains { $0.applies(to: entry.contact) } }
        guard let first = there.first else { return change }
        guard var change else {
            return ContactChange(person: person.id, name: person.name, details: ContactDetails(edits: removals), target: there.count == 1 ? .existing(first) : .unclear(there))
        }
        if change.target == .existing(first) { change.details.edits += removals.filter { $0.applies(to: first.contact) } }
        return change
    }

    /// The contacts with someone's name, or else those with one of their numbers.
    private func contacts(of person: Person, in graph: PeopleGraph, where isMeant: (AddressBookEntry) -> Bool) -> [AddressBookEntry] {
        let names = Set((person.contactNames + [person.name]).map(Matching.key))
        let named = names.flatMap { byName[$0] ?? [] }.sorted().map { entries[$0] }.filter(isMeant)
        return named.isEmpty ? sharing(with: person, in: graph).filter(isMeant) : named
    }

    private func sharing(with person: Person, in graph: PeopleGraph) -> [AddressBookEntry] {
        Set(person.identities.flatMap { identity in
            // One that was taken off someone else can still be on their contact.
            let others = Set((graph.unlinked[identity] ?? []).compactMap(graph.person).filter { $0.id != person.id }.flatMap { $0.contactNames + [$0.name] }.map(Matching.key))
            return (byIdentity[identity] ?? []).filter { !others.contains(Matching.key(entries[$0].name)) }
        }).sorted().map { entries[$0] }
    }

    /// What Contacts lacks about one person, or nil when it has everything.
    /// `again` is what it may get although it was taken out there once.
    public func change(for person: Person, in graph: PeopleGraph, again: ContactDetails = ContactDetails()) -> ContactChange? {
        // What was in Contacts once and is gone was taken out there.
        func isWanted(_ identity: Identity) -> Bool { !person.contactIdentities.contains(identity) || again.identities.contains(identity) }
        let kept = person.current.filter(isWanted)
        var details = ContactDetails(
            identities: kept.filter { [.phone, .email].contains($0.kind) } + kept.filter { $0.kind == .linkedin }.prefix(1),
            birthday: person.birthday, deathday: person.deathday, address: person.address, photo: person.hasContactPhoto && again.photo == nil ? nil : person.ownPhoto,
            edits: person.contactEdits.filter { if case let .identity(_, new?) = $0 { isWanted(new) } else { true } }
        )
        func change(_ details: ContactDetails, _ target: ContactChange.Target) -> ContactChange? {
            details.isEmpty ? nil : ContactChange(person: person.id, name: person.name, details: details, target: target)
        }

        let names = Set((person.contactNames + [person.name]).map(Matching.key))
        let sharing = sharing(with: person, in: graph)
        // A number can be on the contacts of a whole family.
        let named = sharing.filter { names.contains(Matching.key($0.name)) }
        let linked = named.isEmpty ? sharing : named
        if !linked.isEmpty {
            let missing = details.missing(from: linked.map(\.contact))
            // Of several, the one that still has the old value.
            let old = linked.filter { entry in missing.edits.contains { $0.applies(to: entry.contact) } }, targets = old.isEmpty ? linked : old
            return change(missing, targets.count == 1 ? .existing(targets[0]) : .unclear(targets))
        }

        let namesakes = Set(names.flatMap { byName[$0] ?? [] }).sorted().map { entries[$0] }.filter { entry in
            !entry.contact.identities.contains { graph.owner(of: $0.identity).flatMap(graph.person).map { graph.areDistinct($0, person) } ?? false }
        }
        // The import ties a contact without numbers to a person by its name.
        if let entry = namesakes.first, namesakes.count == 1, person.contactNames.map(Matching.key).contains(Matching.key(entry.name)),
           !entry.contact.identities.contains(where: { graph.owner(of: $0.identity).map { $0 != person.id } ?? false }) {
            var missing = details.missing(from: [entry.contact])
            // With another name, the next import wouldn't know whose it is.
            missing.edits.removeAll { if case .detail(.name, _, _) = $0 { true } else { false } }
            return change(missing, .existing(entry))
        }
        // Nobody knows yet which contact it is, so there is nothing to replace.
        details.edits = []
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
    /// Notes what someone's contact says now, and which photo and which profile
    /// the app put there.
    public func rememberSaved(_ details: ContactDetails, of person: EntityID) throws {
        let profile = details.identities.first { $0.kind == .linkedin }
        try change {
            for (detail, _, new) in details.changed { try setContact(detail, new, of: person) }
            guard details.photo != nil || profile != nil else { return }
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

    /// Notes what a contact says after the app changed it. `new` is what still
    /// replaces that here, after the change was undone.
    private func setContact(_ detail: ContactEdit.Detail, _ value: String?, replacing new: String?? = .none, of person: EntityID) throws {
        let field = Field.contacts(detail.rawValue), note = Field.replaced(detail.rawValue)
        let members = try (graph().person(person)?.members ?? [person]).compactMap(entities.record)
        let holder = members.first { $0[string: field] != nil }?.id ?? person
        for member in members where member.id == holder || member.fields[note] != nil {
            _ = try entities.edit(member.id) { draft in
                if member.id == holder { draft.set(field, value) }
                draft.set(note, to: nil)
            }
        }
        // What only was added is found without a note.
        guard case let .some(new) = new, value != nil || !ContactEdit.Detail.additions.contains(detail) else { return }
        for member in members where detail.isSame(member[string: detail.rawValue], new) && member.fields[detail.rawValue] != nil {
            _ = try entities.edit(member.id) { $0.set(note, value ?? "") }
            return
        }
    }

    private func clear(_ fields: [String], of person: EntityID) throws {
        for member in try graph().person(person)?.members ?? [person] {
            guard let record = try entities.record(member), fields.contains(where: { record.fields[Field.contacts($0)] != nil }) else { continue }
            _ = try entities.edit(member) { draft in for field in fields { draft.set(Field.contacts(field), to: nil) } }
        }
    }

    /// Forgets that something was in Contacts, after the app took it out again.
    /// Otherwise it would count as deleted by the user.
    public func forgetContact(of person: EntityID, _ details: ContactDetails, wasNew: Bool) throws {
        let new = details.edits.compactMap { if case let .identity(_, new) = $0 { new } else { nil } }, identities = details.identities + new
        try change {
            for (detail, old, new) in details.changed { try setContact(detail, old, replacing: new, of: person) }
            if details.photo != nil { try clear([Field.hasPhoto, Field.savedPhoto], of: person) }
            if identities.contains(where: { $0.kind == .linkedin }) { try clear([Field.savedProfile], of: person) }
            for identity in identities where try entities.record(identity.linkID)?[flag: Field.fromContacts] == true {
                _ = try entities.edit(identity.linkID) { $0.set(Field.fromContacts, to: nil) }
            }
            guard wasNew, try entities.record(person)?[flag: Field.fromContacts] == true else { return }
            _ = try entities.edit(person) { draft in
                draft.set(Field.fromContacts, to: nil)
                for field in [Field.name, Field.birthday, Field.deathday, Field.address] { draft.set(Field.contacts(field), to: nil) }
            }
        }
    }
}
