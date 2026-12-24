import Foundation
import Testing
@testable import PeopleKit

struct EventTests {
    private let now = date(2026, 12, 22, 10), store: PeopleStore
    private let mara: EntityID, jonas: EntityID, hanna: EntityID, otherHanna: EntityID
    private let jonasMail = Identity(.email, "jonas@example.com"), stranger = Identity(.email, "k.brandt@example.org")

    init() throws {
        store = try makeStore()
        // Mara has no number or address at all.
        mara = try store.addPerson(named: "Mara Lindqvist")
        jonas = try store.addPerson(named: "Jonas Meier", identities: [jonasMail])
        hanna = try store.addPerson(named: "Hanna Virtanen")
        otherHanna = try store.addPerson(named: "Hanna Keller")
    }

    private func event(_ id: String, _ title: String, at date: Date, with people: [Identity] = [], minutes: Double? = 60, group: String? = nil,
                       series: String? = nil, _ recurrence: Recurrence? = nil) -> HistoryItem {
        HistoryItem(id: id, channel: .meeting, direction: .none, date: date, participants: people, group: group, title: title,
                    duration: minutes.map { $0 * 60 }, series: series ?? "series-\(id)", recurrence: recurrence)
    }

    private func save(_ items: HistoryItem...) throws {
        try store.history.save(items)
        store.didChange()
    }

    private func log(_ store: PeopleStore? = nil) throws -> [String] {
        try (store ?? self.store).log(now: now, calendar: berlin).entries.map { "\($0.name): \($0.detail)" }
    }

    private func last(_ person: EntityID) throws -> String? { try store.lastContact(person, now: now)?.headline }

    @Test func linkingAnEventMakesItContact() throws {
        try save(event("dinner", "Dinner", at: date(2026, 12, 19, 19, 30)))
        #expect(try store.openEvents(now: now).map(\.id) == ["dinner"])
        #expect(try log().isEmpty && last(mara) == nil)

        let before = try store.setPeople([mara, jonas], at: "dinner", everyTime: false)
        #expect(try store.openEvents(now: now).isEmpty)
        #expect(try ["Mara Lindqvist, Jonas Meier: Dinner", "Jonas Meier, Mara Lindqvist: Dinner"].contains(log().joined()))
        for person in [mara, jonas] {
            #expect(try last(person) == "Dinner")
            #expect(try store.timeline(.person(person), now: now, calendar: berlin).entries.map(\.event) == ["dinner"])
            #expect(try store.contactThisYear(.person(person), now: now, calendar: berlin) == "1 meeting this year")
        }
        #expect(try store.people(now: now).first { $0.id == .person(mara) }?.lastContact?.headline == "Dinner")

        try store.restore(before)
        #expect(try store.openEvents(now: now).map(\.id) == ["dinner"])
        #expect(try log().isEmpty && last(mara) == nil)
    }

    @Test func guestsCanBeRemovedAndAddedAgain() throws {
        try save(event("review", "Review", at: date(2026, 12, 21, 14), with: [jonasMail, stranger]))
        #expect(try store.event("review", now: now)?.people == [jonas])
        try store.setPeople([mara], at: "review", everyTime: false)
        #expect(try store.event("review", now: now)?.people == [mara])
        #expect(try last(jonas) == nil && last(mara) == "Review")
        #expect(try store.history.item("review")?.participants == [jonasMail, stranger], "the calendar's own guests stay as they are")
        try store.setPeople([jonas], at: "review", everyTime: false)
        #expect(try store.event("review", now: now)?.people == [jonas])
        #expect(try last(jonas) == "Review" && last(mara) == nil)
        try store.setPeople([], at: "review", everyTime: false)
        #expect(try store.event("review", now: now)?.isSettled == true && log().isEmpty)
    }

    @Test func nobodyIsAnAnswer() throws {
        try save(event("dentist", "Dentist", at: date(2026, 12, 21, 9)))
        try store.setPeople([], at: "dentist", everyTime: false)
        #expect(try store.openEvents(now: now).isEmpty)
        #expect(try store.event("dentist", now: now)?.isOpen == false)
    }

    @Test func nobodyForTheRest() throws {
        try save(event("dentist", "Dentist", at: date(2026, 12, 21, 9)), event("dinner", "Dinner with Mara and Jonas", at: date(2026, 12, 20, 19)),
                 event("choir-16", "Choir", at: date(2026, 12, 16), series: "choir", .weekday), event("choir-9", "Choir", at: date(2026, 12, 9), series: "choir", .weekday))
        try store.setPeople([mara], at: "dinner", everyTime: false, isSettled: false)
        let before = try store.settle(store.openEvents(now: now))
        #expect(try store.openEvents(now: now).isEmpty)
        #expect(try store.event("dinner", now: now)?.people == [mara] && store.event("choir-9", now: now)?.isSettled == true)
        try store.restore(before)
        #expect(try store.openEvents(now: now).map(\.id) == ["dentist", "dinner", "choir-16"])
    }

