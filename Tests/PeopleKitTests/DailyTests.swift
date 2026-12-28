import Foundation
import Testing
@testable import PeopleKit

struct CircleTests {
    private let now = date(2026, 12, 22, 10)

    @Test func aCircleSetsTheRhythm() throws {
        let store = try makeStore(), id = try store.addPerson(named: "Elise Fontaine")
        func person() throws -> Person { try #require(try store.graph().person(id)) }
        #expect(try person().circle == nil && !person().isPlaced)
        try store.setCircle(.close, of: id)
        // Earlier versions only read the days.
        #expect(try store.entities.record(id)?[int: Field.intervalDays] == 60)
        #expect(try person().circle == .close && person().intervalDays == 60 && person().isPlaced)
        try store.setInterval(30, of: id)
        #expect(try person().circle == .close && person().intervalDays == 30)
        try store.setCircle(nil, of: id)
        #expect(try person().circle == nil && person().intervalDays == nil && person().isPlaced)
    }

    @Test(arguments: [(14, SocialCircle.inner), (42, .close), (91, .close), (182, .wider), (365, .wider)]) func daysFromEarlierVersionsGiveACircle(days: Int, circle: SocialCircle) throws {
        let store = try makeStore(), id = try store.addPerson(named: "Elise Fontaine")
        try store.edit(id) { $0.set(Field.intervalDays, days) }
        #expect(try store.graph().person(id)?.circle == circle)
        #expect(try store.graph().person(id)?.intervalDays == days)
        // An earlier version on another device turns it off.
        try store.setCircle(.inner, of: id)
        try store.edit(id) { $0.set(Field.intervalDays, 0) }
        #expect(try store.graph().person(id)?.circle == nil)
    }

    @Test func ringsRunOut() {
        func ring(_ days: Int?, _ interval: Int?) -> Ring {
            PersonSummary(id: .person(EntityID(.person, "a")), name: "", initials: "", groups: [],
                          lastContact: days.map { LastContact(date: now.addingTimeInterval(-Double($0) * 86400), headline: "", channel: .phone) }, intervalDays: interval).ring(at: now, calendar: berlin)
        }
        #expect([ring(3, nil), ring(nil, 14), ring(0, 14), ring(7, 14), ring(14, 14), ring(20, 14)] == [.none, .left(0), .left(1), .left(0.5), .over, .over])
    }

    @Test func workIsKnownOrSaid() throws {
        let store = try makeStore(), id = try store.addPerson(named: "Tobias Renner")
        #expect(try store.graph().person(id)?.isWork == false)
        try store.edit(id) { $0.set(Field.organisation, "Renner & Co") }
        #expect(try store.graph().person(id)?.isWork == true)
        try store.setIsWork(false, of: id)
        #expect(try store.graph().person(id)?.isWork == false)
    }

    @Test func asksAboutThoseYouAreInTouchWith() throws {
        let store = try makeStore(), numbers = (1...3).map { phone("0171 234567\($0)") }
        let ids = try zip(["Ines Cardoso", "Samir Haddad", "Placed Already"], numbers).map { try store.addPerson(named: $0, identities: [$1]) }
        try store.setCircle(.inner, of: ids[2])
        var items: [HistoryItem] = []
        for (index, every) in [7, 100, 7].enumerated() { for step in 0..<4 { items.append(text("\(index)-\(step)", numbers[index], "Hi", at: now.addingTimeInterval(-Double(step * every + 1) * 86400))) } }
        items.append(HistoryItem(id: "m", channel: .meeting, direction: .none, date: date(2026, 9, 18), participants: [numbers[1]], title: "Contract handover", duration: 3600))
        try store.history.save(items)
        try store.addNote("Prefers a call to an email.", about: ids[1], on: date(2026, 9, 18))
        let placing = try store.toPlace(now: now, calendar: berlin)
        #expect(placing.map(\.person) == [ids[1], ids[0]])
        #expect(placing.map(\.suggestion) == [.close, .inner])
        #expect(placing[0].meeting?.title == "Contract handover" && placing[0].note?.text == "Prefers a call to an email." && placing[1].everyDays == 7)
        #expect(try store.monthsInTouch(with: ids[0], now: now, calendar: berlin).map(\.days) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 3])
    }

    @Test func thoseWhoWaitComeFirst() throws {
        let store = try makeStore()
        var items: [HistoryItem] = []
        for (index, (name, days)) in [("Ann", 3), ("Ben", 70), ("Cleo", 200), ("Dan", 10)].enumerated() {
            let number = phone("0171 234567\(index)"), id = try store.addPerson(named: name, identities: [number])
            try store.setCircle(.close, of: id)
            items.append(text(name, number, "Hi", at: now.addingTimeInterval(-Double(days) * 86400)))
        }
        try store.addPerson(named: "Nobody")
        try store.history.save(items)
        store.didChange()
        let people = try store.people(now: now), dan = try #require(people.first { $0.name == "Dan" })
        guard case let .person(id) = dan.id else { return }
        let sections = CircleSection.sections(people, next: [id], now: now, calendar: berlin)
        #expect(sections.map(\.circle) == [.close, nil])
        #expect(sections[0].people.map(\.name) == ["Cleo", "Ben", "Dan", "Ann"])
    }
}

struct DailyTests {
    private let now = date(2026, 12, 22, 10), store: PeopleStore
    private let elise = phone("0171 2345671"), ingrid = phone("0171 2345672"), priya = phone("0171 2345673"), jonas = phone("0171 2345674"), aisha = phone("0171 2345675")
    private let ids: [String: EntityID]

