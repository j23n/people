import Foundation

/// What the app reads from one Apple contact.
public struct ImportedContact: Sendable, Equatable {
    public var name: String
    public var organisation: String?
    public var jobTitle: String?
    public var birthday: Birthday?
    /// A date with a label such as ``deathLabel``. Contacts has no field for it.
    public var deathday: Birthday?
    public var address: String?
    public var identities: [(identity: Identity, label: String?)]
    public var hasPhoto: Bool
    /// Only read for an import.
    public var photo: Data?

    public init(name: String, organisation: String? = nil, jobTitle: String? = nil, birthday: Birthday? = nil, deathday: Birthday? = nil, address: String? = nil, identities: [(identity: Identity, label: String?)],
                hasPhoto: Bool = false, photo: Data? = nil) {
        self.name = name
        self.organisation = organisation
        self.jobTitle = jobTitle
        self.birthday = birthday
        self.deathday = deathday
        self.address = address
        self.identities = identities
        self.hasPhoto = hasPhoto || photo != nil
        self.photo = photo
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.name == b.name && a.organisation == b.organisation && a.jobTitle == b.jobTitle && a.birthday == b.birthday && a.deathday == b.deathday && a.address == b.address && a.hasPhoto == b.hasPhoto && a.photo == b.photo
            && a.identities.elementsEqual(b.identities) { $0.identity == $1.identity && $0.label == $1.label }
    }
}

extension ImportedContact {
    /// What the app calls the date it puts on a contact.
    public static let deathLabel = "Died"
    private static let deathLabels: Set<String> = [
        "died", "death", "death day", "deathday", "date of death", "day of death", "deceased", "passed away", "†",
        "gestorben", "verstorben", "todestag", "todesdatum", "sterbetag", "sterbedatum",
    ]

    /// Whether a date with this label is the day someone died. People write
    /// their own, in English or German.
    public static func isDeath(label: String?) -> Bool {
        label.map { deathLabels.contains($0.lowercased().trimmingCharacters(in: .whitespaces.union([":", "."]))) } ?? false
    }
}

extension PeopleStore {
    /// Brings people in line with Apple Contacts. A contact belongs to whoever
    /// already has one of its numbers or addresses. A name never links by
    /// itself, except for contacts that have nothing else to go by.
    public func importContacts(_ contacts: [ImportedContact]) throws {
        try change {
            var owners: [Identity: EntityID] = [:]
            var linked: Set<Identity> = []
            var known: Set<Identity> = []
            var unlinked: [Identity: [EntityID]] = [:]
            for link in try entities.records(.link) {
                let identity = Identity(key: link.id.name)
                linked.insert(identity)
                unlinked[identity] = link.unlinkedFrom
                if link[flag: Field.fromContacts] { known.insert(identity) }
                if let person = link[entity: Field.person] { owners[identity] = person }
            }
            let names = Set(contacts.map { Matching.key($0.name.isEmpty ? $0.organisation ?? "" : $0.name) })
            var photos: [EntityID: Data] = [:]
            for contact in contacts {
                let name = contact.name.isEmpty ? contact.organisation ?? "" : contact.name
                guard !name.isEmpty || !contact.identities.isEmpty else { continue }
                let candidates = contact.identities.compactMap { owners[$0.identity] }
                // A number shared by a family is on several contacts. Prefer the
                // person who already goes by this name, then one whose name no
                // contact has any more, which means the contact was renamed.
                func contactName(_ id: EntityID) throws -> String { try Matching.key(entities.record(id)?[string: Field.contacts(Field.name)] ?? "") }
                let sameName = try candidates.first { try contactName($0) == Matching.key(name) }
                let renamed = try candidates.first { try !names.contains(contactName($0)) }
                // A number that was taken off someone here is still on their contact.
                let taken = try contact.identities.flatMap { unlinked[$0.identity] ?? [] }.first { try contactName($0) == Matching.key(name) }
                let person = sameName ?? taken ?? renamed ?? newPerson(for: contact, name: name)
                // Someone deleted here stays deleted, even while still in Contacts.
                if try entities.isDeleted(person) { continue }
                try entities.edit(person) {
                    $0.set(Field.fromContacts, true)
                    $0.set(Field.contacts(Field.name), name)
                    $0.set(Field.contacts(Field.organisation), contact.organisation)
                    $0.set(Field.contacts(Field.jobTitle), contact.jobTitle)
                    $0.set(Field.contacts(Field.birthday), contact.birthday?.text)
                    $0.set(Field.contacts(Field.deathday), contact.deathday?.text)
                    $0.set(Field.contacts(Field.address), contact.address)
                    // Someone who takes it out later doesn't want another one.
                    if contact.hasPhoto { $0.set(Field.contacts(Field.hasPhoto), true) }
                }
                if let photo = contact.photo {
                    // Several contacts can be one person.
                    photos[person] = [photo, photos[person]].compactMap { $0 }.min { PhotoStore.version(of: $0) < PhotoStore.version(of: $1) }
                }
                // Once an identity is linked, or was unlinked by hand, leave it.
                for (identity, label) in contact.identities where linked.insert(identity).inserted {
                    owners[identity] = person
                    known.insert(identity)
                    try entities.edit(identity.linkID) {
                        $0.set(Field.person, person)
                        $0.set(Field.label, label)
                        $0.set(Field.fromContacts, true)
                    }
                }
                // Someone who takes a number out of Contacts later doesn't want
                // to be asked to put it back.
                for (identity, _) in contact.identities where known.insert(identity).inserted {
                    _ = try entities.edit(identity.linkID) { $0.set(Field.fromContacts, true) }
                }
            }
            if try usesPhotos { try importPhotos(photos) }
        }
    }

    /// Keeps the pictures of contacts, apart from those that the app put there.
    private func importPhotos(_ found: [EntityID: Data]) throws {
        var kept: Set<Identity> = []
        for (person, data) in found {
            let identity = Identity(person: person)
            if let saved = try graph().person(person)?.savedPhoto {
                guard let look = PreparedPhoto(data)?.look, !Photo.isSame(look, saved.look) else { continue }
            }
            kept.insert(identity)
            try photos.save(.contacts, of: identity, version: PhotoStore.version(of: data)) { data }
        }
        try photos.remove(.contacts, except: kept)
    }

    /// The same contact gets the same identifier on any Mac, so replacing the
    /// Mac that imports doesn't make everyone appear twice.
    private func newPerson(for contact: ImportedContact, name: String) -> EntityID {
        let anchor = contact.identities.map(\.identity.key).min() ?? ""
        return EntityID(.person, "contact-" + StableID.make("contact", Matching.key(name), anchor))
    }
}
