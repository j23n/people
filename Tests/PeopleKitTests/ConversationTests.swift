import Foundation
import Testing
@testable import PeopleKit

struct ConversationTests {
    private let owen = phone("0171 2345678"), hanna = phone("0172 1111111")

    private struct FixedTopics: TopicReader {
        var answer: String?
        func topics(in messages: [ConversationMessage], with name: String) async -> String? { answer }
        func summary(of messages: [ConversationMessage], with name: String) async -> String? { answer.map { "\($0), \(messages.count) messages" } }
    }

    private func store() throws -> (PeopleStore, PersonSummary.Subject) {
        let store = try makeStore()
        let id = try store.addPerson(named: "Owen Achebe", identities: [owen])
        try store.addPerson(named: "Hanna Virtanen", identities: [hanna])
        return (store, .person(id))
    }

    private func conversation(_ entry: TimelineEntry?) throws -> Conversation {
        try #require(entry?.conversation)
    }

    @Test func groupsMessagesByDayAndChat() throws {
        let (store, subject) = try store()
        var items = (0..<51).map { text("a\($0)", owen, "Message \($0)", at: date(2026, 11, 30, 9, $0), outgoing: $0 % 2 == 0) }
        // Just before and after midnight in Berlin.
        items += [text("b", owen, "Good night", at: date(2026, 11, 29, 23, 59)), text("c", owen, "See you at the hike", at: date(2026, 11, 30, 12), group: "hiking")]
        items.append(HistoryItem(id: "call", channel: .phone, direction: .outgoing, date: date(2026, 11, 30, 18), participants: [owen], duration: 60))
        try store.history.save(items)
        let entries = try store.timeline(subject, now: date(2026, 12, 22), calendar: berlin).entries
        #expect(entries.map(\.amount) == ["1 min", "1 message in a group", "51 messages", "1 message"])
        #expect(entries.map(\.detail) == ["Phone call", "See you at the hike", "“Message 50”", "Good night"])
        #expect(try store.timeline(subject, kind: .call, now: date(2026, 12, 22), calendar: berlin).entries.count == 1)
        let messages = try store.messages(in: conversation(entries[2]), calendar: berlin)
        #expect(messages.count == 51 && messages.first?.text == "Message 0" && messages.first?.isOutgoing == true)
    }

    @Test func groupShowsWhatEveryoneWrote() throws {
        let (store, subject) = try store()
        try store.history.save([
            text("1", owen, "Who brings lunch?", at: date(2026, 11, 30, 9), group: "hiking"), text("2", hanna, "Me", at: date(2026, 11, 30, 10), group: "hiking"),
            text("3", owen, "Great", at: date(2026, 11, 30, 11), group: "hiking"),
        ])
        let entry = try store.timeline(subject, calendar: berlin).entries.first
        #expect(try store.messages(in: conversation(entry), calendar: berlin).map(\.sender) == ["Owen", "Hanna", "Owen"])
        #expect(try store.log(calendar: berlin).entries.isEmpty)
    }

    @Test func searchingKeepsOnlyWhatMatches() throws {
        let (store, subject) = try store()
        try store.history.save([
            text("1", owen, "The flat has a balcony", at: date(2026, 11, 1, 9)), text("2", owen, "Nice", at: date(2026, 11, 1, 10)),
            text("3", owen, "We took the flat", at: date(2026, 11, 1, 11)), text("4", hanna, "Which flat?", at: date(2026, 11, 2)),
        ])
        guard case let .person(id) = subject else { return }
        try store.addNote("Looking for a flat", about: id, on: date(2026, 10, 1))
        try store.addNote("Allergic to nuts", about: id, on: date(2026, 10, 2))
        let entries = try store.timeline(subject, matching: "flat", now: date(2026, 12, 22), calendar: berlin).entries
        #expect(entries.map(\.amount) == ["2 messages", "Note"])
        #expect(try store.messages(in: conversation(entries.first), matching: "flat", calendar: berlin).map(\.id) == ["1", "3"])
    }

