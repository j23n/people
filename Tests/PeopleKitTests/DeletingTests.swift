import Foundation
import Testing
@testable import PeopleKit

struct DeletingTests {
    let now = date(2026, 12, 22), store: PeopleStore
    let mobile = phone("0171 2345678"), email = Identity(.email, "mara@example.com")

    init() throws { store = try makeStore() }

    private var contact: ImportedContact { ImportedContact(name: "Mara Lindqvist", identities: [(mobile, "mobile")]) }

    @Test func notesGoAndMessagesStay() throws {
        let mara = try store.addPerson(named: "Mara Lindqvist", identities: [mobile]), owen = try store.addPerson(named: "Owen Achebe")
        try store.addNote("Allergic to nuts.", about: mara)
        let kept = try store.addNote("Looking for a flat.", about: owen)
        try store.addReminder("Return the book", about: mara, on: now)
        try store.history.save([text("1", mobile, "Hello", at: date(2026, 12, 1))])
        try store.deletePerson(mara)

        #expect(try store.people(now: now).map(\.name) == ["Owen Achebe"])
        #expect(try store.entities.records(.note).map(\.id) == [kept])
        #expect(try store.entities.records(.reminder).isEmpty)
        #expect(try store.log(now: now).entries.map(\.detail).contains("Hello"))
        // Nobody asks whose number it is.
        #expect(try store.unnamed(now: now).isEmpty)
        #expect(try store.reviewItems().isEmpty)
    }

    @Test func contactsDoNotBringThemBack() throws {
        try store.importContacts([contact])
        let imported = try #require(try store.graph().people.keys.first)
        try store.deletePerson(imported)
        try store.importContacts([contact])
        #expect(try store.graph().people.isEmpty)
    }

    @Test func contactsDoNotBringBackSomeoneAddedByHand() throws {
        let mara = try store.addPerson(named: "Mara", identities: [mobile])
        try store.deletePerson(mara)
        try store.importContacts([contact])
        #expect(try store.graph().people.isEmpty)
    }

    @Test func everyoneMergedIntoThemGoes() throws {
        let first = try store.addPerson(named: "Mara Lindqvist", identities: [mobile]), second = try store.addPerson(named: "Mara Lind", identities: [email])
        try store.merge(second, into: first)
        try store.addNote("Sails.", about: second)
        try store.deletePerson(second)
        #expect(try store.graph().people.isEmpty)
        #expect(try store.entities.records(.person, .note).isEmpty)
    }

    @Test func theirNumberCanBeGivenToSomeone() throws {
        let mara = try store.addPerson(named: "Mara Lindqvist", identities: [mobile])
        try store.deletePerson(mara)
        let again = try store.addPerson(named: "Mara Lindqvist")
        try store.link(mobile, to: again)
        #expect(try store.graph().person(again)?.identities == [mobile])
    }

    @Test func eventsForgetThem() throws {
        let mara = try store.addPerson(named: "Mara Lindqvist"), owen = try store.addPerson(named: "Owen Achebe")
        try store.history.save([HistoryItem(id: "dinner", channel: .meeting, direction: .none, date: date(2026, 12, 19), participants: [], title: "Dinner", duration: 3600)])
        store.didChange()
        try store.setPeople([mara, owen], at: "dinner", everyTime: false)
        try store.deletePerson(mara)
        let event = try #require(try store.event("dinner", now: now))
        #expect(event.people == [owen])
        #expect(event.unknown.isEmpty)
        #expect(try store.search("dinner", now: now).events.map(\.text) == ["Owen Achebe"])
    }
}
