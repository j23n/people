import Crypto
import Foundation
import Testing
@testable import PeopleKit

struct DaysEventsTests {
    private let now = date(2026, 12, 22, 23), key = Data(repeating: 7, count: 32), store: PeopleStore
    private let elise: EntityID, jonas: EntityID
    private let jonasMail = Identity(.email, "jonas@example.com")

    init() throws {
        store = try makeStore()
        elise = try store.addPerson(named: "Elise Fontaine")
        jonas = try store.addPerson(named: "Jonas Meier", identities: [jonasMail])
    }

    private func read(_ json: String, name: String = "events-1.sealed") throws -> DaysEvents {
        let box = try AES.GCM.seal(Data(json.utf8), using: SymmetricKey(data: key), authenticating: Data(name.utf8))
        return try DaysEvents(sealed: #require(box.combined), key: key)
    }

    private func file(_ events: String..., version: Int = 1) throws -> DaysEvents {
        try read(#"{"events":[\#(events.joined(separator: ","))],"from":"2022-12-19","madeAt":"2026-12-22T09:00:00Z","to":"2027-02-20","version":\#(version)}"#)
    }

    /// One evening, or a whole day without an hour.
    private func event(_ id: String, _ title: String = "Dinner", on day: String = "2026-12-21", hour: Int? = 18, with guests: String = "", more: String = "") -> String {
        #"{"end":"\#(day)T\#(hour.map { $0 + 2 } ?? 23):00:00Z","event":"event:\#(id)","firstDay":"\#(day)","guests":[\#(guests)],"isAllDay":\#(hour == nil),"lastDay":"\#(day)","start":"\#(day)T\#(hour ?? 10):00:00Z","title":"\#(title)","uid":"\#(id)@days"\#(more)}"#
    }
    private var withElise: String { #"{"name":"Elise","person":"\#(elise)"}"# }

    @discardableResult private func take(_ events: String...) throws -> Bool {
        try store.take(read(#"{"events":[\#(events.joined(separator: ","))],"from":"2022-12-19","madeAt":"2026-12-22T09:00:00Z","to":"2027-02-20","version":1}"#), zone: berlin.timeZone)
    }
    private func found(_ id: String) throws -> Event? { try store.event("days:event:" + id, now: now) }
    private var here: [String] { get throws { try store.history.daysEvents().map(\.id).sorted() } }

    /// The text is what Days' own test says that it writes. A change here needs
    /// one there.
    @Test func readsWhatDaysWrites() throws {
        try store.take(read(#"{"events":[{"day":"2026-12-20","end":"2026-12-20T23:00:00Z","event":"event:b","firstDay":"2026-12-20","guests":[{"name":"Jonas","person":"-"}],"isAllDay":true,"lastDay":"2026-12-20","repeats":"weekday","start":"2026-12-19T23:00:00Z","title":"With Jonas","uid":"b@days"},{"end":"2026-12-22T20:00:00Z","event":"event:a","firstDay":"2026-12-22","guests":[{"answer":"yes","email":"elise@example.com","name":"Elise","person":"person:abc"},{"name":"Jonas"},{"name":"Mara"}],"isAllDay":false,"lastDay":"2026-12-22","place":"Lokal","start":"2026-12-22T18:00:00Z","title":"Dinner","uid":"a@days"}],"from":"2022-12-19","madeAt":"2026-12-22T09:00:00Z","to":"2027-02-20","version":1}"#), zone: berlin.timeZone)
        #expect(try store.history.item("days:event:b/2026-12-20") == HistoryItem(
            id: "days:event:b/2026-12-20", channel: .meeting, direction: .none, date: date(2026, 12, 20, 0), participants: [Identity(.sender, "Jonas")], title: "With Jonas",
            series: StableID.make("calendar", "b@days"), recurrence: .weekday))
        // Nobody here is `person:abc`, so the address counts.
        #expect(try store.history.item("days:event:a") == HistoryItem(
            id: "days:event:a", channel: .meeting, direction: .none, date: date(2026, 12, 22, 19), participants: [Identity(.email, "elise@example.com"), Identity(.name, "Jonas"), Identity(.name, "Mara")],
            title: "Dinner", text: "Lokal", duration: 7200, series: StableID.make("calendar", "a@days")))
    }

    @Test func seeingSomeoneIsContact() throws {
        try store.setCircle(.inner, of: elise)
        try store.history.save([HistoryItem(id: "old", channel: .meeting, direction: .none, date: date(2026, 11, 1), participants: [Identity(person: elise)], title: "Lunch", duration: 3600)])
        store.didChange()
        func isDue() throws -> Bool { try store.nudges(elise, now: now, calendar: berlin).current.contains { $0.kind == .keepInTouch } }
        #expect(try isDue())
        #expect(try take(event("a", with: withElise)))
        #expect(try !isDue())
        #expect(try store.lastContact(elise, now: now)?.headline == "Dinner")
        #expect(try store.nudges(elise, now: now, calendar: berlin).current.contains { $0.kind == .afterMeeting })
        #expect(try !take(event("a", with: withElise)), "nothing changed")
    }

    @Test func aPersonIsFoundByWhomTheyWereMergedIntoAndByAddress() throws {
        try take(event("a", with: withElise + #",{"email":"Jonas@Example.com","name":"J"}"#))
        #expect(try found("a")?.people == [elise, jonas])
        let other = try store.addPerson(named: "Elise F.")
        try store.merge(elise, into: other)
        #expect(try found("a")?.people == [other, jonas])
    }

    /// Two people called Jonas could be meant, so it's a question.
    @Test func aNameAloneIsAQuestion() throws {
        try take(event("a", with: #"{"name":"Jonas"}"#))
        let open = try #require(try store.openEvents(now: now).first)
        #expect(open.people.isEmpty && open.suggestions == [[jonas]] && open.unknown.map(\.formatted) == ["Jonas"])
        #expect(try store.unnamed(now: now).isEmpty)
        try store.setPeople([jonas], at: open.id, everyTime: false)
        try take(event("a", with: #"{"name":"Jonas"}"#), event("b", with: #"{"name":"Jonas"}"#))
        #expect(try found("a")?.people == [jonas])
        #expect(try found("b")?.people == [], "the answer was about one event")
    }

    @Test func nobodyInDaysIsNobodyHere() throws {
        try take(event("a", "With Jonas", with: #"{"email":"jonas@example.com","name":"Jonas","person":"-"}"#),
                 event("b", "With Jonas and Ana", with: #"{"name":"Jonas","person":"-"},{"name":"Ana","person":"-"}"#))
        #expect(try store.openEvents(now: now).isEmpty && store.unnamed(now: now).isEmpty)
        #expect(try found("a")?.people == [] && found("a")?.suggestions == [])
    }

    @Test func whoWasDeletedIsNotShown() throws {
        try take(event("a", with: withElise))
        try store.delete(elise)
        #expect(try found("a")?.unknown == [] && store.unnamed(now: now).isEmpty)
    }

    @Test func movedAndDeletedEventsFollow() throws {
        let choir = #","day":"2026-12-14","repeats":"weekday""#
        try take(event("a", with: withElise), event("b", "Choir", on: "2026-12-14", with: withElise, more: choir))
        try store.setPeople([jonas], at: "days:event:a", everyTime: false)
        try take(event("a", on: "2026-12-19"), event("b", "Choir", on: "2026-12-15", more: choir))
        #expect(try here == ["days:event:a", "days:event:b/2026-12-14"])
        #expect(try found("a")?.date == date(2026, 12, 19, 19) && found("a")?.people == [jonas])
        #expect(try found("b/2026-12-14")?.date == date(2026, 12, 15, 19))
        try take(event("a", on: "2026-12-19"))
        #expect(try here == ["days:event:a"])
    }

    /// Days on this device may not have everything yet.
    @Test func eventsFromAnotherDeviceStay() throws {
        let other = try makeStore()
        try other.take(file(event("a"), event("b")), zone: berlin.timeZone)
        try store.history.save(other.history.daysEvents(), pack: "p")
        try take(event("a"))
        #expect(try here == ["days:event:a", "days:event:b"])
        // It was here once, so now it was deleted, also when a device that
        // doesn't know yet brings it back.
        try take(event("a"), event("b"))
        for _ in 1...2 {
            try take(event("a"))
            #expect(try here == ["days:event:a"])
            try store.history.save(other.history.daysEvents(), pack: "p")
        }
    }

    @Test func whatIsOlderThanTheFileStays() throws {
        try take(event("a", on: "2022-12-25"))
        try store.take(read(#"{"events":[],"from":"2023-01-19","madeAt":"2027-01-22T09:00:00Z","to":"2027-03-20","version":1}"#), zone: berlin.timeZone)
        #expect(try here == ["days:event:a"])
    }

    @Test func withoutSharingWhatIsOverStays() throws {
        try take(event("a"), event("b", on: "2026-12-24"), event("c", on: "2026-12-25"))
        try store.db.execute("UPDATE items SET pack = 'p' WHERE id = 'days:event:c'")
        try store.dropDaysEvents(after: now, importsHistory: false)
        #expect(try here == ["days:event:a", "days:event:c"], "the device that imports still has it")
        try take(event("a"), event("c", on: "2026-12-25"))
        try store.dropDaysEvents(after: now, importsHistory: true)
        #expect(try here == ["days:event:a"])
        // Deleted while nothing was shared.
        try take(event("d"))
        #expect(try here == ["days:event:d"])
    }

    @Test func theSameEventInAppleCalendarCountsOnce() throws {
        func apple(_ day: Int) -> HistoryItem {
            HistoryItem(id: "apple-\(day)", channel: .meeting, direction: .none, date: date(2026, 12, day, 19), participants: [], title: "Dinner", duration: 7200, series: StableID.make("calendar", "a@days"))
        }
        try store.history.save([apple(21), apple(14)])
        try take(event("a", with: withElise))
        #expect(try store.history.item("apple-21") == nil && store.history.item("apple-14") != nil)
        #expect(try store.withoutDaysEvents([apple(21), apple(14)], zone: berlin.timeZone).map(\.id) == ["apple-14"])
    }

    @Test func largeEventsAreNotContact() throws {
        try take(event("a", with: ([withElise] + (1...6).map { #"{"name":"Guest \#($0)"}"# }).joined(separator: ",")))
        #expect(try found("a")?.people == [elise] && store.lastContact(elise, now: now) == nil)
    }

    @Test func whatCantBeReadChangesNothing() throws {
        #expect(throws: DaysEvents.Newer.self) { try file(version: 2) }
        #expect(throws: DaysEvents.Damaged.self) { try read(#"{"events":[],"from":"2022-12-19","madeAt":"2026-12-22T09:00:00Z","to":"2027-02-20","version":1}"#, name: "people-1.sealed") }
        #expect(throws: DaysEvents.Damaged.self) { try file(event("a", on: "2026-12-41")) }
    }

    @Test func linksToTheEvent() throws {
        try take(event("a"), event("b", more: #","day":"2026-12-20","repeats":"daily""#))
        #expect(try found("a").flatMap(DaysLink.event)?.absoluteString == "days://event?id=event:a")
        #expect(try found("b/2026-12-20").flatMap(DaysLink.event)?.absoluteString == "days://event?id=event:b/2026-12-20")
    }
}