    init() throws {
        store = try makeStore()
        var ids: [String: EntityID] = [:]
        for (name, number, circle, days) in [("Elise", elise, SocialCircle.close, 224), ("Ingrid", ingrid, .wider, 240), ("Aisha", aisha, .close, 65), ("Priya", priya, .close, 9), ("Jonas", jonas, .inner, 5)] {
            let id = try store.addPerson(named: "\(name) Test", identities: [number])
            try store.setCircle(circle, of: id)
            try store.history.save([text(name, number, "Hi", at: now.addingTimeInterval(-Double(days) * 86400))])
            ids[name] = id
        }
        self.ids = ids
        try store.edit(id("Jonas")) { $0.set(Field.birthday, "1986-12-23") }
        // As if it was made before today.
        let reminder = EntityID.new(.reminder), person = id("Priya")
        try store.edit(reminder) {
            $0.set(Field.person, person)
            $0.set(Field.title, "Send Samir’s number")
            $0.set(Field.date, date(2026, 12, 21, 0))
        }
    }

    private func id(_ name: String) -> EntityID { ids[name]! }
    private func daily(_ now: Date? = nil) throws -> Daily { try store.daily(now: now ?? self.now, calendar: berlin) }
    private func names(_ people: [EntityID]) -> [String] { people.compactMap { id in ids.first { $0.value == id }?.key } }

    @Test func theLongestSilenceComesFirst() throws {
        let daily = try daily()
        #expect(names(daily.picks.map(\.id)) == ["Elise", "Priya", "Jonas"])
        #expect(daily.picks.map(\.nudge.detail) == ["7 months since you talked", "Reminder for yesterday", "5 days since you talked"])
        #expect(daily.current?.id == id("Elise") && daily.waiting.isEmpty)
    }

