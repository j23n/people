import Foundation
import Testing
@testable import PeopleKit

struct DayPlanTests {
    private let now = date(2026, 12, 22, 10), store: PeopleStore
    private let ines: EntityID, mara: EntityID, inesPhone = phone("0171 2345671"), maraPhone = phone("0171 2345672")
    private let english = Phrases(now: date(2026, 12, 22, 10), calendar: berlin, locale: Locale(identifier: "en_US"))

    init() throws {
        store = try makeStore()
        ines = try store.addPerson(named: "Ines Cardoso", identities: [inesPhone])
        mara = try store.addPerson(named: "Mara Lindqvist", identities: [maraPhone])
    }

    private func plan(_ now: Date? = nil) throws -> DayPlan {
        try store.dayPlan(for: store.daily(now: now ?? self.now, calendar: berlin), now: now ?? self.now, calendar: berlin)
    }

    private func meet(_ id: String, _ title: String, _ who: [Identity], _ at: Date) throws {
        try store.history.save([HistoryItem(id: id, channel: .meeting, direction: .none, date: at, participants: who, title: title, duration: 3600)])
    }

    /// "Mar 13 Mom’s 70th"
    private func news(_ now: Date? = nil) throws -> [String] {
        try plan(now).news.map { "\(Phrases(now: now ?? self.now, calendar: berlin, locale: Locale(identifier: "en_US")).when($0)) \($0.text)" }
    }

    // MARK: Whom you see

    @Test func aMeetingHasWhatToHaveInMind() throws {
        try meet("lunch", "Lunch with Ines", [inesPhone], date(2026, 12, 22, 12))
        try store.addNote("Has a new dog.", about: ines, on: date(2026, 9, 1))
        try store.addNote("Wants a **second** opinion.", about: ines, on: date(2026, 11, 20))
        try store.addNote("Bringing the contract.", about: ines, on: date(2026, 12, 18))
        #expect(try plan().meetings.map { $0.lines.map(\.text) } == [["Bringing the contract.", "Wants a second opinion."]])
        // What they wrote since yesterday comes first.
        try store.history.save([text("old", inesPhone, "Hi", at: date(2026, 12, 20)), text("mine", inesPhone, "On my way", at: date(2026, 12, 22, 9, 30), outgoing: true),
                                text("new", inesPhone, "Running late", at: date(2026, 12, 22, 9))])
        let meeting = try #require(try plan().meetings.first)
        #expect(meeting.lines.map(\.text) == ["Running late", "Bringing the contract."])
        #expect(meeting.lines.map(\.kind) == [.message, .note])
    }

    @Test func whatIsGoodToKnowFillsUp() throws {
        try meet("lunch", "Lunch with Ines", [inesPhone], date(2026, 12, 22, 12))
        try store.edit(ines) { $0.setText(Field.goodToKnow, "Vegetarian") }
        try store.addNote("Bringing the contract.", about: ines, on: date(2026, 12, 18))
        #expect(try plan().meetings.first?.lines.map(\.kind) == [.note, .goodToKnow])
    }

    @Test func everyoneAtALargerMeetingGetsALine() throws {
        try meet("dinner", "Dinner", [inesPhone, maraPhone], date(2026, 12, 22, 19))
        for (person, note) in [(ines, "One"), (ines, "Two"), (mara, "Three")] { try store.addNote(note, about: person, on: date(2026, 12, 1)) }
        #expect(try plan().meetings.first?.lines.map(\.person) == [ines, mara])
    }

    /// A note about Mara that only names Ines comes last, and says whose it is.
    @Test func whatIsAboutSomeoneElseComesLast() throws {
        try meet("lunch", "Lunch with Ines", [inesPhone], date(2026, 12, 22, 12))
        try store.addNote("Hurt her knee. Ines was there too.", about: mara, also: [ines: true], on: date(2026, 12, 20))
        try store.addNote("Allergic to nuts", about: ines, on: date(2026, 10, 3))
        #expect(try plan().meetings.first?.lines.map(\.person) == [ines, mara])
        try store.addNote("Has a new dog", about: ines, on: date(2026, 9, 3))
        #expect(try plan().meetings.first?.lines.map(\.person) == [ines, ines])
    }

    @Test func aSharedNoteIsThereOnce() throws {
        try meet("dinner", "Dinner", [inesPhone, maraPhone], date(2026, 12, 22, 19))
        try store.addNote("Both want to move", about: mara, also: [ines: true], on: date(2026, 12, 20))
        #expect(try plan().meetings.first?.lines.map(\.text) == ["Both want to move"])
    }

    /// On a free day, whoever is up today is on the same page as tomorrow.
    @Test func aFreeDayHasEachLineOnce() throws {
        try store.setCircle(.inner, of: ines)
        try store.history.save([text("old", inesPhone, "Hi", at: date(2026, 11, 1))])
        try store.addNote("Bringing the contract.", about: ines, on: date(2026, 12, 1))
        try store.edit(ines) { $0.set(Field.birthday, "1990-12-23") }
        try meet("lunch", "Lunch with Ines", [inesPhone], date(2026, 12, 23, 12))
        let plan = try plan()
        #expect(plan.isFree && plan.lines[ines]?.map(\.text) == ["Bringing the contract."])
        #expect(plan.next.map(\.id) == ["lunch"] && plan.next.allSatisfy(\.lines.isEmpty))
    }

