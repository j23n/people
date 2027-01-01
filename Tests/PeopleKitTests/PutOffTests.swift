import Foundation
import Testing
@testable import PeopleKit

/// Not today, but on a day that you pick.
struct PutOffTests {
    private let now = date(2026, 12, 22, 10), store: PeopleStore
    private let ids: [String: EntityID]
    private static let numbers = ["Elise": "0171 2345671", "Ingrid": "0171 2345672", "Aisha": "0171 2345673", "Jonas": "0171 2345674", "Priya": "0171 2345675"]

    init() throws {
        store = try makeStore()
        var ids: [String: EntityID] = [:]
        // Everyone but Jonas and Priya is due, Elise the longest.
        for (name, days) in [("Elise", 400), ("Ingrid", 300), ("Aisha", 65), ("Jonas", 5), ("Priya", 4)] {
            let id = try store.addPerson(named: "\(name) Test", identities: [phone(Self.numbers[name]!)])
            try store.setCircle(.close, of: id)
            try store.history.save([text(name, phone(Self.numbers[name]!), "Hi", at: now.addingTimeInterval(-Double(days) * 86400))])
            ids[name] = id
        }
        self.ids = ids
        store.didChange()
    }

    private func id(_ name: String) -> EntityID { ids[name]! }
    private func daily(_ now: Date? = nil) throws -> Daily { try store.daily(now: now ?? self.now, calendar: berlin) }
    private func names(_ daily: Daily) -> [String] { daily.picks.compactMap { pick in ids.first { $0.value == pick.id }?.key } }
    private func pick(_ name: String, _ now: Date? = nil) throws -> Daily.Pick { try #require(try daily(now).picks.first { $0.id == id(name) }) }
    private func putOff(_ name: String, until day: Date, at now: Date? = nil) throws {
        try store.putOff(pick(name, now).nudge, until: day, at: now ?? self.now, calendar: berlin)
    }

    /// As if it was made before today.
    private func remind(_ name: String, _ title: String, on day: Date) throws {
        try store.edit(.new(.reminder)) {
            $0.set(Field.person, id(name))
            $0.set(Field.title, title)
            $0.set(Field.date, day)
        }
    }

    @Test func theyComeBackOnTheDay() throws {
        #expect(try names(daily()) == ["Elise", "Ingrid", "Aisha"])
        try putOff("Aisha", until: date(2027, 1, 8, 15))
        // Nobody takes their place today.
        #expect(try names(daily()) == ["Elise", "Ingrid", "Aisha"])
        #expect(try pick("Aisha").state == .later)
        #expect(try store.graph().hidden(pick("Aisha").nudge, at: now) == date(2027, 1, 8, 0))
        let between = try daily(date(2027, 1, 7, 10))
        #expect(!names(between).contains("Aisha"))
        #expect(between.next.filter { $0.person == id("Aisha") }.map(\.date) == [date(2027, 1, 8, 0)])
        #expect(try names(daily(date(2027, 1, 8, 9))).contains("Aisha"))
        #expect(try pick("Aisha", date(2027, 1, 8, 9)).state == .open)
    }

    /// Others have waited longer, or have a birthday, but this is the day you picked.
    @Test func thePickedDayCountsMoreThanALongerSilence() throws {
        try store.setCircle(.close, of: store.addPerson(named: "Nadia Test"))
        for (name, days) in [("Owen", 900), ("Mara", 800), ("Samir", 700)] {
            let number = phone("0171 99900\(days)"), id = try store.addPerson(named: "\(name) Test", identities: [number])
            try store.setCircle(.close, of: id)
            try store.history.save([text(name, number, "Hi", at: now.addingTimeInterval(-Double(days) * 86400))])
        }
        try store.edit(id("Jonas")) { $0.set(Field.birthday, "1986-01-08") }
        let nudge = try #require(try store.nudges(id("Aisha"), now: now, calendar: berlin).current.first)
        try store.putOff(nudge, until: date(2027, 1, 8), at: now, calendar: berlin)
        let day = date(2027, 1, 8, 9), picks = try daily(day).picks.map(\.id)
        #expect(picks.count == Daily.limit && picks[1] == id("Aisha") && picks[2] == id("Jonas"))
        // It counts until they are done, and not only on that day.
        #expect(try daily(date(2027, 1, 9, 9)).picks.map(\.id).contains(id("Aisha")))
    }

    @Test func whoDoesNotFitOnTheDayIsStillThere() throws {
        for name in ["Elise", "Ingrid", "Aisha"] { try putOff(name, until: date(2027, 1, 8)) }
        for name in ["Jonas", "Priya"] { try remind(name, "Ask \(name)", on: date(2027, 1, 7, 0)) }
        let daily = try daily(date(2027, 1, 8, 9))
        #expect(Set(daily.picks.map(\.id) + daily.waiting.map(\.person)) == Set(ids.values))
    }

    @Test func beingInTouchBeforeSettlesIt() throws {
        try putOff("Aisha", until: date(2027, 1, 8))
        try store.recordOutreach(to: id("Aisha"), by: .phone, at: date(2026, 12, 30, 12))
        #expect(try !names(daily(date(2027, 1, 8, 9))).contains("Aisha"))
    }

    @Test func theyCanBePutOffAgain() throws {
        try putOff("Aisha", until: date(2026, 12, 23))
        let second = date(2026, 12, 23, 10), before = try names(daily(second))
        try putOff("Aisha", until: date(2027, 1, 8), at: second)
        #expect(try names(daily(second)) == before && pick("Aisha", second).state == .later)
        // Undo brings them back as they were.
        try store.undismiss(pick("Aisha", second).nudge)
        #expect(try names(daily(second)) == before && pick("Aisha", second).state == .open)
        try putOff("Aisha", until: date(2027, 1, 8), at: second)
        #expect(try !names(daily(date(2027, 1, 7, 9))).contains("Aisha") && names(daily(date(2027, 1, 8, 9))).contains("Aisha"))
    }

    @Test func undoTakesItBack() throws {
        try putOff("Aisha", until: date(2027, 1, 8))
        try store.undismiss(pick("Aisha").nudge)
        #expect(try pick("Aisha").state == .open)
        #expect(try store.entities.records(.dismissal, .reminder).isEmpty)
    }

    @Test func aReminderShowsTheNewDay() throws {
        try remind("Priya", "Return the book", on: date(2026, 12, 21, 0))
        try putOff("Priya", until: date(2027, 1, 8))
        #expect(try pick("Priya").state == .later)
        let reminder = try #require(try store.graph().reminders[id("Priya")]?.first)
        #expect(try store.graph().day(of: reminder) == date(2027, 1, 8, 0))
        #expect(try daily().next.filter { $0.reminder == reminder.id }.map(\.date) == [date(2027, 1, 8, 0)])
        // Saving it with the day that it shows changes nothing, and another day counts.
        try store.setReminder(reminder, "Return the book", on: date(2027, 1, 8), calendar: berlin)
        #expect(try store.graph().day(of: #require(store.graph().reminders[id("Priya")]?.first)) == date(2027, 1, 8, 0))
        try store.setReminder(reminder, "Return the book", on: date(2026, 12, 28), calendar: berlin)
        #expect(try store.graph().day(of: #require(store.graph().reminders[id("Priya")]?.first)) == date(2026, 12, 28, 0))
        #expect(try store.nudges(id("Priya"), now: date(2026, 12, 28, 9), calendar: berlin).current.map(\.title) == ["Return the book"])
    }

    @Test func aBirthdayComesBackUntilItIsOver() throws {
        try store.edit(id("Jonas")) { $0.set(Field.birthday, "1986-12-23") }
        try putOff("Jonas", until: date(2026, 12, 23))
        #expect(try store.entities.records(.reminder).isEmpty)
        #expect(try daily().next.filter { $0.person == id("Jonas") }.map(\.text) == ["Turns 40"])
        #expect(try pick("Jonas", date(2026, 12, 23, 9)).nudge.title == "Jonas turns 40 today")
    }

    /// The birthday is no reason any more then, so a reminder brings them back.
    @Test func aDayAfterTheBirthday() throws {
        try store.edit(id("Jonas")) { $0.set(Field.birthday, "1986-12-23") }
        try putOff("Jonas", until: date(2026, 12, 29))
        #expect(try pick("Jonas").state == .later)
        #expect(try store.nudges(id("Jonas"), now: date(2026, 12, 23, 9), calendar: berlin).current.isEmpty)
        #expect(try pick("Jonas", date(2026, 12, 29, 9)).nudge.title == "Talk to Jonas")
        try store.undismiss(pick("Jonas").nudge)
        #expect(try store.entities.records(.reminder).isEmpty && pick("Jonas").state == .open)
    }

    @Test(arguments: [(date(2027, 1, 8), 0), (date(2027, 3, 1), 1)]) func aPlanComesBackHoweverOldItIs(day: Date, reminders: Int) throws {
        let item = text("plan", phone(Self.numbers["Priya"]!), "Dinner soon?", at: date(2026, 12, 21, 12))
        try store.history.save([item])
        try store.edit(id("Priya")) { $0.set(Field.readsMessages, true) }
        try store.saveSignal(MessageSignal(asksForAnswer: true, plan: .init(activity: "dinner", time: nil)), for: item.id)
        store.didChange()
        #expect(try pick("Priya").nudge.title == "Plan dinner with Priya")
        try putOff("Priya", until: day)
        #expect(try pick("Priya").state == .later)
        #expect(try store.entities.records(.reminder).count == reminders)
        #expect(try store.nudges(id("Priya"), now: day, calendar: berlin).current.filter { $0.kind != .keepInTouch }.map(\.title) == ["Plan dinner with Priya"])
        #expect(try store.digest(now: day.addingTimeInterval(-2 * 86400), calendar: berlin).upcoming.filter { $0.person == id("Priya") && $0.text.hasPrefix("Plan") }.map(\.date) == [berlin.startOfDay(for: day)])
    }

    @Test func theIPhoneSaysSoThatMorning() throws {
        for name in ["Elise", "Ingrid", "Aisha"] { try putOff(name, until: date(2026, 12, 26)) }
        let notices = try store.notices([.getInTouch], from: now, calendar: berlin)
        #expect(notices.map(\.date) == [date(2026, 12, 26, Notice.hour)])
    }
}