    @Test func showsWhatEmailsSay() throws {
        let (store, subject) = try store()
        func email(_ id: String, _ day: Int, _ title: String?, _ text: String?, group: String? = nil) -> HistoryItem {
            HistoryItem(id: id, channel: .email, direction: .incoming, date: date(2026, 12, day), participants: [owen], group: group, title: title, text: text)
        }
        try store.history.save([email("1", 1, "Hut", "It has 8 beds"), email("2", 2, "Only a subject", nil), email("3", 3, "To all", nil, group: "email:3"), email("4", 3, nil, "Hello")])
        let entries = try store.timeline(subject, now: date(2026, 12, 22), calendar: berlin).entries
        #expect(entries.map(\.detail) == ["Email", "To all", "Only a subject", "Hut"] || entries.map(\.detail) == ["To all", "Email", "Only a subject", "Hut"])
        #expect(entries.map { $0.conversation != nil }.count { $0 } == 2, "one email opens if there is something to read")
        let messages = try store.messages(in: conversation(entries.last), calendar: berlin)
        #expect(messages.map(\.subject) == ["Hut"] && messages.map(\.text) == ["It has 8 beds"])
        #expect(try store.timeline(subject, matching: "beds", now: date(2026, 12, 22), calendar: berlin).entries.map(\.detail) == ["Hut"])
        #expect(try store.search("beds", now: date(2026, 12, 22)).messages.map(\.text) == ["Hut\nIt has 8 beds"])
    }

    @Test func logHasEveryoneOncePerDay() throws {
        let (store, subject) = try store()
        let shop = Identity(.email, "shop@example.com"), stranger = phone("0173 5555555")
        try store.history.save([
            text("1", owen, "One", at: date(2026, 12, 20, 9)), text("2", hanna, "Two", at: date(2026, 12, 20, 10)), text("3", owen, "Three", at: date(2026, 12, 20, 11)),
            text("4", stranger, "Hello", at: date(2026, 12, 19)),
            HistoryItem(id: "5", channel: .email, direction: .incoming, date: date(2026, 12, 21), participants: [shop], title: "Sale"),
            HistoryItem(id: "6", channel: .meeting, direction: .none, date: date(2026, 12, 18), participants: [owen, hanna], title: "Lunch", duration: 5400),
            HistoryItem(id: "7", channel: .meeting, direction: .none, date: date(2026, 12, 24), participants: [owen], title: "Walk"),
        ])
        guard case let .person(id) = subject else { return }
        try store.addNote("Coffee", about: id, on: date(2026, 12, 17), channel: .inPerson)
        try store.addNote("Allergic to nuts", about: id, on: date(2026, 12, 16))
        let entries = try store.log(now: date(2026, 12, 22), calendar: berlin).entries
        #expect(entries.map(\.amount) == ["2 messages", "1 message", "1 message", "1 h 30 min", "Met", "Note"])
        #expect(entries.map(\.name) == ["Owen Achebe", "Hanna Virtanen", stranger.formatted, "Owen Achebe, Hanna Virtanen", "Owen Achebe", "Owen Achebe"])
        #expect(try store.log(.met, now: date(2026, 12, 22), calendar: berlin).entries.count == 2)
        #expect(try store.contactThisYear(subject, now: date(2026, 12, 22), calendar: berlin) == "2 messages, 2 meetings this year")
    }

