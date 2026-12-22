import Foundation

/// The messages of one day in one chat.
public struct Conversation: Identifiable, Hashable, Sendable {
    public let subject: PersonSummary.Subject
    public let day: Date
    /// Nil for one-to-one messages, from any app.
    public let group: String?
    public let groupName: String?
    /// How many messages there are. In a group, how many are this person's.
    public let count: Int

    public var id: String {
        let who = switch subject {
        case let .person(id): id.rawValue
        case let .unnamed(identity): identity.key
        }
        return "\(who) \(Int(day.timeIntervalSince1970)) \(group ?? "")"
    }
}

/// History with one person, newest first.
public struct Timeline: Sendable, Equatable {
    public var entries: [TimelineEntry] = []
    /// Whether a larger limit would show more.
    public var hasMore = false
    public init() {}
}

public struct ConversationMessage: Identifiable, Sendable, Hashable {
    public let id: String
    public let text: String
    public let isOutgoing: Bool
    /// Who wrote it, in a group. Nil for your own.
    public let sender: String?
    public let channel: Channel
    public let date: Date
}

/// Says in a few words what a conversation was about.
public protocol TopicReader: Sendable {
    func topics(in messages: [ConversationMessage], with name: String) async -> String?
}

extension PeopleStore {
    static let conversationChannels: Set<Channel> = [.message, .signal, .linkedin]

    /// Messages are grouped by day and chat. Everything else has its own entry.
    /// `limit` counts entries, not messages.
    public func timeline(_ subject: PersonSummary.Subject, now: Date = Date(), calendar: Calendar = .current, limit: Int = 40) throws -> Timeline {
        let graph = try graph()
        let phrases = Phrases(now: now, calendar: calendar)
        guard let (identities, name) = Self.participant(subject, in: graph) else { return Timeline() }

        var items: [HistoryItem] = []
        var entries: [TimelineEntry] = []
        var isComplete = false
        var fetch = 400
        repeat {
            items = try history.items(with: identities, limit: fetch)
            isComplete = items.count < fetch
            // The oldest day may have been cut in half.
            if !isComplete, let last = items.last { items.removeAll { calendar.isDate($0.date, inSameDayAs: last.date) } }
            entries = Self.entries(for: items, subject: subject, name: name, phrases: phrases)
            fetch *= 4
        } while !isComplete && entries.count <= limit

        if case let .person(id) = subject, let id = graph.resolve(id) {
            let start = isComplete ? Date.distantPast : items.last.map { calendar.startOfDay(for: $0.date) } ?? .distantPast
            entries += (graph.notes[id] ?? []).filter { $0.date >= start }.map { note in
                TimelineEntry(id: note.id.rawValue, kind: .note, title: note.text.isEmpty ? note.channel?.name ?? "Note" : note.text,
                              detail: note.text.isEmpty ? "Note" : note.channel.map { "Note, \(Self.lowercasedName($0))" } ?? "Note", date: note.date, entity: note.id)
            }
            entries += (graph.outreach[id] ?? []).filter { sent in
                // Once the Mac has imported the real thing, this has done its job.
                sent.date >= start && !items.contains { $0.channel == sent.channel && $0.direction == .outgoing && abs($0.date.timeIntervalSince(sent.date)) < 15 * 60 }
            }.map {
                TimelineEntry(id: $0.id.rawValue, kind: .outreach($0.channel), title: Self.headline($0),
                              detail: $0.channel.name, date: $0.date, entity: $0.id)
            }
        }
        var timeline = Timeline()
        timeline.entries = Array(entries.sorted { ($0.date, $0.id) > ($1.date, $1.id) }.prefix(limit))
        timeline.hasMore = !isComplete || entries.count > limit
        return timeline
    }

    private static func lowercasedName(_ channel: Channel) -> String { channel == .inPerson ? "in person" : channel == .phone ? "phone" : channel.name }

    static func participant(_ subject: PersonSummary.Subject, in graph: PeopleGraph) -> (identities: [Identity], name: String)? {
        switch subject {
        case let .unnamed(identity): ([identity], graph.name(of: identity))
        case let .person(id): graph.person(id).map { ($0.identities, $0.firstName) }
        }
    }

