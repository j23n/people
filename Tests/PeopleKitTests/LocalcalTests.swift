import Foundation
import Testing
@testable import PeopleKit

struct LocalcalTests {
    private let now = date(2026, 12, 22, 10)

    private func email(_ value: String) -> Identity { Identity(value, region: "DE")! }

    @Test func linksNameAPerson() throws {
        let id = EntityID(.person, "abc")
        let url = try #require(LocalcalLink.url(person: id))
        #expect(url.absoluteString == "people://person?id=person:abc")
        #expect(LocalcalLink.person(url) == id)
        #expect(LocalcalLink.person(URL(string: "people://person?id=person:")!) == EntityID(.person, ""))
        #expect(LocalcalLink.person(URL(string: "people://person")!) == nil)
        #expect(LocalcalLink.person(URL(string: "people://note?id=person:abc")!) == nil)
        #expect(LocalcalLink.person(URL(string: "localcal://person?id=person:abc")!) == nil)
        #expect(LocalcalLink.person(URL(string: "people://person?id=note:abc")!) == EntityID(.note, "abc"))
    }

    @Test func sharesWhoItKnows() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Elise Fontaine", identities: [email("elise@fontaine.example"), phone("0171 2345678")])
        try store.edit(id) { $0.set(Field.organisation, "Renner & Co") }
        try store.edit(id) { $0.set(Field.birthday, "1986-02-14") }
        try store.setCircle(.close, of: id)
        try store.history.save([text("m", phone("0171 2345678"), "Hi", at: now.addingTimeInterval(-90 * 86400))])
        // Nothing on file about anyone else.
        try store.addPerson(named: "")

        let snapshot = try store.localcalSnapshot(now: now, calendar: berlin, notes: false)
        #expect(snapshot.version == LocalcalSnapshot.version && snapshot.madeAt == now)
        #expect(snapshot.people.map(\.id) == [id.rawValue])
        let elise = try #require(snapshot.people.first)
        #expect(elise.name == "Elise Fontaine" && elise.nickname == nil)
        #expect(elise.emails == ["elise@fontaine.example"])
        #expect(elise.detail == "Renner & Co")
        #expect(elise.birthday == Birthday(year: 1986, month: 2, day: 14))
        #expect(elise.circle == "Close")
        let last = now.addingTimeInterval(-90 * 86400)
        #expect(elise.lastContact == last)
        // Close means every 60 days, and days go by the calendar, not by hours.
        #expect(elise.dueSince == berlin.date(byAdding: .day, value: 60, to: last))
        #expect(elise.note == nil)
    }

    @Test func notesAndWhoIsNotDue() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Elise Fontaine", identities: [phone("0171 2345678")])
        try store.setCircle(.inner, of: id)
        try store.history.save([text("m", phone("0171 2345678"), "Hi", at: now.addingTimeInterval(-3 * 86400))])
        try store.addNote("Prefers a call to an email.", about: id, on: now.addingTimeInterval(-2 * 86400))
        try store.addNote("The newer one.", about: id, on: now.addingTimeInterval(-86400))

        var snapshot = try store.localcalSnapshot(now: now, calendar: berlin, notes: false)
        // Talked to three days ago, so not due for another eleven.
        #expect(snapshot.people.first?.dueSince == nil && snapshot.people.first?.note == nil)
        snapshot = try store.localcalSnapshot(now: now, calendar: berlin, notes: true)
        #expect(snapshot.people.first?.note == "The newer one.")
    }

    @Test func leavesOutWhoHasDied() throws {
        let store = try makeStore()
        let id = try store.addPerson(named: "Elise Fontaine")
        try store.edit(id) { $0.set(Field.deathday, "--02-14") }
        #expect(try store.localcalSnapshot(now: now, calendar: berlin, notes: true).people.isEmpty)
    }

    @Test func roundTripsThroughTheFormat() throws {
        let person = LocalcalSnapshot.Person(
            id: "person:abc", name: "Elise Fontaine", emails: ["elise@fontaine.example"], detail: "Renner & Co",
            birthday: Birthday(year: 1986, month: 2, day: 14), circle: "Close",
            lastContact: now, dueSince: now, note: "The latest note."
        )
        let snapshot = LocalcalSnapshot(madeAt: now, people: [person])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        let json = try encoder.encode(snapshot)
        #expect(String(decoding: json, as: UTF8.self).contains("\"version\":1") && String(decoding: json, as: UTF8.self).contains("\"dueSince\":"))
        // Localcal's decoder: JSON with ISO dates.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(LocalcalSnapshot.self, from: json) == snapshot)
    }
}