    @Test func aNoteIsAnInteractionButNotContact() throws {
        let (store, subject) = try store(), now = date(2026, 12, 22)
        guard case let .person(id) = subject else { return }
        try store.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        try store.addNote("Allergic to nuts", about: id, on: date(2026, 12, 10))
        #expect(try store.log(now: now, calendar: berlin).entries.map(\.amount) == ["Note", "1 message"])
        #expect(try store.lastContact(id, now: now)?.date == date(2026, 12, 1))

        try store.addNote("Looking for a flat", about: id, on: date(2026, 12, 12), channel: .inPerson)
        try store.addNote("", about: id, on: date(2026, 12, 13), channel: .phone)
        #expect(try store.lastContact(id, now: now)?.date == date(2026, 12, 13))
        // The filter finds everything that was written, also about a meeting.
        #expect(try store.log(.note, now: now, calendar: berlin).entries.map(\.detail) == ["Looking for a flat", "Allergic to nuts"])
        #expect(try store.timeline(subject, kind: .note, now: now, calendar: berlin).entries.map(\.detail) == ["Looking for a flat", "Allergic to nuts"])
        #expect(try store.timeline(subject, kind: .met, now: now, calendar: berlin).entries.map(\.detail) == ["Looking for a flat"])
    }

    @Test func aNoteCanMoveToAnotherDayAndBecomeContact() throws {
        let (store, subject) = try store()
        guard case let .person(id) = subject else { return }
        try store.addNote("Allergic to nuts", about: id, on: date(2026, 12, 10))
        func note() throws -> Note { try #require(try store.graph().notes[id]?.first) }
        try store.setNote(note(), text: "Allergic to nuts", on: date(2026, 12, 8), channel: .inPerson)
        #expect(try note().date == date(2026, 12, 8) && note().text == "Allergic to nuts" && note().kind == .met)
        try store.setNote(note(), text: "Allergic to all nuts", on: date(2026, 12, 8), channel: nil)
        #expect(try note().text == "Allergic to all nuts" && note().channel == nil)
        #expect(try store.lastContact(id, now: date(2026, 12, 22)) == nil)
    }

    @Test func longHistoryLoadsInParts() throws {
        let (store, subject) = try store()
        try store.history.save((0..<900).map { text("\($0)", owen, "Message", at: date(2024, 1, 1).addingTimeInterval(Double($0) * 86400 / 10)) })
        let first = try store.timeline(subject, calendar: berlin, limit: 20)
        #expect(first.entries.count == 20 && first.hasMore)
        let all = try store.timeline(subject, calendar: berlin, limit: 1000)
        #expect(!all.hasMore && Array(all.entries.prefix(20)) == first.entries)
        #expect(all.entries.map { $0.conversation?.count ?? 1 }.reduce(0, +) == 900)
    }

    @Test func topicsGoWhenAMessageDoes() async throws {
        let (store, subject) = try store()
        try store.history.save((0..<5).map { text("\($0)", owen, "Message \($0)", at: date(2026, 11, 30, 9, $0)) })
        let talk = try conversation(store.timeline(subject, calendar: berlin).entries.first)
        #expect(try await store.topics(of: talk, with: FixedTopics(answer: "the hike"), calendar: berlin) == "the hike")
        #expect(try await store.topics(of: talk, with: FixedTopics(answer: nil), calendar: berlin) == "the hike")
        try store.history.delete(["2"])
        #expect(try store.db.query("SELECT COUNT(*) FROM topics") { $0.int(0) } == [0])
        #expect(try await store.topics(of: talk, with: FixedTopics(answer: nil), calendar: berlin) == nil)
    }

    @Test func summaryFollowsTheLatestMessage() async throws {
        let (store, subject) = try store()
        try store.history.save((0..<5).map { text("\($0)", owen, "Message \($0)", at: date(2026, 11, 30, 9, $0)) })
        #expect(try await store.summary(of: subject, with: FixedTopics(answer: "The hike")) == "The hike, 5 messages")
        #expect(try await store.summary(of: subject, with: FixedTopics(answer: nil)) == "The hike, 5 messages")
        try store.history.save([text("5", owen, "Message 5", at: date(2026, 12, 1))])
        #expect(try await store.summary(of: subject, with: FixedTopics(answer: "The flat")) == "The flat, 6 messages")
        try store.history.delete(["2"])
        #expect(try await store.summary(of: subject, with: FixedTopics(answer: nil)) == nil)
    }
}
