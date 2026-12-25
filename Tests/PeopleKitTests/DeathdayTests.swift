import Foundation
import Testing
@testable import PeopleKit

@Suite struct DeathdayTests {
    private let now = date(2026, 12, 22, 10), store: PeopleStore, owen: EntityID
    private let number = phone("0171 2345678")

    init() throws {
        store = try makeStore()
        owen = try store.addPerson(named: "Owen Achebe", identities: [number])
        try store.setCircle(.close, of: owen)
        try store.history.save([text("1", number, "Lunch in January?", at: date(2026, 5, 12))])
        store.didChange()
    }

    private func digest(_ now: Date? = nil) throws -> Digest { try store.digest(now: now ?? self.now, calendar: berlin) }
    private func set(_ fields: [String: String]) throws { try store.edit(owen) { for (field, value) in fields { $0.set(field, value) } } }

    @Test func nobodyIsRemindedToBeInTouchWithThem() throws {
        try store.addReminder("Talk again", about: owen, on: date(2026, 12, 21), source: Reminder.talk)
        #expect(try digest().nudges.map(\.kind).contains(.keepInTouch) || digest().nudges.map(\.kind).contains(.promise))
        #expect(try store.ways(now: now)[owen]?.isEmpty == false)
        try set([Field.deathday: "2026-06-01"])
        #expect(try digest().nudges.isEmpty && store.daily(now: now, calendar: berlin).picks.isEmpty)
        #expect(try store.ways(now: now)[owen] == [])
        let person = try #require(try store.graph().person(owen))
        // They stay in their circle, without a ring that runs down.
        #expect(person.hasDied && person.circle == .close && person.intervalDays == nil)
        #expect(try store.people(now: now).first?.ring(at: now, calendar: berlin) == Ring.none)
        // Taking the day out brings everything back.
        try set([Field.deathday: ""])
        #expect(try store.graph().person(owen)?.intervalDays == 60)
    }

    @Test func aReminderYouMadeStays() throws {
        try set([Field.deathday: "2026-06-01"])
        try store.addReminder("Bring flowers", about: owen, on: date(2026, 12, 21))
        #expect(try digest().nudges.map(\.title) == ["Bring flowers"])
    }

    @Test func bothDaysAreRemembered() throws {
        try set([Field.birthday: "1986-12-23", Field.deathday: "2023-12-24"])
        #expect(try digest().nudges.map(\.title) == ["Owen would have turned 40 tomorrow"])
        #expect(try digest().upcoming.map(\.text) == ["Died 3 years ago"])
        #expect(try digest(date(2026, 12, 24, 9)).nudges.map(\.title) == ["Owen died 3 years ago today"])
        let nudge = try #require(try digest().nudges.first)
        #expect(nudge.kind == .remembrance && nudge.detail == "A good day to write to those close to them")
        try set([Field.birthdayLeadDays: "", Field.birthday: "--12-23", Field.deathday: "--12-24"])
        #expect(try digest(date(2026, 12, 23, 9)).nudges.map(\.title) == ["Owen’s birthday is today", "The day Owen died is tomorrow"])
    }

    @Test func theFirstYearHasNoAnniversary() throws {
        try set([Field.deathday: "2026-12-22"])
        #expect(try digest().nudges.isEmpty && digest().upcoming.isEmpty)
        #expect(try digest(date(2027, 12, 21, 9)).nudges.map(\.title) == ["Owen died 1 year ago tomorrow"])
    }

    @Test func todayHasItUntilItIsDone() throws {
        try set([Field.deathday: "2023-12-22"])
        let pick = try #require(try store.daily(now: now, calendar: berlin).current)
        #expect(pick.id == owen && pick.nudge.kind == .remembrance)
        try store.dismiss(pick.nudge, at: now)
        #expect(try store.daily(now: now, calendar: berlin).picks.map(\.state) == [.done])
        #expect(try digest(date(2027, 12, 22, 9)).nudges.map(\.title) == ["Owen died 4 years ago today"])
    }

