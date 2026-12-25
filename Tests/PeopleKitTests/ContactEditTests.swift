import Foundation
import Testing
@testable import PeopleKit

@Suite struct ContactEditTests {
    private let mobile = phone("0171 2345678"), newMobile = phone("0172 7654321"), work = phone("030 1234567"), email = Identity(.email, "mara@example.com")
    private let old = "3 Harbor Street, Springfield", new = "5 Mill Lane, Springfield"

    private func contact(_ identities: [Identity], named name: String = "Mara Lind", address: String? = nil, birthday: Birthday? = nil, organisation: String? = nil) -> ImportedContact {
        ImportedContact(name: name, organisation: organisation, birthday: birthday, address: address, identities: identities.map { ($0, nil) })
    }
    private func entry(_ id: String, _ contact: ImportedContact) -> AddressBookEntry { AddressBookEntry(id: id, contact: contact) }
    private func listed(_ store: PeopleStore, _ contacts: ImportedContact...) throws -> [ContactChange] {
        try AddressBook(contacts.enumerated().map { entry("\($0)", $1) }).changes(for: store.graph())
    }
    private func offered(_ store: PeopleStore, _ person: EntityID, _ added: ContactDetails, _ contacts: ImportedContact...) throws -> ContactChange? {
        let graph = try store.graph(), person = try #require(graph.person(person))
        return AddressBook(contacts.enumerated().map { entry("\($0)", $1) }).change(for: person, in: graph, adding: added)
    }
    private func imported(_ contact: ImportedContact) throws -> (store: PeopleStore, mara: EntityID) {
        let store = try makeStore()
        try store.importContacts([contact])
        return (store, try #require(try store.graph().people.keys.first))
    }

    @Test func aChangedAddressIsOfferedWhileContactsHasTheOldOne() throws {
        let there = contact([mobile], address: old), (store, mara) = try imported(there)
        let made = try store.setDetails([.address: new], of: mara)
        #expect(made == [.detail(.address, from: old, to: new)])
        #expect(try listed(store, there) == [ContactChange(person: mara, name: "Mara Lind", details: ContactDetails(edits: made), target: .existing(entry("0", there)))])
        #expect(try offered(store, mara, ContactDetails(edits: made), there)?.details.edits == made)
        // Another device may write it a little differently.
        #expect(try listed(store, contact([mobile], address: "3 Harbor Street\nSpringfield")).count == 1)
        // Someone changed it in Contacts since. That one stays.
        #expect(try listed(store, contact([mobile], address: "9 Garden Row")).isEmpty)
        #expect(try listed(store, contact([mobile], address: new)).isEmpty)
        #expect(try store.setDetails([.address: old], of: mara).isEmpty)
        #expect(try listed(store, there).isEmpty)
    }

    @Test func everyDetailCanChange() throws {
        let there = contact([mobile], birthday: Birthday(month: 1, day: 30), organisation: "Acme"), (store, mara) = try imported(there)
        let made = try store.setDetails([.name: "Mara Berg", .birthday: "1990-01-30", .organisation: "Renner & Co", .jobTitle: "Baker"], of: mara)
        let edits = try #require(try listed(store, there).first).details.edits
        #expect(Set(edits) == Set(made))
        #expect(made.count == 4 && made.contains(.detail(.jobTitle, from: nil, to: "Baker")))
    }

    /// Earlier versions kept no note, so nothing says which one is newer.
    @Test func whatWasTypedBeforeIsNotAnEdit() throws {
        let there = contact([mobile], address: old), (store, mara) = try imported(there)
        try store.edit(mara) {
            $0.set(Field.address, new)
            $0.set(Field.name, "Mimi")
        }
        #expect(try listed(store, there).isEmpty)
    }

    @Test func theImportKeepsAnEdit() throws {
        let there = contact([mobile], address: old), (store, mara) = try imported(there)
        try store.setDetails([.address: new], of: mara)
        try store.importContacts([there])
        #expect(try store.graph().person(mara)?.address == new)
        #expect(try listed(store, there).count == 1)
    }

    @Test func takingOutIsOnlyOfferedAtOnce() throws {
        let there = contact([mobile], address: old, birthday: Birthday(month: 1, day: 30)), (store, mara) = try imported(there)
        let made = try store.setDetails([.address: "", .birthday: ""], of: mara)
        #expect(made.allSatisfy(\.takesOut) && made.count == 2)
        #expect(try listed(store, there).isEmpty)
        #expect(try offered(store, mara, ContactDetails(edits: made), there)?.details.edits == made)
        // It stays away here, until Contacts has another one.
        try store.importContacts([there])
        #expect(try store.graph().person(mara)?.address == nil)
        #expect(try store.graph().person(mara)?.birthday == nil)
        try store.importContacts([contact([mobile], address: "9 Garden Row")])
        #expect(try store.graph().person(mara)?.address == "9 Garden Row")
    }

    @Test func aNewNumberReplacesTheOldOne() throws {
        let there = contact([mobile, work]), (store, mara) = try imported(there)
        let made = try store.replace(mobile, byNew: newMobile)
        let edit = ContactEdit.identity(mobile, to: newMobile)
        #expect(try listed(store, there).map(\.details) == [ContactDetails(edits: [edit])])
        #expect(try offered(store, mara, ContactDetails(identities: [newMobile], edits: [edit]), there)?.details == ContactDetails(edits: [edit]))
        // Its history stays theirs, but nothing new goes there.
        let person = try #require(try store.graph().person(mara))
        #expect(Set(person.identities) == [mobile, newMobile, work] && Set(person.identities(.phone)) == [newMobile, work])
        #expect(try !Export.vCards(from: store).contains(mobile.value))
        // Without the old one there, the new one is only added.
        #expect(try listed(store, contact([work])).map(\.details) == [ContactDetails(identities: [newMobile])])
        #expect(try listed(store, contact([mobile, work, newMobile])).isEmpty)

        try store.undo(made)
        #expect(try Set(store.graph().person(mara)?.current ?? []) == [mobile, work])
        #expect(try store.graph().owner(of: newMobile) == nil)
        #expect(try listed(store, there).isEmpty)
    }

    @Test func aNumberCanChangeTwiceAndBack() throws {
        let there = contact([mobile]), (store, mara) = try imported(there), third = phone("0173 1111111")
        try store.replace(mobile, byNew: newMobile)
        try store.replace(newMobile, byNew: third)
        #expect(try listed(store, there).map(\.details.edits) == [[.identity(mobile, to: third)]])
        #expect(try offered(store, mara, ContactDetails(identities: [third], edits: [.identity(newMobile, to: third)]), there)?.details.edits == [.identity(mobile, to: third)])
        try store.replace(third, byNew: mobile)
        #expect(try store.graph().person(mara)?.current == [mobile])
        #expect(try listed(store, there).isEmpty)
        // Contacts has the new one already, and gets the old one back.
        #expect(try offered(store, mara, ContactDetails(identities: [mobile], edits: [.identity(third, to: mobile)]), contact([third]))?.details.edits == [.identity(third, to: mobile)])
        try store.useAgain(third)
        #expect(try Set(store.graph().person(mara)?.current ?? []) == [mobile, third])
    }

    @Test func twoDevicesThatDisagreeKeepOneNumber() throws {
        let (store, mara) = try imported(contact([mobile, newMobile]))
        try store.replace(mobile, byNew: newMobile)
        try store.edit(newMobile.linkID) { $0.set(Field.replacedBy, mobile.key) }
        #expect(try store.graph().person(mara)?.current.count == 1)
    }

    @Test func anUnlinkedNumberIsOfferedForTakingOut() throws {
        let there = contact([mobile, work]), (store, mara) = try imported(there), removal = ContactDetails(edits: [.identity(work, to: nil)])
        try store.unlink(work)
        #expect(try listed(store, there).isEmpty)
        #expect(try offered(store, mara, removal, there) == ContactChange(person: mara, name: "Mara Lind", details: removal, target: .existing(entry("0", there))))
        #expect(try offered(store, mara, removal, contact([mobile])) == nil)
        // A family can share one, and only this contact is meant.
        #expect(try offered(store, mara, removal, contact([work], named: "Owen Lind"), there)?.target == .existing(entry("1", there)))
        // Also when it was the only one.
        try store.unlink(mobile)
        #expect(try offered(store, mara, ContactDetails(edits: [.identity(mobile, to: nil)]), there) != nil)
    }

    @Test func anEditAloneMakesNoContact() throws {
        let store = try makeStore(), mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        let made = try store.setDetails([.organisation: "Acme"], of: mara)
        #expect(try offered(store, mara, ContactDetails(edits: made)) == nil)
        #expect(try offered(store, mara, ContactDetails(address: new, edits: made))?.target == .new)
        #expect(try offered(store, mara, ContactDetails(edits: made), contact([mobile]))?.details == ContactDetails(edits: made))
    }

    @Test func aNumberThatMovesIsOfferedForItsNewOwner() throws {
        let there = contact([mobile, work]), (store, _) = try imported(there), owen = try store.addPerson(named: "Owen Achebe", identities: [email])
        try store.unlink(work, movingTo: owen)
        let theirs = contact([email], named: "Owen Achebe")
        #expect(try offered(store, owen, ContactDetails(identities: [work]), there, theirs)?.details.identities == [work])
    }

    @Test func aContactKnownOnlyByNameKeepsItsName() throws {
        let there = contact([], address: old), (store, mara) = try imported(there)
        try store.setDetails([.name: "Mara Berg", .address: new], of: mara)
        #expect(try listed(store, there).map(\.details.edits) == [[.detail(.address, from: old, to: new)]])
    }

    @Test func ofTwoContactsTheOneWithTheOldValueIsMeant() throws {
        let first = contact([mobile]), second = contact([work], address: old), (store, mara) = try imported(second)
        try store.link(mobile, to: mara)
        try store.setDetails([.address: new], of: mara)
        #expect(try listed(store, first, second).map(\.target) == [.existing(entry("1", second))])
    }

    @Test func saysWhatChanges() {
        let phrases = Phrases(now: Date()), edit = ContactEdit.identity(mobile, to: newMobile)
        #expect(phrases.details(ContactDetails(identities: [newMobile, email], edits: [edit])) == "Phone \(newMobile.formatted) instead of \(mobile.formatted), email mara@example.com")
        #expect(phrases.details(ContactDetails(edits: [.detail(.address, from: old, to: nil), .identity(work, to: nil)])) == "No address, no phone \(work.formatted)")
        #expect(phrases.details(ContactDetails(edits: [.detail(.organisation, from: nil, to: "Acme"), .detail(.name, from: "Mara Lind", to: "Mara Berg")])) == "Company Acme, name Mara Berg instead of Mara Lind")
    }
}
