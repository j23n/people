import Foundation
import Testing
@testable import PeopleKit

struct NoticeTests {
    private let now = date(2026, 12, 22, 10), store: PeopleStore
    private let elise: EntityID, jonas: EntityID, priya: EntityID

    init() throws {
        store = try makeStore()
        func add(_ name: String, _ number: String, _ circle: SocialCircle, days: Int, in store: PeopleStore, now: Date) throws -> EntityID {
            let id = try store.addPerson(named: name, identities: [phone(number)])
            try store.setCircle(circle, of: id)
            try store.history.save([text(name, phone(number), "Hi", at: now.addingTimeInterval(-Double(days) * 86400))])
            return id
        }
        // Up from December 24, with an interval of 60 days.
        elise = try add("Elise Fontaine", "0171 2345671", .close, days: 58, in: store, now: now)
        jonas = try add("Jonas Maier", "0171 2345672", .wider, days: 5, in: store, now: now)
        priya = try add("Priya Nair", "0171 2345673", .wider, days: 5, in: store, now: now)
        try store.edit(jonas) { $0.set(Field.birthday, "1986-12-25") }
        try remind(priya, "Return the book", on: date(2026, 12, 24, 0))
        store.didChange()
    }

    /// As if it was made before today.
    private func remind(_ person: EntityID, _ title: String, on day: Date) throws {
        try store.edit(.new(.reminder)) {
            $0.set(Field.person, person)
            $0.set(Field.title, title)
            $0.set(Field.date, day)
        }
    }

    private func notices(_ kinds: Set<Notice.Kind> = Set(Notice.Kind.allCases), from now: Date? = nil) throws -> [Notice] {
        try store.notices(kinds, from: now ?? self.now, calendar: berlin)
    }

    @Test func eachKindHasItsOwn() throws {
        let notices = try notices(), morning = date(2026, 12, 24, Notice.hour)
        #expect(notices.map(\.kind) == [.getInTouch, .reminders, .birthdays])
        #expect(notices.map(\.date) == [morning, morning, morning])
        #expect(notices.map(\.title) == ["Elise", "Return the book", "Jonas turns 40 tomorrow"])
        #expect(notices[0].body == "2 months since you talked" && notices[1].body == "Priya Nair")
        #expect(Set(notices.map(\.id)).count == notices.count)
    }

    @Test(arguments: Notice.Kind.allCases) func aKindCanBeOff(kind: Notice.Kind) throws {
        try store.history.save([HistoryItem(id: "walk", channel: .meeting, direction: .none, date: date(2026, 12, 22, 17), participants: [phone("0171 2345673")], title: "Walk", duration: 3600)])
        store.didChange()
        let all = try notices()
        #expect(Set(all.map(\.kind)) == Set(Notice.Kind.allCases))
        #expect(try notices(Set(Notice.Kind.allCases).subtracting([kind])) == all.filter { $0.kind != kind })
        #expect(try notices([kind]) == all.filter { $0.kind == kind })
    }

    @Test func everyReminderHasOneEvenOfOnePerson() throws {
        for title in ["Ask about the move", "Send the photos", "Plan the trip"] { try remind(priya, title, on: date(2026, 12, 24, 0)) }
        #expect(try Set(notices([.reminders]).map(\.title)) == ["Return the book", "Ask about the move", "Send the photos", "Plan the trip"])
    }

    @Test func whatWasUpYesterdayIsNotNew() throws {
        // Before the morning's have come.
        #expect(try notices(from: date(2026, 12, 24, 7)).map(\.title) == ["Elise", "Return the book", "Jonas turns 40 tomorrow"])
        #expect(try notices(from: date(2026, 12, 24, 10)).isEmpty)
        #expect(try notices(from: date(2026, 12, 25, 7)).isEmpty)
    }

    @Test func whatWasPutOffComesBack() throws {
        let nudge = try #require(try store.digest(now: date(2026, 12, 24, 10), calendar: berlin).nudges.first { $0.reminder != nil })
        try store.dismiss(nudge, until: date(2026, 12, 27, 0), at: date(2026, 12, 24, 10))
        #expect(try notices([.reminders], from: date(2026, 12, 24, 11)).map(\.date) == [date(2026, 12, 27, Notice.hour)])
    }

    @Test func aBirthdayIsLeftOutOnceYouWrote() throws {
        try store.edit(jonas) { $0.set(Field.birthdayLeadDays, 0) }
        let early = date(2026, 12, 25, 7)
        #expect(try notices([.birthdays], from: early).map(\.title) == ["Jonas turns 40 today"])
        try store.recordOutreach(to: jonas, by: .message, at: early)
        #expect(try notices([.birthdays], from: early).isEmpty)
    }

    @Test func theyFitInWhatTheSystemKeeps() throws {
        for index in 0..<80 { try remind(priya, "Reminder \(index)", on: date(2026, 12, 23 + index % 6, 0)) }
        let reminders = try notices([.reminders])
        #expect(reminders.count == Notice.mostSpecific)
        #expect(reminders.map(\.date) == reminders.map(\.date).sorted())
        #expect(Notice.mostSpecific + Notice.mostMeetings + Notice.days + 1 <= 64)
    }
}