    @Test func thoseWhoKnewThemAreNamed() throws {
        func add(_ name: String, _ circle: SocialCircle? = nil, group: String? = nil) throws -> EntityID {
            let id = try store.addPerson(named: name)
            if let circle { try store.setCircle(circle, of: id) }
            if let group { try store.setMember(id, of: group, to: true) }
            return id
        }
        let hanna = try add("Hanna Virtanen"), mara = try add("Mara Lind", .wider, group: "Hiking group"), jonas = try add("Jonas Meier", .inner, group: "Hiking group")
        let ines = try add("Ines Cardoso"), elise = try add("Elise Fontaine", .inner, group: "Hiking group")
        _ = try add("Samir Haddad", .inner, group: "Client project")
        try store.setMember(owen, of: "Hiking group", to: true)
        try store.addNote("Cooked for all of us", about: owen, also: [ines: true], on: date(2026, 5, 1), channel: .inPerson)
        try store.edit(elise) { $0.set(Field.deathday, "2020-01-01") }
        let through = hanna
        try store.edit(owen) {
            $0.set(Field.metThrough, through)
            $0.set(Field.deathday, "2023-12-22")
        }
        let nudge = try #require(try digest().nudges.first)
        #expect(nudge.others == [hanna, ines, jonas, mara])
        #expect(nudge.detail.hasPrefix("A good day to write to Hanna, Ines") && nudge.detail.hasSuffix("or Jonas"))
    }

    // MARK: Contacts

    @Test(arguments: ["Died", "died:", " Date of death", "Todestag", "†"]) func labelsForTheDay(label: String) { #expect(ImportedContact.isDeath(label: label)) }
    @Test(arguments: ["_$!<Anniversary>!$_", "Moved", "Dieter", "", nil]) func otherLabels(label: String?) { #expect(!ImportedContact.isDeath(label: label)) }

    @Test func comesFromContactsAndGoesThere() throws {
        let day = Birthday(year: 2023, month: 12, day: 24), later = Birthday(year: 2023, month: 12, day: 25)
        func entry(_ day: Birthday?) -> AddressBookEntry { AddressBookEntry(id: "1", contact: ImportedContact(name: "Owen Achebe", deathday: day, identities: [(number, "mobile")])) }
        func change(_ entry: AddressBookEntry) throws -> ContactDetails? { try AddressBook([entry]).changes(for: store.graph()).first?.details }
        try store.importContacts([entry(nil).contact])
        #expect(try store.setDetails([.deathday: day.text], of: owen).isEmpty)
        let added = try #require(try change(entry(nil)))
        #expect(added == ContactDetails(deathday: day))
        #expect(Phrases(locale: Locale(identifier: "en_GB")).details(added) == "Died 24 December 2023")
        #expect(Phrases(locale: Locale(identifier: "en_US")).died(day) == "Died December 24, 2023")
        #expect(try change(entry(later)) == nil && change(entry(day)) == nil)

        try store.importContacts([entry(day).contact])
        let edit = ContactEdit.detail(.deathday, from: day.text, to: later.text)
        #expect(try store.setDetails([.deathday: later.text], of: owen) == [edit])
        #expect(try change(entry(day)) == ContactDetails(edits: [edit]))
    }

    @Test func staysInTheExport() throws {
        try set([Field.deathday: "2023-12-24"])
        #expect(try Export.vCards(from: store).contains("item1.X-ABDATE:2023-12-24\r\nitem1.X-ABLabel:Died\r\n"))
        try set([Field.deathday: "--12-24"])
        #expect(try Export.vCards(from: store).contains("item1.X-ABDATE;X-APPLE-OMIT-YEAR=1604:1604-12-24\r\n"))
        #expect(String(decoding: try Export.json(from: store), as: UTF8.self).contains("\"deathday\" : \"--12-24\""))
    }
}