    @Test func tickingSomeoneOffLeadsToTheNext() throws {
        let before = try daily()
        #expect(before.next(after: id("Elise"))?.id == id("Priya") && before.next(after: id("Jonas"))?.id == id("Elise"))
        try store.finish(try #require(before.picks[1].nudge.reminder), at: now)
        let after = try daily()
        #expect(after.hasSettled(id("Priya"), since: before) && !after.hasSettled(id("Elise"), since: before))
        #expect(!after.hasSettled(id("Priya"), since: after) && !before.hasSettled(id("Priya"), since: after))
        #expect(after.next(after: id("Priya"))?.id == id("Jonas") && after.next(after: id("Elise"))?.id == id("Jonas"))
        for pick in after.picks { try store.dismiss(pick.nudge, until: date(2026, 12, 23, 0), at: now) }
        #expect(try daily().next(after: id("Priya")) == nil)
    }

    @Test func theyStayWhileTheyAreTickedOff() throws {
        try store.recordOutreach(to: id("Elise"), by: .phone, at: now)
        #expect(try daily().picks.map(\.state) == [.done, .open, .open])
        let nudge = try #require(try daily().current?.nudge)
        try store.finish(try #require(nudge.reminder), at: now)
        #expect(try daily().picks.map(\.state) == [.done, .done, .open])
        let birthday = try #require(try daily().current?.nudge)
        try store.dismiss(birthday, until: date(2026, 12, 23, 0), at: now)
        let after = try daily(date(2026, 12, 22, 20))
        #expect(names(after.picks.map(\.id)) == ["Elise", "Priya", "Jonas"])
        #expect(after.picks.map(\.state) == [.done, .done, .later] && after.current == nil)
        // The next day has the others, and whoever was put off.
        #expect(try names(daily(date(2026, 12, 23, 9)).picks.map(\.id)) == ["Ingrid", "Jonas", "Aisha"])
    }

    @Test func aMessageOnABirthdayIsEnough() throws {
        try store.recordOutreach(to: id("Jonas"), by: .message, at: now)
        #expect(try daily().picks.map(\.state) == [.open, .open, .done])
    }

    @Test func nobodyCallsWhomTheyAreSeeing() throws {
        try store.history.save([HistoryItem(id: "walk", channel: .meeting, direction: .none, date: date(2026, 12, 22, 17), participants: [elise], title: "Walk with Elise", duration: 3600)])
        try store.addNote("Nervous about the bakery", about: id("Elise"), on: date(2026, 5, 12))
        store.didChange()
        let daily = try daily()
        #expect(names(daily.picks.map(\.id)) == ["Ingrid", "Priya", "Jonas"])
        #expect(daily.seeing.map(\.title) == ["Walk with Elise"])
        #expect(try store.noteToRecall(for: daily)?.note.text == "Nervous about the bakery")
        #expect(try self.daily(date(2026, 12, 22, 19)).missingNotes.map(\.person) == [id("Elise")])
    }

    @Test func remindersThatDoNotFitWait() throws {
        for name in ["Ingrid", "Aisha"] {
            try store.edit(.new(.reminder)) {
                $0.set(Field.person, id(name))
                $0.set(Field.title, "Ask \(name)")
                $0.set(Field.date, date(2026, 12, 22, 0))
            }
        }
        let daily = try daily()
        #expect(daily.picks.count == Daily.limit)
        #expect(Set(names(daily.waiting.map(\.person))) == ["Aisha", "Jonas"] || Set(names(daily.waiting.map(\.person))) == ["Ingrid", "Jonas"])
    }

    @Test func aDayToTalkAgainCountsInsteadOfTheCircle() throws {
        let elise = id("Elise")
        try store.recordOutreach(to: elise, by: .phone, at: now)
        try store.addReminder("Talk to Elise", about: elise, on: now.addingTimeInterval(30 * 86400), source: Reminder.talk)
        #expect(try store.nudges(elise, now: now, calendar: berlin).due == nil)
        let later = now.addingTimeInterval(31 * 86400)
        #expect(try store.nudges(elise, now: later, calendar: berlin).current.map(\.title) == ["Talk to Elise"])
        // Talking shortly before that settles it, and the circle counts again.
        try store.recordOutreach(to: elise, by: .phone, at: Date().addingTimeInterval(29 * 86400))
        #expect(try store.graph().reminders[elise]?.count == 1)
    }

    @Test func nextDaysHoldWhatIsAhead() throws {
        try store.history.save([HistoryItem(id: "dinner", channel: .meeting, direction: .none, date: date(2026, 12, 24, 19), participants: [aisha], title: "Dinner", duration: 3600)])
        try store.addReminder("Return the book", about: id("Priya"), on: date(2026, 12, 27, 0))
        let next = try daily().next
        #expect(next.map(\.text) == ["Dinner", "Return the book"])
        #expect(next.first?.event == "dinner" && next.last?.reminder != nil)
    }
}
