import Foundation
import Testing
@testable import PeopleKit

@Suite struct ContactSavingTests {
    private let mobile = phone("0171 2345678"), work = phone("030 1234567"), email = Identity(.email, "mara@example.com")

    private func entry(_ id: String, _ name: String, _ identities: [Identity] = [], birthday: Birthday? = nil, address: String? = nil) -> AddressBookEntry {
        AddressBookEntry(id: id, contact: ImportedContact(name: name, birthday: birthday, address: address, identities: identities.map { ($0, nil) }))
    }

    private func changes(_ store: PeopleStore, _ entries: AddressBookEntry...) throws -> [ContactChange] { try AddressBook(entries).changes(for: store.graph()) }

    @Test func someoneNewIsOffered() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile, email, Identity(.signal, "abc"), Identity(.linkedin, "mara")])
        #expect(try changes(store, entry("1", "Owen Achebe", [work])) == [
            ContactChange(person: mara, name: "Mara Lind", details: ContactDetails(identities: [email, mobile, Identity(.linkedin, "mara")]), target: .new),
        ])
    }

    @Test func aNameAloneIsNotOffered() throws {
        let store = try makeStore()
        try store.addPerson(named: "Mara Lind")
        try store.addPerson(named: "Owen Achebe", identities: [Identity(.signal, "abc")])
        try store.addPerson(named: mobile.formatted, identities: [mobile])
        #expect(try changes(store).isEmpty)
    }

    @Test func onlyWhatIsMissingIsAdded() throws {
        let store = try makeStore()
        let contact = entry("1", "Mara Lind", [mobile])
        try store.importContacts([contact.contact])
        #expect(try changes(store, contact).isEmpty)
        let mara = try #require(try store.graph().owner(of: mobile))
        try store.link(email, to: mara)
        try store.edit(mara) {
            $0.set(Field.birthday, "1990-01-30")
            $0.set(Field.address, "14 Garden Row")
            $0.set(Field.name, "Mara")
        }
        #expect(try changes(store, contact) == [ContactChange(
            person: mara, name: "Mara", details: ContactDetails(identities: [email], birthday: Birthday(year: 1990, month: 1, day: 30), address: "14 Garden Row"), target: .existing(contact)
        )])
    }

    @Test func offersOnlyWhatWasJustAdded() throws {
        let all = ContactDetails(identities: [email, work], birthday: Birthday(month: 1, day: 30), address: "14 Garden Row")
        let change = ContactChange(person: EntityID.new(.person), name: "Mara", details: all, target: .existing(entry("1", "Mara", [mobile])))
        #expect(change.limited(to: ContactDetails(identities: [work]))?.details == ContactDetails(identities: [work]))
        #expect(change.limited(to: ContactDetails(birthday: Birthday(month: 1, day: 30)))?.details == ContactDetails(birthday: Birthday(month: 1, day: 30)))
        #expect(change.limited(to: ContactDetails(identities: [mobile])) == nil)
        var new = change
        new.target = .new
        #expect(new.limited(to: ContactDetails(identities: [work])) == new)
    }

    @Test func aDifferentBirthdayOrAddressStays() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        try store.edit(mara) {
            $0.set(Field.birthday, "1990-01-30")
            $0.set(Field.address, "14 Garden Row")
        }
        #expect(try changes(store, entry("1", "Mara Lind", [mobile], birthday: Birthday(month: 2, day: 1), address: "3 Harbour Street")).isEmpty)
    }

    @Test func whatWasTakenOutOfContactsIsNotOfferedAgain() throws {
        let store = try makeStore()
        try store.importContacts([ImportedContact(name: "Mara Lind", identities: [(mobile, "mobile"), (work, nil)]), ImportedContact(name: "Owen Achebe", identities: [(email, nil)])])
        #expect(try changes(store, entry("1", "Mara Lind", [mobile])).isEmpty)
        #expect(try changes(store, entry("1", "Mara Lind", [work])).isEmpty)
    }

    /// A number added in the app counts as being in Contacts once it was seen there.
    @Test func savedNumbersThatAreTakenOutStayOut() throws {
        let store = try makeStore()
        try store.importContacts([ImportedContact(name: "Mara Lind", identities: [(mobile, nil)])])
        try store.link(email, to: store.graph().owner(of: mobile))
        #expect(try changes(store, entry("1", "Mara Lind", [mobile])).count == 1)
        try store.importContacts([ImportedContact(name: "Mara Lind", identities: [(mobile, nil), (email, nil)])])
        #expect(try changes(store, entry("1", "Mara Lind", [mobile])).isEmpty)
    }

    @Test func namesakesAreAskedAbout() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        let first = entry("1", "Lind, Mara", [work]), second = entry("2", "Mara Lind")
        #expect(try changes(store, first, second).map(\.target) == [.unclear([first, second])])
        #expect(try changes(store, first).map(\.target) == [.unclear([first])])
        // The other one was marked as someone else.
        let other = try store.addPerson(named: "Mara Lind", identities: [work])
        try store.markDistinct(mara, other)
        #expect(try changes(store, first).map(\.target) == [.new])
    }

    @Test func aFamilyNumberFindsTheContactWithTheName() throws {
        let store = try makeStore()
        let anna = entry("1", "Anna Berg", [work]), ben = entry("2", "Ben Berg", [work])
        try store.importContacts([anna.contact, ben.contact])
        #expect(try changes(store, anna, ben).isEmpty)
        let owner = try #require(try store.graph().owner(of: work))
        try store.link(email, to: owner)
        #expect(try changes(store, anna, ben).map(\.target) == [.existing(anna)])
    }

    @Test func twoContactsOfOnePersonAreReadTogether() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile, work])
        let first = entry("1", "Mara Lind", [mobile]), second = entry("2", "Mara Lind", [work])
        #expect(try changes(store, first, second).isEmpty)
        try store.link(email, to: mara)
        #expect(try changes(store, first, second) == [ContactChange(person: mara, name: "Mara Lind", details: ContactDetails(identities: [email]), target: .unclear([first, second]))])
    }

    @Test func mergingOffersWhatTheContactLacks() throws {
        let store = try makeStore()
        let contact = entry("1", "Mara Lind", [mobile])
        try store.importContacts([contact.contact])
        let mara = try #require(try store.graph().owner(of: mobile))
        let typed = try store.addPerson(named: "Mara", identities: [email])
        try store.merge(typed, into: mara)
        #expect(try changes(store, contact) == [ContactChange(person: mara, name: "Mara", details: ContactDetails(identities: [email]), target: .existing(contact))])
    }

    /// Saving someone must not make them appear twice after the next import.
    @Test func aSavedPersonStaysOnePerson() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile, email])
        let saved = entry("1", "Mara Lind", [mobile, email])
        try store.importContacts([entry("0", "Owen Achebe", [work]).contact, saved.contact])
        #expect(try Set(store.people().map(\.name)) == ["Mara Lind", "Owen Achebe"])
        #expect(try store.graph().person(mara)?.contactNames == ["Mara Lind"])
        #expect(try changes(store, saved, entry("0", "Owen Achebe", [work])).isEmpty)
    }

    @Test func undoingPutsThemBackOnTheList() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        try store.importContacts([ImportedContact(name: "Mara Lind", identities: [(mobile, "mobile")])])
        #expect(try changes(store).isEmpty)
        try store.forgetContact(of: mara, ContactDetails(identities: [mobile]), wasNew: true)
        #expect(try changes(store).map(\.target) == [.new])
    }

    @Test func wording() {
        let phrases = Phrases(calendar: berlin, locale: Locale(identifier: "en_GB"))
        let all = ContactDetails(identities: [email, phone("+4917123456789")], birthday: Birthday(month: 2, day: 29), address: "14 Garden Row")
        #expect(phrases.details(all) == "Email mara@example.com, phone \(phone("+4917123456789").formatted), address 14 Garden Row, birthday 29 February")
        #expect(phrases.details(ContactDetails(identities: [email], birthday: Birthday(month: 1, day: 30)), isPlain: true) == "mara@example.com, birthday 30 January")
        #expect(phrases.details(ContactDetails(address: "14 Garden Row")) == "Address 14 Garden Row")
        let photo = Photo(source: .linkedin, identity: Identity(.linkedin, "mara"), version: "1", look: "1")
        #expect(phrases.details(ContactDetails(identities: [Identity(.linkedin, "mara")], photo: photo)) == "LinkedIn profile, photo")
        #expect(phrases.details(ContactDetails(identities: [Identity(.linkedin, "mara")], photo: photo), isPlain: true) == "LinkedIn profile, photo")
        #expect(phrases.details(ContactDetails(photo: photo)) == "Photo")
    }
}
