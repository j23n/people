import Foundation
import PeopleKit

/// The contacts on this device. Whatever does this for real may only add, make
/// the edits it is given while the old value is still there, and undo that.
public protocol ContactsAccess: Sendable {
    func entries() throws -> [AddressBookEntry]
    /// Adds what is still missing to a contact and makes the edits that still
    /// apply, or makes a new one. `photo` is
    /// the content of the one in `details`.
    func add(_ details: ContactDetails, photo: Data?, name: String, to contact: String?) throws -> SavedContact
    func undo(_ saved: SavedContact) throws
    /// Every contact as vCards.
    func copy() throws -> Data
}

/// What one save added and changed, which is all that Undo takes back.
public struct SavedContact: Sendable, Equatable {
    /// A value as it was, with everything the app doesn't show.
    public struct Original: Sendable, Equatable {
        public var label: String?
        /// By Apple's names for the parts.
        public var parts: [String: String]
        /// Where it was among the others.
        public var place: Int

        public init(label: String? = nil, _ parts: [String: String] = [:], place: Int = 0) {
            self.label = label
            self.parts = parts
            self.place = place
        }
    }

    public let contact: String
    public let isNew: Bool
    public let name: String
    public let added: ContactDetails
    /// What the edits replaced. A contact can have the same number twice.
    public let originals: [ContactEdit: [Original]]

    public init(contact: String, isNew: Bool, name: String, added: ContactDetails, originals: [ContactEdit: [Original]] = [:]) {
        self.contact = contact
        self.isNew = isNew
        self.name = name
        self.added = added
        self.originals = originals
    }
}

public enum SaveProblem: Error, Equatable, Sendable {
    case notAllowed
    /// The contact was deleted in the meantime.
    case gone
    /// Someone changed the contact after it was saved, so undoing would lose that.
    case changed
    /// macOS refuses changes to contacts with a note from apps that may not
    /// read notes, even when they leave the note alone.
    case hasNote
    case refused(String)
}

/// Saves people to Apple Contacts, one at a time, so that one that fails
/// doesn't keep the others from being saved.
public struct ContactSaver: Sendable {
    public struct Item: Sendable {
        public let change: ContactChange
        /// The contact to add to. Nil makes a new one.
        public let contact: String?

        public init(_ change: ContactChange, to contact: String?) {
            self.change = change
            self.contact = contact
        }
    }

    public struct Report: Sendable, Equatable {
        public var saved: [EntityID: SavedContact] = [:]
        public var problems: [EntityID: SaveProblem] = [:]
        public init() {}
    }

    let store: PeopleStore
    let access: any ContactsAccess
    let folder: URL

    /// `folder` is where the copy of all contacts goes.
    public init(store: PeopleStore, access: any ContactsAccess, folder: URL) {
        self.store = store
        self.access = access
        self.folder = folder
    }

    /// All contacts as they were before the app first added to them.
    public var copy: URL? {
        let file = folder.appending(path: Self.copyName)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }
    private static let copyName = "Contacts before People.vcf"

    /// Without the copy, nothing is saved.
    public func save(_ items: [Item]) throws -> Report {
        if copy == nil, !items.isEmpty {
            #if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtection]
            #else
            let options: Data.WritingOptions = .atomic
            #endif
            try access.copy().write(to: folder.appending(path: Self.copyName), options: options)
        }
        var report = Report()
        for item in items {
            do {
                var details = item.change.details
                let photo = try details.photo.flatMap(store.photos.data)
                // It may have been replaced since.
                if photo == nil { details.photo = nil }
                let saved = try access.add(details, photo: photo, name: item.change.name, to: item.contact)
                report.saved[item.change.person] = saved
                try store.rememberSaved(saved.added, of: item.change.person)
            } catch { report.problems[item.change.person] = error as? SaveProblem ?? .refused(error.localizedDescription) }
        }
        return report
    }

    /// Returns what couldn't be taken back.
    public func undo(_ saved: [EntityID: SavedContact]) -> Report {
        var report = Report()
        for (person, contact) in saved {
            do {
                try access.undo(contact)
                try store.forgetContact(of: person, contact.added, wasNew: contact.isNew)
            } catch {
                report.saved[person] = contact
                report.problems[person] = error as? SaveProblem ?? .refused(error.localizedDescription)
            }
        }
        return report
    }
}

