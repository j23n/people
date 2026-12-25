import Foundation

/// The messages or emails of one day, in one chat.
public struct Conversation: Identifiable, Hashable, Sendable {
    public let subject: PersonSummary.Subject
    public let kind: TimelineEntry.Kind
    public let day: Date
    /// Nil for one-to-one messages, from any app.
    public let group: String?
    /// How many there are. In a group, how many are this person's.
    public let count: Int

    public var id: String {
        "\(subject.key) \(Int(day.timeIntervalSince1970)) \(group ?? "")\(kind == .email ? " email" : "")"
    }
}

extension Note {
    /// What it is in the history.
    public var kind: TimelineEntry.Kind { channel.map(TimelineEntry.Kind.init) ?? .note }
}

extension PersonSummary.Subject {
    var key: String {
        switch self {
        case let .person(id): id.rawValue
        case let .unnamed(identity): identity.key
        }
    }
}

/// One line in the history: a day's messages with someone, a call, a meeting,
/// a day's emails or a note.
public struct TimelineEntry: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable, CaseIterable {
        case messages, met, call, email, note

        public init(_ channel: Channel) {
            self = switch channel {
            case .message, .signal, .linkedin: .messages
            case .email: .email
            case .phone, .facetime, .facetimeAudio, .signalCall: .call
            case .meeting, .inPerson: .met
            }
        }

        var channels: Set<Channel> { Set(Channel.allCases.filter { Self($0) == self }) }

        /// One of them, such as "Call" or "Met".
        public var name: String {
            switch self {
            case .messages: "Message"
            case .met: "Met"
            case .call: "Call"
            case .email: "Email"
            case .note: "Note"
            }
        }
    }

    public let id: String
    public let subject: PersonSummary.Subject
    /// Everyone it was with.
    public let name: String
    public let kind: Kind
    /// Such as "51 messages", "45 min" or "Met".
    public let amount: String
    /// Such as the latest message, the subject or the note.
    public let detail: String
    public let date: Date
    /// Set when there are several messages, or emails with a text, to open.
    public var conversation: Conversation?
    /// Set for entries written in this app, which can be edited or deleted.
    public var entity: EntityID?
    /// Set for calendar events, whose people can be changed.
    public var event: String?
}

/// History, newest first.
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
    /// Of an email that has a text too.
    public var subject: String?
}

extension PeopleStore {
    /// Everything with one person. `query` keeps only what contains its words,
    /// and `limit` counts entries, not messages.
    public func timeline(_ subject: PersonSummary.Subject, kind: TimelineEntry.Kind? = nil, matching query: String = "", now: Date = Date(),
                         calendar: Calendar = .current, limit: Int = 40) throws -> Timeline {
        let graph = try graph()
        guard let (identities, _) = Self.participant(subject, in: graph) else { return Timeline() }
        let person: EntityID? = if case let .person(id) = subject { graph.resolve(id) } else { nil }
        let name = person.flatMap(graph.person)?.name ?? identities.first.map(graph.name(of:)) ?? ""
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try assemble(kind, matching: words, among: person.map { [$0] } ?? [], now: now, calendar: calendar, limit: limit) { fetch in
            words.isEmpty ? try history.items(with: identities, channels: kind?.channels, before: now.addingTimeInterval(1), limit: fetch)
                : try history.search(words, with: identities, limit: fetch).map(\.item).filter { $0.date <= now && kind?.channels.contains($0.channel) ?? true }
        } of: { _ in (subject, name) }
    }

    /// Everything with everyone. Group chats are left out, because they aren't
    /// contact with anyone in particular.
    public func log(_ kind: TimelineEntry.Kind? = nil, since: Date? = nil, now: Date = Date(), calendar: Calendar = .current, limit: Int = 40) throws -> Timeline {
        let graph = try graph()
        let isKnowable = try knowable(graph)
        let channels = kind?.channels ?? Set(Channel.allCases)
        var timeline = try assemble(kind, among: Array(graph.people.keys), now: now, calendar: calendar, limit: limit) { fetch in
            try history.directItems(channels: channels, until: now, limit: fetch)
        } of: { item in
            let people = graph.contacts(in: item)
            if let first = people.first { return (.person(first), people.compactMap { graph.person($0)?.name }.formatted(.list(type: .and, width: .narrow))) }
            guard item.channel != .meeting, let identity = item.participants.first, isKnowable(identity, item.channel) else { return nil }
            return (.unnamed(identity), graph.name(of: identity))
        }
        timeline.entries.removeAll { $0.date < since ?? .distantPast }
        return timeline
    }

