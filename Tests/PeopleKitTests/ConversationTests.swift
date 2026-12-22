import Foundation
import Testing
@testable import PeopleKit

struct ConversationTests {
    private let owen = phone("0171 2345678"), hanna = phone("0172 1111111")

    private struct FixedTopics: TopicReader {
        var answer: String?
        func topics(in messages: [ConversationMessage], with name: String) async -> String? { answer }
    }

    private func store() throws -> (PeopleStore, PersonSummary.Subject) {
        let store = try makeStore()
        let id = try store.addPerson(named: "Owen Achebe", identities: [owen])
        try store.addPerson(named: "Hanna Virtanen", identities: [hanna])
        return (store, .person(id))
    }

    private func conversation(_ entry: TimelineEntry?) throws -> Conversation {
        guard case let .conversation(conversation) = entry?.kind else { throw CancellationError() }
        return conversation
    }

    @Test func groupsMessagesByDayAndChat() throws {
        let (store, subject) = try store()
        var items = (0..<51).map { text("a\($0)", owen, "Message \($0)", at: date(2026, 11, 30, 9, $0), outgoing: $0 % 2 == 0) }
        // Just before and after midnight in Berlin.
        items += [text("b", owen, "Good night", at: date(2026, 11, 29, 23, 59)), text("c", owen, "See you at the hike", at: date(2026, 11, 30, 12), group: "hiking")]
        items.append(HistoryItem(id: "call", channel: .phone, direction: .outgoing, date: date(2026, 11, 30, 18), participants: [owen], duration: 60))
        try store.history.save(items)
        let entries = try store.timeline(subject, now: date(2026, 12, 22), calendar: berlin).entries
        #expect(entries.map(\.title) == ["Phone call", "See you at the hike", "51 messages", "Good night"])
        #expect(entries[2].detail == "“Message 50”")
        let messages = try store.messages(in: conversation(entries[2]), calendar: berlin)
        #expect(messages.count == 51 && messages.first?.text == "Message 0" && messages.first?.isOutgoing == true)
    }

    @Test func groupShowsWhatEveryoneWrote() throws {
        let (store, subject) = try store()
        try store.history.save([
            text("1", owen, "Who brings lunch?", at: date(2026, 11, 30, 9), group: "hiking"), text("2", hanna, "Me", at: date(2026, 11, 30, 10), group: "hiking"),
        ])
        let entry = try store.timeline(subject, calendar: berlin).entries.first
        #expect(try store.messages(in: conversation(entry), calendar: berlin).map(\.sender) == ["Owen", "Hanna"])
    }

    @Test func movesBetweenDaysOfTheSameChat() throws {
        let (store, subject) = try store()
        try store.history.save([
            text("1", owen, "One", at: date(2026, 11, 1)), text("2", owen, "Group", at: date(2026, 11, 5), group: "hiking"),
            text("3", owen, "Two", at: date(2026, 11, 10)), text("4", owen, "Three", at: date(2026, 11, 10, 13)),
        ])
        let newest = try conversation(store.timeline(subject, calendar: berlin).entries.first)
        #expect(newest.count == 2)
        #expect(try store.conversation(nextTo: newest, later: true, calendar: berlin) == nil)
        let earlier = try #require(try store.conversation(nextTo: newest, later: false, calendar: berlin))
        #expect(try store.messages(in: earlier, calendar: berlin).map(\.text) == ["One"])
        #expect(try store.conversation(nextTo: earlier, later: true, calendar: berlin) == newest)
        #expect(try store.conversation(nextTo: earlier, later: false, calendar: berlin) == nil)
    }

    @Test func longHistoryLoadsInParts() throws {
        let (store, subject) = try store()
        try store.history.save((0..<900).map { text("\($0)", owen, "Message", at: date(2024, 1, 1).addingTimeInterval(Double($0) * 86400 / 10)) })
        let first = try store.timeline(subject, calendar: berlin, limit: 20)
        #expect(first.entries.count == 20 && first.hasMore)
        let all = try store.timeline(subject, calendar: berlin, limit: 1000)
        #expect(!all.hasMore && Array(all.entries.prefix(20)) == first.entries)
        #expect(all.entries.compactMap { try? conversation($0).count }.reduce(0, +) == 900)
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
}