extension ContactSaver {
    /// Takes out what the app put there from an account that isn't theirs.
    public func remove(_ leftover: ContactLeftover) throws {
        for contact in leftover.contacts { try access.undo(SavedContact(contact: contact.id, isNew: false, name: contact.name, added: leftover.details)) }
        try store.forgetContact(of: leftover.person, leftover.details, wasNew: false)
    }
}

/// Contacts that exist only while the app runs, for the demo and the tests.
public final class PretendContacts: ContactsAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var contacts: [AddressBookEntry]
    private let withNotes: Set<String>

    /// `withNotes` are the ones macOS would refuse to change.
    public init(_ contacts: [AddressBookEntry], withNotes: Set<String> = []) {
        self.contacts = contacts
        self.withNotes = withNotes
    }

    public func entries() -> [AddressBookEntry] { lock.withLock { contacts } }

    public func add(_ details: ContactDetails, photo: Data?, name: String, to contact: String?) throws -> SavedContact {
        try lock.withLock {
            guard let contact else {
                let entry = AddressBookEntry(id: UUID().uuidString, contact: ImportedContact(name: name, birthday: details.birthday, deathday: details.deathday, address: details.address, identities: details.identities.map { ($0, nil) }, photo: photo))
                contacts.append(entry)
                return SavedContact(contact: entry.id, isNew: true, name: name, added: details)
            }
            guard let index = contacts.firstIndex(where: { $0.id == contact }) else { throw SaveProblem.gone }
            guard !withNotes.contains(contact) else { throw SaveProblem.hasNote }
            let missing = details.missing(from: [contacts[index].contact])
            contacts[index].contact.identities += missing.identities.map { ($0, nil) }
            if let birthday = missing.birthday { contacts[index].contact.birthday = birthday }
            if let deathday = missing.deathday { contacts[index].contact.deathday = deathday }
            if let address = missing.address { contacts[index].contact.address = address }
            if missing.photo != nil { (contacts[index].contact.hasPhoto, contacts[index].contact.photo) = (true, photo) }
            var originals: [ContactEdit: [SavedContact.Original]] = [:]
            for edit in missing.edits { originals[edit] = Self.make(edit, &contacts[index].contact) }
            return SavedContact(contact: contact, isNew: false, name: contacts[index].name, added: missing, originals: originals)
        }
    }

    private static func make(_ edit: ContactEdit, _ contact: inout ImportedContact) -> [SavedContact.Original] {
        switch edit {
        case let .detail(detail, _, new):
            contact[detail] = new
            return []
        case let .identity(old, new):
            let found = contact.identities.filter { $0.identity == old }
            guard let place = contact.identities.firstIndex(where: { $0.identity == old }) else { return [] }
            contact.identities.removeAll { $0.identity == old }
            if let new, !contact.identities.contains(where: { $0.identity == new }) { contact.identities.insert((new, found[0].label), at: place) }
            return found.map { .init(label: $0.label, place: place) }
        }
    }

    private static func undo(_ edit: ContactEdit, _ originals: [SavedContact.Original], _ contact: inout ImportedContact) {
        switch edit {
        case let .detail(detail, old, new): if detail.isSame(contact[detail], new) { contact[detail] = old }
        case let .identity(old, new):
            guard !contact.identities.contains(where: { $0.identity == old }) else { return }
            let place = contact.identities.firstIndex { $0.identity == new }
            if new != nil, place == nil { return }
            contact.identities.removeAll { $0.identity == new }
            contact.identities.insert(contentsOf: originals.map { (old, $0.label) }, at: place ?? min(originals.first?.place ?? 0, contact.identities.count))
        }
    }

    public func undo(_ saved: SavedContact) throws {
        try lock.withLock {
            guard let index = contacts.firstIndex(where: { $0.id == saved.contact }) else { throw SaveProblem.gone }
            if saved.isNew {
                contacts.remove(at: index)
                return
            }
            for edit in saved.added.edits.reversed() { Self.undo(edit, saved.originals[edit] ?? [], &contacts[index].contact) }
            contacts[index].contact.identities.removeAll { saved.added.identities.contains($0.identity) }
            if saved.added.birthday != nil { contacts[index].contact.birthday = nil }
            if saved.added.deathday != nil { contacts[index].contact.deathday = nil }
            if saved.added.address != nil { contacts[index].contact.address = nil }
            if let photo = saved.added.photo, contacts[index].contact.photo.flatMap(PreparedPhoto.init).map(photo.looksLike) == true { (contacts[index].contact.hasPhoto, contacts[index].contact.photo) = (false, nil) }
        }
    }

    public func copy() -> Data { Data(entries().map(\.name).joined(separator: "\n").utf8) }
}