    @Test func eventsAddedByTheAppAreLinkedAlready() throws {
        try store.linkNewEvent("ABC-123", to: mara)
        try save(event("plan", "Mara Lindqvist", at: date(2026, 12, 29, 12), series: StableID.make("calendar", "ABC-123")))
        #expect(try store.event("plan", now: now)?.people == [mara])
    }

    @Test func aSeriesRemembersTheAnswer() throws {
        let weeks = [2, 9, 16, 23].map { event("choir-\($0)", "Choir", at: date(2026, 12, $0, 17), series: "choir", .weekday) }
        for week in weeks { try save(week) }
        #expect(try store.openEvents(now: now).map(\.id) == ["choir-16"], "asked once, about the latest")
        try store.setPeople([mara], at: "choir-16", everyTime: true)
        #expect(try store.openEvents(now: now).isEmpty)
        #expect(try store.agenda(now: now, calendar: berlin).events.map(\.people) == [[mara]])

        // One that is added later has the same people.
        try save(event("choir-30", "Choir", at: date(2026, 12, 30, 17), series: "choir", .weekday))
        #expect(try store.event("choir-30", now: now)?.people == [mara])

        // This time only.
        try store.setPeople([jonas], at: "choir-9", everyTime: false)
        #expect(try store.event("choir-9", now: now)?.people == [jonas] && store.event("choir-9", now: now)?.isException == true)
        #expect(try store.event("choir-16", now: now)?.people == [mara] && store.event("choir-16", now: now)?.isException == false)
        try store.setPeople([], at: "choir-16", everyTime: false)
        #expect(try store.event("choir-16", now: now)?.people == [] && store.event("choir-2", now: now)?.people == [mara])

        // Back to every time.
        let before = try store.setPeople([jonas, mara], at: "choir-9", everyTime: true)
        #expect(try Set(store.event("choir-2", now: now)?.people ?? []) == [mara, jonas])
        #expect(try store.event("choir-9", now: now)?.isException == false && store.event("choir-16", now: now)?.people == [])
        try store.restore(before)
        #expect(try store.event("choir-9", now: now)?.people == [jonas] && store.event("choir-2", now: now)?.people == [mara])
    }

    @Test func movedEventsKeepTheirPeople() throws {
        try save(event("at-ten", "Walk", at: date(2026, 12, 23, 10), series: "walk"))
        try store.setPeople([mara], at: "at-ten", everyTime: false)
        try store.history.delete(["at-ten"])
        try save(event("at-noon", "Walk", at: date(2026, 12, 23, 12), series: "walk"))
        #expect(try store.event("at-noon", now: now)?.people == [mara])
    }

    @Test func largeMeetingsCountForThoseYouAdd() throws {
        try save(event("party", "Party", at: date(2026, 12, 20, 20), with: [jonasMail, stranger], group: "event:party"))
        #expect(try store.openEvents(now: now).isEmpty && last(jonas) == nil && log().isEmpty)
        try store.setPeople([jonas, mara], at: "party", everyTime: false)
        #expect(try last(mara) == "Party" && last(jonas) == nil)
        #expect(try log() == ["Mara Lindqvist: Party"])
    }

    @Test func asksOnlyWhatIsWorthAsking() throws {
        try save(event("holiday", "Holiday", at: date(2026, 12, 18), minutes: nil), event("visit", "Mara visits", at: date(2026, 12, 12), minutes: nil),
                 event("old", "Dinner", at: date(2026, 11, 1)), event("now", "Standup", at: date(2026, 12, 22, 9, 30)), event("ahead", "Dinner", at: date(2026, 12, 23)),
                 event("one", "Interview", at: date(2026, 12, 17), with: [stranger]), event("two", "Workshop", at: date(2026, 12, 15), with: [stranger, Identity(.email, "x@example.org")]))
        #expect(try store.openEvents(now: now).map(\.id) == ["two", "visit"])
        // The only guest is somebody to name.
        #expect(try store.unnamed(now: now).map(\.id) == [.unnamed(stranger)])
        try store.ignore(stranger)
        #expect(try store.unnamed(now: now).isEmpty)
    }

