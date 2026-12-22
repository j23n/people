import Foundation
import Testing
@testable import PeopleImport
@testable import PeopleKit

@Suite struct ContactSaverTests {
    private let store: PeopleStore
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let mobile = Identity(.phone, "+12025550142"), email = Identity(.email, "mara@example.com"), work = Identity(.email, "owen@work.example")

    init() throws {
        store = try PeopleStore(path: ":memory:", key: nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func entry(_ id: String, _ name: String, _ identities: Identity...) -> AddressBookEntry {
        AddressBookEntry(id: id, contact: ImportedContact(name: name, identities: identities.map { ($0, nil) }))
    }

    private func items(_ contacts: PretendContacts) throws -> [ContactSaver.Item] {
        try AddressBook(contacts.entries()).changes(for: store.graph()).map { change in
            if case let .existing(entry) = change.target { .init(change, to: entry.id) } else { .init(change, to: nil) }
        }
    }

    @Test func savingAndUndoingLeavesContactsAsTheyWere() throws {
        let owen = entry("1", "Owen Achebe", Identity(.phone, "+12025550116"))
        let contacts = PretendContacts([owen]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        try store.importContacts([owen.contact])
        let known = try #require(try store.graph().people.keys.first)
        try store.link(work, to: known)
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile, email])

        let report = try saver.save(items(contacts))
        #expect(Set(report.saved.keys) == [known, mara] && report.problems.isEmpty)
        #expect(contacts.entries().map { Set($0.contact.identities.map(\.identity)) } == [[Identity(.phone, "+12025550116"), work], [mobile, email]])
        #expect(try items(contacts).isEmpty)
        // Reading them back must not add anyone.
        try store.importContacts(contacts.entries().map(\.contact))
        #expect(try store.people().count == 2)

        #expect(saver.undo(report.saved) == ContactSaver.Report())
        #expect(contacts.entries() == [owen])
        #expect(try items(contacts).count == 2)
    }

    @Test func oneThatFailsDoesNotStopTheOthers() throws {
        let contacts = PretendContacts([entry("1", "Owen Achebe", Identity(.phone, "+12025550116"))], withNotes: ["1"])
        let saver = ContactSaver(store: store, access: contacts, folder: folder)
        let owen = try store.addPerson(named: "Owen Achebe", identities: [Identity(.phone, "+12025550116"), work])
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        let report = try saver.save(items(contacts))
        #expect(report.problems == [owen: .hasNote])
        #expect(Set(report.saved.keys) == [mara])
    }

    @Test func copiesContactsOnceBeforeTheFirstSave() throws {
        let contacts = PretendContacts([entry("1", "Owen Achebe")]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        #expect(try saver.save([]) == ContactSaver.Report())
        #expect(saver.copy == nil)
        try store.addPerson(named: "Mara Lind", identities: [mobile])
        _ = try saver.save(items(contacts))
        try store.addPerson(named: "Ines Cardoso", identities: [email])
        _ = try saver.save(items(contacts))
        #expect(try String(contentsOf: #require(saver.copy), encoding: .utf8) == "Owen Achebe")
    }

    @Test func savesNothingWithoutTheCopy() throws {
        let contacts = PretendContacts([]), saver = ContactSaver(store: store, access: contacts, folder: folder.appending(path: "missing"))
        try store.addPerson(named: "Mara Lind", identities: [mobile])
        #expect(throws: (any Error).self) { try saver.save(items(contacts)) }
        #expect(contacts.entries().isEmpty)
    }
}