    @Test func theNextDayWithSomeoneFollows() throws {
        try meet("tomorrow", "Dentist", [], date(2026, 12, 23, 9))
        try meet("train", "Train with Mara", [maraPhone], date(2026, 12, 24, 18))
        try meet("later", "Lunch with Ines", [inesPhone], date(2026, 12, 26, 12))
        let plan = try plan()
        #expect(plan.isFree && plan.meetings.isEmpty && plan.next.map(\.id) == ["train"])
    }

    @Test func aDayStaysBusyOnceItsEventsAreOver() throws {
        try meet("lunch", "Lunch with Ines", [inesPhone], date(2026, 12, 22, 12))
        #expect(try !plan().isFree)
        let evening = try plan(date(2026, 12, 22, 20))
        #expect(evening.meetings.isEmpty && !evening.isFree)
        #expect(try plan(date(2026, 12, 23, 9)).isFree)
    }

    @Test func aBirthdaySoonIsThereOnce() throws {
        try store.edit(ines) { $0.set(Field.birthday, "1990-01-03") }
        #expect(try news() == ["Jan 3 Turns 37"])
        try meet("lunch", "Lunch with Ines", [inesPhone], date(2026, 12, 22, 12))
        let birthday = try #require(try plan().meetings.first?.birthday)
        #expect(english.soon(birthday) == "Turns 37 in 12 days")
        #expect(try news().isEmpty)
    }

    @Test(arguments: [(22, "Turns 36 today"), (23, "Turns 36 tomorrow"), (27, "Turns 36 on Sunday"), (29, "Turns 36 in 7 days")])
    func saysWhenABirthdayIs(day: Int, words: String) {
        #expect(english.soon(UpcomingBirthday(person: ines, name: "", date: date(2026, 12, day, 0), age: 36)) == words)
        #expect(english.soon(UpcomingBirthday(person: ines, name: "", date: date(2026, 12, day, 0), age: nil)) == words.replacingOccurrences(of: "Turns 36", with: "Birthday"))
    }

    // MARK: What is coming up

    @Test(arguments: [
        ("Mom’s 70th is on March 13. I do the music.", "Mar 13 Mom’s 70th"),
        ("Starts the new job in February.", "Feb Starts the new job"),
        ("In Kyoto until March.", "Mar In Kyoto until March"),
        ("Threatens us with a concert in summer", "Summer Threatens us with a concert"),
        ("Exam on Thursday, then home", "Thu Exam, then home"),
    ]) func findsItInNotes(note: String, line: String) throws {
        try store.addNote(note, about: ines, on: date(2026, 12, 18))
        #expect(try news() == [line])
    }

    /// Over, too vague, or too far away.
    @Test(arguments: ["Moved to Lyon in March", "Was in Rome in March", "Wants to go freelance next year", "Half marathon in October", "Lunch on Monday"])
    func leavesOutTheRest(note: String) throws {
        try store.addNote(note, about: ines, on: date(2026, 12, 18))
        #expect(try news().isEmpty)
    }

    /// "In September" is the one after the note was written.
    @Test func daysCountFromWhenTheNoteWasWritten() throws {
        try store.addNote("Opens her bakery in September", about: ines, on: date(2026, 5, 12))
        #expect(try news(date(2026, 9, 30)) == ["Sep Opens her bakery"])
        #expect(try news(date(2026, 10, 1)).isEmpty)
        #expect(try news(date(2026, 5, 20)) == ["Sep Opens her bakery"])
    }

    @Test func aMonthComesAfterItsDays() throws {
        try store.addNote("The exhibition opens in March", about: mara, on: date(2026, 12, 1))
        try store.addNote("Mom’s 70th is on March 13", about: ines, on: date(2026, 12, 2))
        try store.addNote("Half marathon in April", about: mara, on: date(2026, 12, 3))
        #expect(try news() == ["Mar 13 Mom’s 70th", "Mar The exhibition opens", "Apr Half marathon"])
    }

    @Test func itIsAboutWhomTheNoteNames() throws {
        try store.addNote("Coffee with both. Mara starts the new job in February", about: ines, also: [mara: true], on: date(2026, 12, 18))
        #expect(try plan().news.map(\.person) == [mara])
    }

    @Test func aReminderTakesItsPlace() throws {
        try store.addNote("Half marathon on January 10", about: ines, on: date(2026, 12, 18))
        #expect(try plan().news.map { $0.note != nil } == [true])
        try store.addReminder("Half marathon", about: ines, on: date(2027, 1, 10, 0))
        #expect(try plan().news.map { $0.note != nil } == [false])
    }

    @Test func whomYouSeeThatDayNeedsNoLine() throws {
        try store.addNote("Booked the café for Tuesday", about: ines, on: date(2026, 12, 18))
        #expect(try news() == ["Today Booked the café"])
        try meet("lunch", "Lunch with Ines", [inesPhone], date(2026, 12, 22, 12))
        #expect(try news().isEmpty)
    }

    @Test func dismissingLastsUntilTheNoteSaysAnotherDay() throws {
        let note = try store.addNote("Half marathon in April", about: ines, on: date(2026, 12, 18))
        try store.dismiss(try #require(try plan().news.first))
        #expect(try news().isEmpty)
        try store.setNote(note, text: "Half marathon in May")
        #expect(try news() == ["May Half marathon"])
    }

    @Test func nobodyWhoDiedHasPlans() throws {
        try store.addNote("Half marathon in April", about: ines, on: date(2026, 12, 18))
        try store.edit(ines) { $0.set(Field.deathday, "2026-12-20") }
        #expect(try plan().news.allSatisfy { $0.note == nil })
    }
}
