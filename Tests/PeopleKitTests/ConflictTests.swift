import Foundation
import Testing
@testable import PeopleKit

struct ConflictTests {
    /// Two devices that already know the same person and note.
    func pair() async throws -> (TestVault, PeopleStore, PeopleStore, person: PeopleKit.EntityID, note: PeopleKit.EntityID) {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let person = try mac.addPerson(named: "Hanna Virtanen", identities: [phone("0171 2345678")])
        let note = try mac.addNote("Allergic to nuts.", about: person)
        try await vault.exchange()
        return (vault, mac, iphone, person, note)
    }

    @Test func differentFieldsBothSurvive() async throws {
        let (vault, mac, iphone, person, _) = try await pair()
        try mac.edit(person) { $0.set(Field.address, "8 Mill Lane") }
        try iphone.edit(person) { $0.set(Field.howMet, "Hiking group") }
        try await vault.exchange()
        for store in [mac, iphone] {
            #expect(try store.graph().person(person)?.address == "8 Mill Lane")
            #expect(try store.graph().person(person)?.howMet == "Hiking group")
        }
        try vault.expectSame()
    }

    @Test func sameFieldShowsOneAndOffersTheOther() async throws {
        let (vault, mac, iphone, person, _) = try await pair()
        try mac.edit(person) { $0.set(Field.address, "8 Mill Lane") }
        try iphone.edit(person) { $0.set(Field.address, "14 Harbour Street") }
        try await vault.exchange()
        let shown = try #require(try mac.graph().person(person))
        #expect(try iphone.graph().person(person)?.address == shown.address)
        let versions = try #require(shown.conflicts[Field.address])
        #expect(versions.count == 2)
        #expect(versions[0].value.string == shown.address)
        #expect(await Set(versions.map(\.device)) == [vault.mac.id, vault.iphone.id])
        #expect(try mac.entities.settled(since: .distantPast).map(\.field) == [Field.address])

        try iphone.use(versions[1], for: Field.address, of: person)
        try await vault.exchange()
        #expect(try mac.graph().person(person)?.address == versions[1].value.string)
        #expect(try mac.graph().person(person)?.conflicts.isEmpty == true)
        try vault.expectSame()
    }

    @Test func editsToOneNoteAreMerged() async throws {
        let (vault, mac, iphone, person, note) = try await pair()
        try mac.setNote(note, text: "Allergic to nuts. Moving to Turku.")
        try iphone.setNote(note, text: "Very allergic to nuts.")
        try await vault.exchange()
        #expect(try mac.graph().notes[person]?.first?.text == "Very allergic to nuts. Moving to Turku.")
        #expect(try mac.entities.settled(since: .distantPast).map(\.outcome) == [.bothKept])
        try vault.expectSame()
    }

    @Test func deletedNoteStaysDeleted() async throws {
        let (vault, mac, iphone, person, note) = try await pair()
        try iphone.delete(note)
        try await vault.exchange()
        #expect(try mac.graph().notes[person] == nil)
        try vault.expectSame()
    }

    @Test func deletedButEditedComesBackForReview() async throws {
        let (vault, mac, iphone, person, note) = try await pair()
        try iphone.delete(note)
        try mac.setNote(note, text: "Allergic to nuts. Moving to Turku.")
        try await vault.exchange()
        for store in [mac, iphone] {
            #expect(try store.graph().notes[person]?.count == 1)
            guard case let .deletion(id, title, _, dispute, _) = try #require(try store.reviewItems().first) else { Issue.record("wrong item"); return }
            #expect(id == note)
            #expect(title == "Keep this note about Hanna?")
            #expect(await dispute.deletedOn == vault.iphone.id)
            #expect(await dispute.editedOn == vault.mac.id)
        }
        try vault.expectSame()

        try mac.keep(note)
        try await vault.exchange()
        #expect(try iphone.reviewItems().isEmpty)
        #expect(try iphone.graph().notes[person]?.count == 1)

        try iphone.delete(note)
        try await vault.exchange()
        #expect(try mac.graph().notes[person] == nil)
        #expect(try mac.reviewItems().isEmpty)
        try vault.expectSame()
    }

    @Test func oneNumberLinkedToTwoPeopleAsks() async throws {
        let (vault, mac, iphone, hanna, _) = try await pair()
        let owen = try mac.addPerson(named: "Owen Achebe")
        try await vault.exchange()
        let number = phone("0171 5550187")
        try mac.link(number, to: owen)
        try iphone.link(number, to: hanna)
        try await vault.exchange()
        #expect(try mac.graph().owner(of: number) == iphone.graph().owner(of: number))
        guard case let .identity(identity, choices) = try #require(try mac.reviewItems().first) else { Issue.record("wrong item"); return }
        #expect(identity == number)
        #expect(Set(choices.map(\.person.id)) == [owen, hanna])
        try mac.link(number, to: owen)
        try await vault.exchange()
        #expect(try iphone.graph().owner(of: number) == owen)
        #expect(try iphone.reviewItems().isEmpty)
    }

    @Test func oppositeMergesBecomeOnePerson() async throws {
        let (vault, mac, iphone, hanna, _) = try await pair()
        let other = try mac.addPerson(named: "H. Virtanen")
        try await vault.exchange()
        try mac.merge(other, into: hanna)
        try iphone.merge(hanna, into: other)
        try await vault.exchange()
        #expect(try mac.graph().people.count == 1)
        #expect(try mac.graph().people.keys.map(\.self) == iphone.graph().people.keys.map(\.self))
    }
}
