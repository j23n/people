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

    private let picture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
    private let otherPicture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAAAAAA6mKC9AAABG0lEQVR42gEQAe/+AAAllE1QnTQVQLV0fdBtVIUAW7JTPnPyu84r0sP+g1JrzgC2PxIvlkdChxbvEn82N4IXABHM0SC5nMlAAQxhAOkcmWAAbFmQEdzxUPnsKbCBnAGwqQDH5k8C/0bXstdG/wJP5sfyACJzDvMim15rwmNOgwLL3jsAfQDN5EXw5SStgJ0EtbD1hADYjYzVaEVs3Zid7IVolQzNADMaS8aLmvOWg7o7Bht6IxYAjqcKt67vek9u14qHzl86XwDpNMmo0UQBCFn02QiBRFGoAETBiJn0mYjBRBEoiTQpaPEAn05HihfuD3ovLncK5w5/OgD62wZ7OkOWMxpLxoua85aDAFVoxWxdmB3sBWgVDE3YrcxV33qBTiXNYwAAAABJRU5ErkJggg==")!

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

    @Test func savesAPhotoAndAProfile() throws {
        let owen = entry("1", "Owen Achebe", work), contacts = PretendContacts([owen]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        let profile = Identity(.linkedin, "owen-achebe"), person = try store.addPerson(named: "Owen Achebe", identities: [work, profile])
        try store.photos.save(.linkedin, of: profile, version: "1") { picture }
        let content = try #require(try store.photos.data(store.photos.all()[0]))
        let report = try saver.save(items(contacts))
        #expect(contacts.entries()[0].contact.photo == content)
        #expect(contacts.entries()[0].contact.identities.map(\.identity) == [work, profile])
        // Reading it back leaves it LinkedIn's.
        try store.importContacts(contacts.entries().map(\.contact))
        #expect(try store.graph().person(person)?.photos.map(\.source) == [.linkedin])
        #expect(try items(contacts).isEmpty)

        #expect(saver.undo(report.saved) == ContactSaver.Report())
        #expect(contacts.entries() == [owen])
        #expect(try items(contacts).first?.change.details.photo != nil)
    }

    @Test func takesOutWhatWasNeverTheirs() throws {
        let owen = entry("1", "Owen Achebe", work), contacts = PretendContacts([owen]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        let profile = Identity(.linkedin, "owen-achebe"), person = try store.addPerson(named: "Owen Achebe", identities: [work, profile])
        func leftover() throws -> ContactLeftover? { try AddressBook(contacts.entries()).leftovers(for: store.graph())[person] }
        try store.photos.save(.linkedin, of: profile, version: "1") { picture }
        _ = try saver.save(items(contacts))
        let after = contacts.entries()
        #expect(try leftover() == nil)

        let unlinked = try store.unlink(profile)
        let found = try #require(try leftover())
        #expect(found.details.identities == [profile] && found.details.photo?.identity == profile && found.contacts == after)
        // It was theirs after all.
        try store.undo(unlinked)
        #expect(try leftover() == nil)

        try store.unlink(profile)
        try saver.remove(found)
        #expect(contacts.entries() == [owen])
        #expect(try leftover() == nil)
        // Another account's photo can go there now.
        #expect(try store.graph().person(person)?.hasContactPhoto == false)
    }

    @Test func leavesAPhotoThatWasPickedSince() throws {
        let contacts = PretendContacts([entry("1", "Owen Achebe", work)]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        let profile = Identity(.linkedin, "owen-achebe"), person = try store.addPerson(named: "Owen Achebe", identities: [work, profile])
        try store.photos.save(.linkedin, of: profile, version: "1") { picture }
        _ = try saver.save(items(contacts))
        try store.unlink(profile)
        let found = try #require(try AddressBook(contacts.entries()).leftovers(for: store.graph())[person])
        var own = contacts.entries()[0]
        own.contact.photo = otherPicture
        let changed = PretendContacts([own])
        try ContactSaver(store: store, access: changed, folder: folder).remove(found)
        #expect(changed.entries()[0].contact.photo == otherPicture)
        #expect(changed.entries()[0].contact.identities.map(\.identity) == [work])
    }

    @Test func whatIsKeptIsNotAskedAgain() throws {
        let contacts = PretendContacts([entry("1", "Owen Achebe", work)]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        let profile = Identity(.linkedin, "owen-achebe"), person = try store.addPerson(named: "Owen Achebe", identities: [work, profile])
        _ = try saver.save(items(contacts))
        try store.unlink(profile)
        try store.keepLeftover(#require(try AddressBook(contacts.entries()).leftovers(for: store.graph())[person]))
        #expect(try AddressBook(contacts.entries()).leftovers(for: store.graph()).isEmpty)
        #expect(contacts.entries()[0].contact.identities.map(\.identity) == [work, profile])
    }

    @Test func editsReplaceTheOldValueAndUndoBringsItBack() throws {
        let new = Identity(.phone, "+12025550199")
        let mara = AddressBookEntry(id: "1", contact: ImportedContact(name: "Mara Lind", address: "3 Harbor Street", identities: [(mobile, "mobile"), (email, "home")]))
        let contacts = PretendContacts([mara]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        try store.importContacts([mara.contact])
        let person = try #require(try store.graph().people.keys.first)
        try store.setDetails([.address: "5 Mill Lane", .jobTitle: "Baker", .name: "Mara Berg"], of: person)
        try store.replace(mobile, byNew: new)

        let report = try saver.save(items(contacts)), after = contacts.entries()[0].contact
        #expect(after == ImportedContact(name: "Mara Berg", jobTitle: "Baker", address: "5 Mill Lane", identities: [(new, "mobile"), (email, "home")]))
        #expect(try items(contacts).isEmpty)
        // The next edit counts from what Contacts says now, also before an import.
        #expect(try store.setDetails([.address: "5 Mill Lane, Springfield"], of: person) == [.detail(.address, from: "5 Mill Lane", to: "5 Mill Lane, Springfield")])
        try store.setDetails([.address: "5 Mill Lane"], of: person)
        try store.importContacts([after])
        #expect(try store.people().count == 1)

        #expect(saver.undo(report.saved) == ContactSaver.Report())
        #expect(contacts.entries() == [mara])
        // The edits still hold here, so they are offered again.
        #expect(try items(contacts).first?.change.details.edits.count == 4)
    }

    @Test func takesOutAndPutsBack() throws {
        let owen = AddressBookEntry(id: "1", contact: ImportedContact(name: "Owen Achebe", birthday: Birthday(month: 2, day: 14), identities: [(mobile, "mobile"), (work, "work")]))
        let contacts = PretendContacts([owen]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        try store.importContacts([owen.contact])
        let person = try #require(try store.graph().people.keys.first)
        try store.unlink(work)
        let made = try store.setDetails([.birthday: ""], of: person), graph = try store.graph(), known = try #require(graph.person(person))
        let change = try #require(AddressBook([owen]).change(for: known, in: graph, adding: ContactDetails(edits: made + [.identity(work, to: nil)])))
        let report = try saver.save([.init(change, to: "1")])
        #expect(contacts.entries()[0].contact == ImportedContact(name: "Owen Achebe", identities: [(mobile, "mobile")]))
        #expect(try store.graph().person(person)?.birthday == nil)
        #expect(saver.undo(report.saved) == ContactSaver.Report())
        #expect(contacts.entries() == [owen])
        #expect(try store.graph().person(person)?.birthday == nil)
    }

    @Test func aDeathDayGoesThereAndBack() throws {
        let owen = entry("1", "Owen Achebe", mobile), day = Birthday(year: 2023, month: 12, day: 24)
        let contacts = PretendContacts([owen]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        try store.importContacts([owen.contact])
        let person = try #require(try store.graph().people.keys.first)
        try store.setDetails([.deathday: day.text], of: person)
        let report = try saver.save(items(contacts))
        #expect(contacts.entries()[0].contact.deathday == day)
        #expect(try items(contacts).isEmpty)
        #expect(saver.undo(report.saved) == ContactSaver.Report())
        #expect(contacts.entries() == [owen])
        #expect(try store.graph().person(person)?.deathday == day)
    }

    @Test func undoLeavesWhatChangedSince() throws {
        let owen = entry("1", "Owen Achebe", work), new = Identity(.email, "owen@new.example"), later = Identity(.email, "owen@later.example")
        let contacts = PretendContacts([owen]), saver = ContactSaver(store: store, access: contacts, folder: folder)
        try store.importContacts([owen.contact])
        try store.replace(work, byNew: new)
        let report = try saver.save(items(contacts)), changed = PretendContacts([entry("1", "Owen Achebe", later)])
        #expect(ContactSaver(store: store, access: changed, folder: folder).undo(report.saved).problems.isEmpty)
        #expect(changed.entries() == [entry("1", "Owen Achebe", later)])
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
