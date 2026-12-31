import Crypto
import Foundation
import Testing
@testable import PeopleKit

struct LocalcalTests {
    private let now = date(2026, 12, 22, 10)
    private let elise = phone("0171 2345678")

    private func snapshot(_ store: PeopleStore, notes: Bool = false) throws -> LocalcalSnapshot { try store.localcalSnapshot(now: now, calendar: berlin, notes: notes) }
    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86400) }

    @Test func sharesWhatLocalcalShows() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Elise Fontaine", identities: [Identity("elise@fontaine.example", region: "DE")!, elise])
        try store.edit(id) {
            $0.set(Field.organisation, "Renner & Co")
            $0.set(Field.birthday, "1986-02-14")
        }
        try store.setCircle(.close, of: id)
        try store.history.save([text("m", elise, "Hi", at: daysAgo(90))])

        let shared = try snapshot(store)
        #expect(shared.version == 1 && shared.madeAt == now)
        #expect(shared.people == [.init(
            id: id, name: "Elise Fontaine", emails: ["elise@fontaine.example"], detail: "Renner & Co", birthday: Birthday(year: 1986, month: 2, day: 14), circle: "Close",
            lastContact: daysAgo(90), dueSince: berlin.date(byAdding: .day, value: 60, to: berlin.startOfDay(for: daysAgo(90))))])
    }

    @Test func sharesPeopleFromContacts() throws {
        let store = try makeStore()
        try store.importContacts([ImportedContact(name: "Elise Fontaine", identities: [(elise, nil)])])
        #expect(try snapshot(store).people.map(\.name) == ["Elise Fontaine"])
    }

    @Test func leavesOutWhoHasNoNameOrDied() throws {
        let store = try makeStore()
        try store.addPerson(named: "")
        try store.addPerson(named: "", identities: [elise])
        let id = try store.addPerson(named: "Jonas Weber")
        try store.edit(id) { $0.set(Field.deathday, "--02-14") }
        #expect(try snapshot(store).people.isEmpty)
    }

    /// Localcal suggests seeing whoever is due, so it has to be who this app
    /// would suggest.
    @Test func whoWasPutOffIsNotDue() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Elise Fontaine", identities: [elise])
        try store.setCircle(.inner, of: id)
        try store.history.save([text("m", elise, "Hi", at: daysAgo(3))])
        #expect(try snapshot(store).people.first?.dueSince == nil)

        try store.setCircle(.inner, of: id)
        try store.history.deleteAll()
        try store.history.save([text("n", elise, "Hi", at: daysAgo(30))])
        #expect(try snapshot(store).people.first?.dueSince != nil)
        let nudge = try #require(try store.nudges(id, now: now, calendar: berlin).current.first { $0.kind == .keepInTouch })
        try store.dismiss(nudge, until: now.addingTimeInterval(7 * 86400), at: now)
        #expect(try snapshot(store).people.first?.dueSince == nil)
    }

    @Test func sharesTheLatestNoteOnlyWhenAsked() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Elise Fontaine")
        try store.addNote("**Allergic** to nuts", about: id, on: daysAgo(1))
        try store.addNote("An older one", about: id, on: daysAgo(2))
        #expect(try snapshot(store).people.first?.note == nil)
        #expect(try snapshot(store, notes: true).people.first?.note == "Allergic to nuts")
    }

    /// What Localcal's `SealedFile` and `PeopleSnapshot` read. A change here
    /// needs one there.
    @Test func writesWhatLocalcalReads() throws {
        let key = Data(repeating: 7, count: 32), day = date(2026, 12, 1, 10)
        let shared = LocalcalSnapshot(madeAt: now, people: [.init(
            id: EntityID(.person, "abc"), name: "Elise", emails: ["elise@fontaine.example"], detail: "Choir", birthday: Birthday(month: 2, day: 14), circle: "Close", lastContact: day, dueSince: day, note: "Likes tea")])
        let box = try AES.GCM.SealedBox(combined: shared.sealed(with: key))
        let json = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data("people-1.sealed".utf8))
        #expect(String(decoding: json, as: UTF8.self) == #"{"madeAt":"2026-12-22T09:00:00Z","people":[{"birthday":{"day":14,"month":2},"circle":"Close","detail":"Choir","dueSince":"2026-12-01T09:00:00Z","emails":["elise@fontaine.example"],"id":"person:abc","lastContact":"2026-12-01T09:00:00Z","name":"Elise","note":"Likes tea"}],"version":1}"#)
    }

    @Test(arguments: [
        ("com.j23n.people://person?id=person:abc", "abc"), ("com.j23n.people://person?id=person%3Aabc", "abc"),
        ("com.j23n.people://person", nil), ("com.j23n.people://person?id=person:", nil), ("com.j23n.people://person?id=note:abc", nil), ("com.j23n.people://note?id=person:abc", nil), ("people://person?id=person:abc", nil), ("localcal://person?id=person:abc", nil),
    ] as [(String, String?)])
    func linksNameAPerson(_ link: String, _ name: String?) throws {
        #expect(LocalcalLink.person(try #require(URL(string: link))) == name.map { EntityID(.person, $0) })
    }
}