    /// Reads as much history as it takes to fill `limit` entries, and adds what
    /// was written in this app about `people`.
    private func assemble(_ kind: TimelineEntry.Kind?, matching query: String = "", among people: [EntityID], now: Date, calendar: Calendar, limit: Int,
                          read: (_ limit: Int) throws -> [HistoryItem],
                          of subject: (HistoryItem) -> (PersonSummary.Subject, String)?) throws -> Timeline {
        let graph = try graph()
        let phrases = Phrases(now: now, calendar: calendar)
        var items: [HistoryItem] = []
        var entries: [TimelineEntry] = []
        var isComplete = false
        var fetch = 400
        repeat {
            let found = try read(fetch)
            isComplete = found.count < fetch
            items = found
            // The oldest day may have been cut in half.
            if !isComplete, let last = items.last { items.removeAll { calendar.isDate($0.date, inSameDayAs: last.date) } }
            entries = Self.entries(for: items, phrases: phrases, of: subject)
            fetch *= 4
        } while !isComplete && entries.count <= limit

        let start = isComplete ? Date.distantPast : items.last.map { calendar.startOfDay(for: $0.date) } ?? now
        func isWanted(_ date: Date, _ channel: Channel?, _ text: String) -> Bool {
            // What was written about a call or a meeting is a note as well.
            date >= start && date <= now && (kind == nil || kind == channel.map(TimelineEntry.Kind.init) ?? .note || kind == .note && !text.isEmpty)
                && (query.isEmpty || text.localizedStandardContains(query))
        }
        let sent = Dictionary(grouping: items.filter { $0.direction == .outgoing }, by: \.channel)
        for id in people {
            guard let person = graph.people[id] else { continue }
            // With everyone, a note about several people is there once.
            for note in graph.notes[id] ?? [] where (people.count == 1 || note.person == id) && isWanted(note.date, note.channel, note.plain) {
                entries.append(TimelineEntry(id: note.id.rawValue, subject: .person(id), name: people.count == 1 ? person.name : graph.names(of: note), kind: note.kind,
                                             amount: note.kind.name, detail: note.plain, date: note.date, entity: note.id))
            }
            for outreach in graph.outreach[id] ?? [] where isWanted(outreach.date, outreach.channel, "") {
                // Once the Mac has imported the real thing, this has done its job.
                guard !(sent[outreach.channel] ?? []).contains(where: { item in
                    abs(item.date.timeIntervalSince(outreach.date)) < 15 * 60 && item.participants.contains { graph.owner(of: $0) == id }
                }) else { continue }
                entries.append(TimelineEntry(id: outreach.id.rawValue, subject: .person(id), name: person.name, kind: .init(outreach.channel),
                                             amount: Self.headline(outreach), detail: outreach.channel.name, date: outreach.date, entity: outreach.id))
            }
        }
        var timeline = Timeline()
        timeline.entries = Array(entries.sorted { ($0.date, $0.id) > ($1.date, $1.id) }.prefix(limit))
        timeline.hasMore = !isComplete || entries.count > limit
        return timeline
    }

    static func participant(_ subject: PersonSummary.Subject, in graph: PeopleGraph) -> (identities: [Identity], name: String)? {
        switch subject {
        case let .unnamed(identity): ([identity], graph.name(of: identity))
        case let .person(id): graph.person(id).map { ($0.traces, $0.firstName) }
        }
    }

    private static func entries(for items: [HistoryItem], phrases: Phrases, of subject: (HistoryItem) -> (PersonSummary.Subject, String)?) -> [TimelineEntry] {
        struct Key: Hashable { var subject: PersonSummary.Subject; var kind: TimelineEntry.Kind; var day: Date; var group: String? }
        var result: [TimelineEntry] = []
        // Items come newest first, and grouping keeps their order.
        var talks: [Key: (name: String, items: [HistoryItem])] = [:]
        for item in items {
            guard let (subject, name) = subject(item) else { continue }
            let kind = TimelineEntry.Kind(item.channel)
            guard kind == .messages || kind == .email else {
                let amount = item.missed ? "Missed" : item.duration.map(phrases.shortDuration) ?? kind.name
                result.append(TimelineEntry(id: item.id, subject: subject, name: name, kind: kind, amount: amount, detail: phrases.headline(item), date: item.date,
                                            event: item.channel == .meeting ? item.id : nil))
                continue
            }
            talks[Key(subject: subject, kind: kind, day: phrases.calendar.startOfDay(for: item.date), group: item.group), default: (name, [])].items.append(item)
        }
        for (key, talk) in talks {
            guard let latest = talk.items.first else { continue }
            let count = talk.items.count
            let conversation = Conversation(subject: key.subject, kind: key.kind, day: key.day, group: key.group, count: count)
            let place = key.group == nil ? "" : " in \(latest.title ?? "a group")"
            result.append(TimelineEntry(
                id: conversation.id, subject: key.subject, name: talk.name, kind: key.kind,
                amount: "\(count) \(key.kind == .email ? "email" : "message")\(count == 1 ? "" : "s")\(key.kind == .email ? "" : place)",
                detail: count == 1 || key.kind == .email ? phrases.headline(latest) : "“\(phrases.headline(latest))”",
                date: latest.date, conversation: count == 1 && (key.kind != .email || latest.text == nil) ? nil : conversation))
        }
        return result
    }