    private static func entries(for items: [HistoryItem], subject: PersonSummary.Subject, name: String, phrases: Phrases) -> [TimelineEntry] {
        struct Key: Hashable { var day: Date; var group: String? }
        let messages = Dictionary(grouping: items.filter { conversationChannels.contains($0.channel) }) {
            Key(day: phrases.calendar.startOfDay(for: $0.date), group: $0.group)
        }
        let single = items.filter { !conversationChannels.contains($0.channel) }.map {
            TimelineEntry(id: $0.id, kind: .imported($0.channel), title: phrases.headline($0), detail: phrases.detail($0, with: name), date: $0.date, entity: nil)
        }
        // Items come newest first, and grouping keeps their order.
        return single + messages.compactMap { key, items in
            guard let latest = items.first else { return nil }
            let conversation = Conversation(subject: subject, day: key.day, group: key.group, groupName: latest.title, count: items.count)
            let place = key.group == nil ? "" : " in \(latest.title ?? "a group")"
            return TimelineEntry(
                id: conversation.id, kind: .conversation(conversation),
                title: items.count == 1 ? phrases.headline(latest) : "\(items.count) messages\(place)",
                detail: items.count == 1 ? phrases.detail(latest, with: name) : "“\(phrases.headline(latest))”", date: latest.date, entity: nil)
        }
    }

    // MARK: One conversation

    /// Oldest first. In a group this includes what everyone wrote.
    public func messages(in conversation: Conversation, calendar: Calendar = .current) throws -> [ConversationMessage] {
        let graph = try graph()
        guard let (identities, _) = Self.participant(conversation.subject, in: graph) else { return [] }
        let end = Self.end(of: conversation, calendar)
        let items = if let group = conversation.group {
            try history.items(inGroup: group, from: conversation.day, before: end)
        } else {
            try history.items(with: identities, before: end, since: conversation.day, limit: .max).filter { $0.group == nil }
        }
        return items.filter { Self.conversationChannels.contains($0.channel) }.reversed().map { item in
            let sender = item.participants.first
            return ConversationMessage(
                id: item.id, text: item.text ?? (item.group == nil ? item.title : nil) ?? "Attachment", isOutgoing: item.direction == .outgoing,
                sender: item.group == nil || item.direction == .outgoing ? nil : sender.map { graph.person(graph.owner(of: $0))?.firstName ?? graph.name(of: $0) },
                channel: item.channel, date: item.date)
        }
    }

    /// The same chat on the closest day before or after.
    public func conversation(nextTo conversation: Conversation, later: Bool, calendar: Calendar = .current) throws -> Conversation? {
        guard let (identities, _) = Self.participant(conversation.subject, in: try graph()),
              let date = try history.nextMessage(with: identities, group: conversation.group, channels: Self.conversationChannels,
                                                 later: later, than: later ? Self.end(of: conversation, calendar) : conversation.day) else { return nil }
        let day = calendar.startOfDay(for: date)
        let next = Conversation(subject: conversation.subject, day: day, group: conversation.group, groupName: conversation.groupName, count: 0)
        let count = try history.items(with: identities, before: Self.end(of: next, calendar), since: day, limit: .max)
            .count { $0.group == conversation.group && Self.conversationChannels.contains($0.channel) }
        return Conversation(subject: next.subject, day: day, group: next.group, groupName: next.groupName, count: count)
    }

    private static func end(of conversation: Conversation, _ calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: 1, to: conversation.day) ?? conversation.day.addingTimeInterval(86400)
    }

    // MARK: Topics

    /// Shorter conversations are quicker to read than to describe.
    public static let messagesWorthATopic = 4

    /// What a conversation was about. Kept on this device until one of its
    /// messages changes, and never synced.
    public func topics(of conversation: Conversation, with reader: some TopicReader, calendar: Calendar = .current) async throws -> String? {
        guard conversation.count >= Self.messagesWorthATopic else { return nil }
        let messages = try messages(in: conversation, calendar: calendar)
        let known = try db.query("SELECT text FROM topics WHERE id = ? AND count = ?", [.text(conversation.id), SQLValue(messages.count)]) { $0.string(0) }.first
        if let known { return known }
        guard let name = Self.participant(conversation.subject, in: try graph())?.name,
              let topics = await reader.topics(in: messages, with: name), !topics.isEmpty else { return nil }
        // Something may have been deleted while the reader was working.
        guard try self.messages(in: conversation, calendar: calendar) == messages else { return nil }
        try db.execute("INSERT OR REPLACE INTO topics(id, since, until, count, text) VALUES(?, ?, ?, ?, ?)", [
            .text(conversation.id), SQLValue(conversation.day), SQLValue(Self.end(of: conversation, calendar)), SQLValue(messages.count), .text(topics),
        ])
        return topics
    }
}
