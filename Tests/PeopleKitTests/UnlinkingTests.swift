import Foundation
import Testing
@testable import PeopleKit

struct UnlinkingTests {
    let now = date(2026, 12, 22)
    let profile = Identity(.linkedin, "mara-lindqvist"), number = phone("0171 2345678")

    private func message(_ id: String, _ who: Identity, _ direction: HistoryItem.Direction = .incoming) -> HistoryItem {
        HistoryItem(id: id, channel: who.kind == .linkedin ? .linkedin : .message, direction: direction, date: date(2026, 12, 1), participants: [who], text: "Hello \(id)")
    }

    /// Someone with a phone number, and a LinkedIn profile that isn't theirs.
    private func wrong(name: String = "Mara Lindqvist") throws -> (PeopleStore, PeopleKit.EntityID) {
        let store = try makeStore()
        let mara = try store.addPerson(named: name, identities: [number, profile])
        try store.history.save([message("1", number), message("2", profile)])
        try store.history.saveNames([profile: "Mara Lindqvist"])
        try store.importProfiles([ImportedProfile(identity: profile, organisation: "Harbour Labs", jobTitle: "Engineer")])
        return (store, mara)
    }

    @Test func messagesGoToReviewWithTheAccount() throws {
        let (store, mara) = try wrong()
        #expect(try store.timeline(.person(mara), now: now).entries.first?.amount == "2 messages")
        try store.unlink(profile)
        #expect(try store.graph().person(mara)?.identities == [number])
        #expect(try store.timeline(.person(mara), now: now).entries.map(\.detail) == ["Hello 1"])
        // Nobody answered it, which would keep any other profile out of these.
        #expect(try store.unnamed(now: now).map(\.id) == [.unnamed(profile)])
        #expect(try store.timeline(.unnamed(profile), now: now).entries.map(\.detail) == ["Hello 2"])
        #expect(try store.log(now: now).entries.count == 2)
        #expect(try store.history.count == 2)
        try store.ignore(profile)
        #expect(try store.unnamed(now: now).isEmpty)
    }

    @Test func whatLinkedInSaidGoesToo() throws {
        let (store, mara) = try wrong()
        #expect(try store.graph().person(mara)?.organisation == "Harbour Labs")
        try store.unlink(profile)
        #expect(try store.graph().person(mara)?.organisation == nil)
        #expect(try store.graph().person(mara)?.jobTitle == nil)
    }

    @Test func theSameMatchIsNotMadeAgain() throws {
        let email = Identity(.email, "mara@example.com")
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lindqvist", identities: [email])
        let imported = [ImportedProfile(identity: profile, email: email, organisation: "Harbour Labs")]
        try store.history.saveNames([profile: "Mara Lindqvist"])
        try store.importProfiles(imported)
        #expect(try store.graph().owner(of: profile) == mara)
        try store.unlink(profile)
        try store.importProfiles(imported)
        #expect(try store.graph().owner(of: profile) == nil)
        #expect(try store.graph().person(mara)?.organisation == nil)
        #expect(try store.reviewItems().isEmpty)
        // It can be linked again even though there is no message with it.
        #expect(try store.unnamed(now: now).map(\.id) == [.unnamed(profile)])

        // Someone else with that name is still a good guess.
        let other = try store.addPerson(named: "Mara Lindqvist")
        try store.markDistinct(mara, other)
        guard case let .knownName(identity, _, person) = try #require(try store.reviewItems().first) else { Issue.record("wrong item"); return }
        #expect(identity == profile)
        #expect(person.id == other)
    }

    @Test func movesToSomeoneElse() throws {
        let (store, mara) = try wrong()
        let owen = try store.addPerson(named: "Owen Achebe")
        let unlinked = try store.unlink(profile, movingTo: owen)
        #expect(try store.graph().owner(of: profile) == owen)
        #expect(try store.graph().person(owen)?.organisation == "Harbour Labs")
        #expect(try store.graph().person(mara)?.organisation == nil)
        #expect(try store.unnamed(now: now).isEmpty)
        // And back again.
        try store.unlink(profile, movingTo: mara)
        #expect(try store.graph().owner(of: profile) == mara)
        #expect(try store.graph().unlinked[profile] == [owen])
        try store.undo(unlinked)
        #expect(try store.graph().owner(of: profile) == mara)
    }

    @Test func undoPutsEverythingBack() throws {
        let (store, mara) = try wrong()
        try store.ignore(profile)
        let before = try store.entities.records(.person, .link, .dismissal).map(\.fields)
        let owen = try store.addPerson(named: "Owen Achebe")
        for other in [nil, owen] {
            try store.undo(store.unlink(profile, movingTo: other))
            #expect(try store.entities.records(.person, .link, .dismissal).filter { $0.id != owen }.map(\.fields.keys) == before.map(\.keys))
            #expect(try store.graph().owner(of: profile) == mara)
            #expect(try store.graph().person(mara)?.jobTitle == "Engineer")
            #expect(try store.graph().person(owen)?.jobTitle == nil)
            #expect(try store.graph().unlinked.isEmpty)
        }
    }

    @Test func linkingAgainByHandCounts() throws {
        let (store, mara) = try wrong()
        try store.unlink(profile)
        try store.link(profile, to: mara)
        #expect(try store.graph().unlinked.isEmpty)
        #expect(try store.graph().owner(of: profile) == mara)
    }

