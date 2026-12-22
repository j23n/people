import Foundation
import Testing
@testable import PeopleKit

struct ConflictTests {
    /// Two devices that already know the same person and note.
    func pair() throws -> (PeopleStore, PeopleStore, person: EntityID, note: EntityID) {
        let (mac, iphone) = (try makeStore(), try makeStore())
        let person = try mac.addPerson(named: "Hanna Virtanen", identities: [phone("0171 2345678")])
        let note = try mac.addNote("Allergic to nuts.", about: person)
        try exchange([mac, iphone], number: 1)
        return (mac, iphone, person, note)
    }

    func expectSame(_ a: PeopleStore, _ b: PeopleStore) throws {
        #expect(try a.entities.fingerprint() == b.entities.fingerprint())
    }

    @Test func differentFieldsBothSurvive() throws {
        let (mac, iphone, person, _) = try pair()
        try mac.edit(person) { try $0.set(Field.address, "8 Mill Lane") }
        try iphone.edit(person) { try $0.set(Field.howMet, "Hiking group") }
        try exchange([mac, iphone], number: 2)
        for store in [mac, iphone] {
            #expect(try store.graph().person(person)?.address == "8 Mill Lane")
            #expect(try store.graph().person(person)?.howMet == "Hiking group")
        }
        try expectSame(mac, iphone)
    }

    @Test func sameFieldShowsOneAndOffersTheOther() throws {
        let (mac, iphone, person, _) = try pair()
        try mac.edit(person) { try $0.set(Field.address, "8 Mill Lane") }
        try iphone.edit(person) { try $0.set(Field.address, "14 Harbour Street") }
        try exchange([mac, iphone], number: 2)
        let shown = try #require(try mac.graph().person(person))
        #expect(try iphone.graph().person(person)?.address == shown.address)
        let versions = try #require(shown.conflicts[Field.address])
        #expect(versions.count == 2)
        #expect(versions[0].value.string == shown.address)
        #expect(Set(versions.map(\.device)) == [mac.device, iphone.device])
        #expect(try mac.entities.settled(since: .distantPast).map(\.field) == [Field.address])

        try iphone.use(versions[1], for: Field.address, of: person)
        try exchange([mac, iphone], number: 3)
        #expect(try mac.graph().person(person)?.address == versions[1].value.string)
        #expect(try mac.graph().person(person)?.conflicts.isEmpty == true)
        try expectSame(mac, iphone)
    }

    @Test func editsToOneNoteAreMerged() throws {
        let (mac, iphone, person, note) = try pair()
        try mac.setNote(note, text: "Allergic to nuts. Moving to Turku.")
        try iphone.setNote(note, text: "Very allergic to nuts.")
        try exchange([mac, iphone], number: 2)
        #expect(try mac.graph().notes[person]?.first?.text == "Very allergic to nuts. Moving to Turku.")
        #expect(try mac.entities.settled(since: .distantPast).map(\.outcome) == [.bothKept])
        try expectSame(mac, iphone)
    }

    @Test func deletedNoteStaysDeleted() throws {
        let (mac, iphone, person, note) = try pair()
        try iphone.delete(note)
        try exchange([mac, iphone], number: 2)
        #expect(try mac.graph().notes[person] == nil)
        try expectSame(mac, iphone)
    }

    @Test func deletedButEditedComesBackForReview() throws {
        let (mac, iphone, person, note) = try pair()
        try iphone.delete(note)
        try mac.setNote(note, text: "Allergic to nuts. Moving to Turku.")
        try exchange([mac, iphone], number: 2)
        for store in [mac, iphone] {
            #expect(try store.graph().notes[person]?.count == 1)
            guard case let .deletion(id, title, _, dispute, _) = try #require(try store.reviewItems().first) else { Issue.record("wrong item"); return }
            #expect(id == note)
            #expect(title == "Keep this note about Hanna?")
            #expect(dispute.deletedOn == iphone.device)
            #expect(dispute.editedOn == mac.device)
        }
        try expectSame(mac, iphone)

        try mac.keep(note)
        try exchange([mac, iphone], number: 3)
        #expect(try iphone.reviewItems().isEmpty)
        #expect(try iphone.graph().notes[person]?.count == 1)

        try iphone.delete(note)
        try exchange([mac, iphone], number: 4)
        #expect(try mac.graph().notes[person] == nil)
        #expect(try mac.reviewItems().isEmpty)
        try expectSame(mac, iphone)
    }

    @Test func oneNumberLinkedToTwoPeopleAsks() throws {
        let (mac, iphone, hanna, _) = try pair()
        let owen = try mac.addPerson(named: "Owen Achebe")
        try exchange([mac, iphone], number: 2)
        let number = phone("0171 5550187")
        try mac.link(number, to: owen)
        try iphone.link(number, to: hanna)
        try exchange([mac, iphone], number: 3)
        #expect(try mac.graph().owner(of: number) == iphone.graph().owner(of: number))
        guard case let .identity(identity, choices) = try #require(try mac.reviewItems().first) else { Issue.record("wrong item"); return }
        #expect(identity == number)
        #expect(Set(choices.map(\.person.id)) == [owen, hanna])
        try mac.link(number, to: owen)
        try exchange([mac, iphone], number: 4)
        #expect(try iphone.graph().owner(of: number) == owen)
        #expect(try iphone.reviewItems().isEmpty)
    }

    @Test func oppositeMergesBecomeOnePerson() throws {
        let (mac, iphone, hanna, _) = try pair()
        let other = try mac.addPerson(named: "H. Virtanen")
        try exchange([mac, iphone], number: 2)
        try mac.merge(other, into: hanna)
        try iphone.merge(hanna, into: other)
        try exchange([mac, iphone], number: 3)
        #expect(try mac.graph().people.count == 1)
        #expect(try mac.graph().people.keys.map(\.self) == iphone.graph().people.keys.map(\.self))
    }

    @Test func purgingErasesOnlyWhatEveryoneSaw() throws {
        let (mac, _, _, note) = try pair()
        try mac.delete(note)
        #expect(try mac.entities.purge { _, _ in true } == 0, "not uploaded yet")
        _ = try mac.entities.takeOutbox(number: 2)
        #expect(try mac.entities.purge { _, number in number < 2 } == 0)
        #expect(try mac.entities.purge { _, number in number <= 2 } == 1)
        #expect(try mac.entities.snapshot().entries.contains { $0.entity == note } == false)
    }
}