    @Test func suggestsPeopleFromTheTitle() throws {
        func suggested(_ title: String) throws -> [Set<EntityID>] {
            try TitleReader(graph: store.graph(), contacts: [:]).people(in: title).map(Set.init)
        }
        #expect(try suggested("Coffee with Hanna") == [[hanna, otherHanna]])
        #expect(try suggested("Coffee with hanna v") == [[hanna]])
        #expect(try suggested("HANNA KELLER") == [[otherHanna]])
        #expect(try suggested("Dinner at Jonas’s") == [[jonas]] && suggested("Jonas' birthday") == [[jonas]])
        #expect(try suggested("Lunch Mara/Jonas") == [[mara], [jonas]])
        #expect(try suggested("Marathon") == [] && suggested("find mara a present") == [] && suggested("") == [])
    }

    @Test func confirmsOneNameAfterTheOther() throws {
        try save(event("dinner", "Dinner with Hanna and Jonas", at: date(2026, 12, 22, 19)))
        #expect(try store.event("dinner", now: now)?.suggestions.count == 2)
        try store.setPeople([hanna], at: "dinner", everyTime: false, isSettled: false)
        #expect(try store.event("dinner", now: now)?.suggestions == [[jonas]])
        #expect(try store.openEvents(now: date(2026, 12, 23)).map(\.id) == ["dinner"], "one name is left")
        try store.setPeople([hanna, jonas], at: "dinner", everyTime: false, isSettled: false)
        #expect(try store.openEvents(now: date(2026, 12, 23)).isEmpty)
        #expect(try store.event("dinner", now: now)?.suggestions == [])
        // Invited people are enough of an answer.
        try save(event("lunch", "Lunch with Hanna", at: date(2026, 12, 23, 12), with: [jonasMail]))
        #expect(try store.event("lunch", now: now)?.suggestions == [])
    }

    @Test func followsMergesAndDeletions() throws {
        try save(event("dinner", "Dinner", at: date(2026, 12, 19)))
        try store.setPeople([otherHanna], at: "dinner", everyTime: false)
        try store.merge(otherHanna, into: hanna)
        #expect(try last(hanna) == "Dinner" && store.event("dinner", now: now)?.people == [hanna])
        try store.setPeople([], at: "dinner", everyTime: false)
        #expect(try store.event("dinner", now: now)?.people == [])
        try store.separate(otherHanna)
        #expect(try last(otherHanna) == nil)
    }

    @Test func devicesAgree() async throws {
        let vault = try await TestVault(mac: store), phone = vault.iphone.store
        let dinner = event("dinner", "Dinner", at: date(2026, 12, 19)), choir = event("choir-16", "Choir", at: date(2026, 12, 16), series: "choir", .weekday)
        try save(dinner, choir)
        try store.setPeople([mara], at: "choir-16", everyTime: true)
        // The answer arrives before the events.
        try await vault.mac.sync.handOver()
        try await vault.mac.sync.engine.sync()
        try await vault.iphone.sync.syncWithFiles()
        #expect(try log(phone).isEmpty)
        try await vault.exchange()
        #expect(try log(phone) == ["Mara Lindqvist: Choir"])
        // Both add someone while offline, and both are kept.
        try store.setPeople([mara], at: "dinner", everyTime: false)
        try phone.setPeople([jonas], at: "dinner", everyTime: false)
        try await vault.exchange()
        for device in [store, phone] {
            #expect(try Set(device.event("dinner", now: now)?.people ?? []) == [mara, jonas])
            #expect(try device.lastContact(mara, now: now)?.headline == "Dinner" && device.lastContact(jonas, now: now)?.headline == "Dinner")
            #expect(try device.reviewItems().isEmpty)
        }
    }

    @Test func olderDatabasesGainTheColumns() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).db").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        do {
            let old = try PeopleStore(path: path, key: nil)
            try old.db.executeScript("DROP INDEX items_series; ALTER TABLE items DROP COLUMN series; ALTER TABLE items DROP COLUMN recurrence")
            try old.db.execute("INSERT INTO items(id, channel, direction, at, participants, missed) VALUES('a', 'meeting', 'none', 0, '', 0)")
        }
        let store = try PeopleStore(path: path, key: nil)
        #expect(try store.history.item("a")?.series == nil)
        try store.history.save([event("a", "Dinner", at: now, .daily)])
        #expect(try store.history.item("a")?.recurrence == .daily)
    }

    @Test func wording() {
        let phrases = Phrases(now: now, calendar: berlin, locale: Locale(identifier: "en_GB"))
        #expect(phrases.every(.weekday, from: date(2026, 12, 16)) == "every Wednesday")
        #expect(phrases.every(.other, from: now) == "every time")
    }
}