    // MARK: One conversation

    /// Oldest first. In a group this includes what everyone wrote. `query`
    /// keeps only what contains its words.
    public func messages(in conversation: Conversation, matching query: String = "", calendar: Calendar = .current) throws -> [ConversationMessage] {
        let graph = try graph()
        guard let (identities, _) = Self.participant(conversation.subject, in: graph) else { return [] }
        let end = Self.end(of: conversation, calendar)
        var items = if let group = conversation.group {
            try history.items(inGroup: group, from: conversation.day, before: end)
        } else {
            try history.items(with: identities, channels: conversation.kind.channels, before: end, since: conversation.day, limit: .max).filter { $0.group == nil }
        }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let hits = Set(try history.search(query, with: identities, limit: .max).map(\.id))
            items.removeAll { !hits.contains($0.id) }
        }
        return items.reversed().map { item in
            let sender = item.participants.first, isEmail = item.channel == .email
            return ConversationMessage(
                id: item.id, text: item.text ?? (item.group == nil || isEmail ? item.title : nil) ?? (isEmail ? "No text" : "Attachment"), isOutgoing: item.direction == .outgoing,
                sender: item.group == nil || item.direction == .outgoing ? nil : sender.map { graph.person(graph.owner(of: $0))?.firstName ?? graph.name(of: $0) },
                channel: item.channel, date: item.date, subject: isEmail && item.text != nil ? item.title : nil)
        }
    }

    private static func end(of conversation: Conversation, _ calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: 1, to: conversation.day) ?? conversation.day.addingTimeInterval(86400)
    }
}

/// Describes messages in a few words. Only ever given messages on this device.
public protocol TopicReader: Sendable {
    /// What one conversation was about, such as "moving house, the hike".
    func topics(in messages: [ConversationMessage], with name: String) async -> String?
    /// A sentence or two on the latest between you and someone.
    func summary(of messages: [ConversationMessage], with name: String) async -> String?
}

// What a reader said is kept on this device until one of the messages it was
// about changes. It is never synced.
extension PeopleStore {
    /// Shorter conversations are quicker to read than to describe.
    public static let messagesWorthATopic = 4
    private static let summarisedItems = 60

    public func topics(of conversation: Conversation, with reader: some TopicReader, calendar: Calendar = .current) async throws -> String? {
        guard conversation.kind == .messages, conversation.count >= Self.messagesWorthATopic else { return nil }
        return try await described(conversation.id, conversation.subject, from: conversation.day, until: Self.end(of: conversation, calendar)) {
            try self.messages(in: conversation, calendar: calendar)
        } by: { await reader.topics(in: $0, with: $1) }
    }

    public func summary(of subject: PersonSummary.Subject, with reader: some TopicReader, now: Date = Date()) async throws -> String? {
        func latest() throws -> [ConversationMessage] {
            guard let (identities, _) = Self.participant(subject, in: try graph()) else { return [] }
            return try history.items(with: identities, directOnly: true, before: now, limit: Self.summarisedItems).reversed().compactMap { item in
                (item.channel == .meeting ? item.title : item.channel == .email ? item.subjectAndText : item.text ?? item.title).map {
                    ConversationMessage(id: item.id, text: $0, isOutgoing: item.direction == .outgoing, sender: nil, channel: item.channel, date: item.date)
                }
            }
        }
        let messages = try latest()
        guard messages.count >= Self.messagesWorthATopic, let first = messages.first, let last = messages.last else { return nil }
        return try await described("summary \(subject.key)", subject, from: first.date, until: last.date.addingTimeInterval(1), latest) { await reader.summary(of: $0, with: $1) }
    }

    private func described(_ id: String, _ subject: PersonSummary.Subject, from start: Date, until end: Date, _ messages: () throws -> [ConversationMessage],
                           by describe: ([ConversationMessage], String) async -> String?) async throws -> String? {
        let known = try messages()
        let stored = try db.query("SELECT text FROM topics WHERE id = ? AND since = ? AND until = ? AND count = ?", [
            .text(id), SQLValue(start), SQLValue(end), SQLValue(known.count),
        ]) { $0.string(0) }.first
        if let stored { return stored }
        guard let name = Self.participant(subject, in: try graph())?.name, let text = await describe(known, name), !text.isEmpty,
              // Something may have been deleted in the meantime.
              try messages() == known else { return nil }
        try db.execute("INSERT OR REPLACE INTO topics(id, since, until, count, text) VALUES(?, ?, ?, ?, ?)", [
            .text(id), SQLValue(start), SQLValue(end), SQLValue(known.count), .text(text),
        ])
        return text
    }
}