    @Test func undoingALinkRemembersWhoItIsNot() throws {
        let store = try makeStore()
        // No message with it would show it otherwise.
        let mara = try store.addPerson(named: "Mara Lindqvist", identities: [profile]), owen = try store.addPerson(named: "Owen Achebe")
        try store.history.saveNames([profile: "Mara Lindqvist"])
        try store.unlink(profile)
        for person in [mara, owen] {
            try store.undo(store.link(profile, to: person))
            #expect(try store.graph().owner(of: profile) == nil)
            #expect(try store.unnamed(now: now).map(\.id) == [.unnamed(profile)])
            #expect(try store.reviewItems().isEmpty)
        }
    }

    @Test func leavesEveryoneThePersonWasMergedWith() throws {
        let (store, mara) = try wrong()
        let other = try store.addPerson(named: "Mara L.")
        try store.merge(mara, into: other)
        try store.unlink(profile)
        #expect(try store.graph().person(other)?.identities == [number])
        #expect(try store.reviewItems().isEmpty)
        try store.separate(mara)
        #expect(try store.graph().person(mara)?.identities == [number])
        #expect(try store.reviewItems().isEmpty)
    }

    @Test func contactsDoNotBringItBack() throws {
        let store = try makeStore()
        let mara = ImportedContact(name: "Mara Lindqvist", birthday: Birthday(month: 12, day: 27), identities: [(number, "mobile")])
        // Named here first, so the person doesn't have the contact's own identifier.
        let id = try store.addPerson(named: "Mara", identities: [number])
        try store.importContacts([mara])
        let owen = try store.addPerson(named: "Owen Achebe")
        for other in [nil, owen] {
            try store.undo(store.unlink(number, movingTo: other))
            try store.unlink(number, movingTo: other)
            try store.importContacts([mara])
            let graph = try store.graph()
            #expect(graph.owner(of: number) == other)
            #expect(Set(graph.people.keys) == [id, owen])
            #expect(graph.person(owen)?.birthday == nil)
            #expect(graph.person(id)?.birthday?.month == 12)
            try store.link(number, to: id)
        }
        // Mara's contact isn't Owen's because it still has the number.
        try store.unlink(number, movingTo: owen)
        try store.edit(owen) { $0.set(Field.address, "3 Harbour Street") }
        let graph = try store.graph(), book = AddressBook([AddressBookEntry(id: "1", contact: mara)])
        #expect(book.change(for: try #require(graph.person(owen)), in: graph).map { $0.target == .new } ?? true)
    }

    @Test func aNumberFoundLaterDoesNotLinkIt() throws {
        let store = try makeStore(), account = Identity(.signal, "a-1")
        let mara = try store.addPerson(named: "Mara Lindqvist", identities: [account])
        try store.history.save([HistoryItem(id: "1", channel: .signal, direction: .incoming, date: date(2026, 12, 1), participants: [account], text: "Hello")])
        try store.unlink(account)
        try store.replace(account, with: number)
        try store.history.saveNames([number: "Mara Lindqvist"])
        store.didChange()
        #expect(try store.graph().owner(of: number) == nil)
        #expect(try store.reviewItems().isEmpty)
        #expect(try store.unnamed(now: now).map(\.id) == [.unnamed(number)])

        // The number was taken off them, and then an account of theirs has it.
        let other = Identity(.signal, "a-2")
        try store.link(other, to: mara)
        try store.replace(other, with: number)
        #expect(try store.graph().owner(of: number) == nil)
    }

    @Test func otherDevicesFollow() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let mara = try mac.addPerson(named: "Mara Lindqvist", identities: [number, profile])
        try mac.history.saveNames([profile: "Mara Lindqvist"])
        let imported = [ImportedProfile(identity: profile, organisation: "Harbour Labs")]
        try mac.importProfiles(imported)
        try await vault.exchange()
        #expect(try iphone.graph().person(mara)?.organisation == "Harbour Labs")

        let unlinked = try iphone.unlink(profile)
        // The Mac doesn't know yet, and imports again.
        try mac.importProfiles(imported)
        try await vault.exchange()
        try mac.importProfiles(imported)
        try await vault.exchange()
        for store in [mac, iphone] {
            #expect(try store.graph().owner(of: profile) == nil)
            #expect(try store.graph().person(mara)?.organisation == nil)
            #expect(try store.reviewItems().isEmpty)
            #expect(try store.unnamed(now: now).map(\.id) == [.unnamed(profile)])
        }
        try vault.expectSame()

        try iphone.undo(unlinked)
        try await vault.exchange()
        #expect(try mac.graph().owner(of: profile) == mara)
        #expect(try mac.graph().person(mara)?.organisation == "Harbour Labs")
        try vault.expectSame()
    }

    @Test func movedToTwoPeopleAtOnceAsks() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        try mac.addPerson(named: "Mara Lindqvist", identities: [profile])
        let owen = try mac.addPerson(named: "Owen Achebe"), hanna = try mac.addPerson(named: "Hanna Virtanen")
        try await vault.exchange()
        try mac.unlink(profile, movingTo: owen)
        try iphone.unlink(profile, movingTo: hanna)
        try await vault.exchange()
        guard case let .identity(_, choices) = try #require(try mac.reviewItems().first) else { Issue.record("wrong item"); return }
        #expect(Set(choices.map(\.person.id)) == [owen, hanna])
    }
}
