import Foundation
import PeopleKit

/// What the app has from LinkedIn.
public struct LinkedInSummary: Sendable, Equatable {
    /// Your own name there.
    public var name: String?
    public var messages = 0
    public var connections = 0
    public var oldest: Date?
    public var connectedAt: Date?
    public var updatedAt: Date?
    /// LinkedIn takes minutes to hours to hand out anything the first time.
    public var isPreparing = false
    /// Tokens last a year at most, and only a new one helps.
    public var needsToken = false

    public init(name: String? = nil, messages: Int = 0, connections: Int = 0, oldest: Date? = nil, connectedAt: Date? = nil, updatedAt: Date? = nil,
                isPreparing: Bool = false, needsToken: Bool = false) {
        (self.name, self.messages, self.connections, self.oldest) = (name, messages, connections, oldest)
        (self.connectedAt, self.updatedAt, self.isPreparing, self.needsToken) = (connectedAt, updatedAt, isPreparing, needsToken)
    }
}

/// Copies LinkedIn messages into the app through LinkedIn's own API for
/// members in the EEA and Switzerland. New ones come from its list of changes
/// about once an hour. The whole inbox is read once a day, which has the
/// history and whatever the changes lacked.
///
/// Connections aren't added as people. They give names to profiles, and tell
/// where the people who are here already work.
public struct LinkedInImporter: Sendable {
    /// LinkedIn asks for no more than one look an hour. The app looks for
    /// anything new every quarter of an hour.
    static let changesEvery: TimeInterval = 55 * 60
    static let everythingEvery: TimeInterval = 23 * 3600
    static let batchSize = 1000
    /// The inbox and the changes may round the time of a message differently.
    static let sameMoment: TimeInterval = 2
    private static let secret = "linkedin"

    struct State: Codable, Equatable {
        var connectedAt: Date
        /// LinkedIn's identifier for you.
        var member: String?
        var name: String?
        /// Your own profile.
        var me: String?
        var isRefused = false
        var checkedAt: Date?
        /// Where to go on in the list of changes, in milliseconds.
        var changesFrom: Int?
        var profilesAt: Date?
        var inboxAt: Date?

        var isPreparing: Bool { profilesAt == nil && inboxAt == nil }
    }

    let store: PeopleStore
    let secrets: any SecretStore
    let send: LinkedInClient.Send
    var pause = Duration.seconds(2)

    public init(store: PeopleStore, secrets: any SecretStore) throws { try self.init(store: store, secrets: secrets, send: LinkedInClient.live) }

    init(store: PeopleStore, secrets: any SecretStore, send: @escaping LinkedInClient.Send) throws {
        (self.store, self.secrets, self.send) = (store, secrets, send)
        // Messages are only here if they arrived as a change, because that is
        // all a later edit or deletion refers to.
        try store.db.executeScript("""
        CREATE TABLE IF NOT EXISTS linkedin_connections(profile TEXT PRIMARY KEY, email TEXT, company TEXT, position TEXT) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS linkedin_conversations(id TEXT PRIMARY KEY, others TEXT NOT NULL, title TEXT) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS linkedin_messages(id TEXT PRIMARY KEY, item TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID;
        """)
    }

    // MARK: The account

    func state() throws -> State? { try store.setting("linkedin.state") }
    private func save(_ state: State?) throws { try store.setSetting("linkedin.state", to: state) }
    private func client(_ token: String) -> LinkedInClient { LinkedInClient(token: token, send: send, pause: pause) }

    /// Nil when LinkedIn isn't connected.
    public func summary() throws -> LinkedInSummary? {
        guard let state = try state() else { return nil }
        let (messages, oldest) = try store.db.query("SELECT COUNT(*), MIN(at) FROM items WHERE channel = ?", [.text(Channel.linkedin.rawValue)]) {
            ($0.int(0), $0.optionalDouble(1))
        }.first ?? (0, nil)
        return LinkedInSummary(name: state.name, messages: messages, connections: try store.db.query("SELECT COUNT(*) FROM linkedin_connections") { $0.int(0) }.first ?? 0,
                               oldest: oldest.map(Date.init(timeIntervalSince1970:)), connectedAt: state.connectedAt, updatedAt: state.checkedAt,
                               isPreparing: state.isPreparing, needsToken: state.isRefused)
    }

    /// Checks a token with LinkedIn and keeps it if it works. A new one for
    /// the same account goes on where the old one stopped.
    public func connect(token: String, now: Date = Date()) async throws {
        var token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.lowercased().hasPrefix("bearer ") { token = String(token.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        // Anything else can't be sent, and isn't a token.
        guard !token.isEmpty, token.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { throw LinkedInError.tokenRefused }
        let member = try await client(token).member()
        var state = try state() ?? State(connectedAt: now)
        if let member, let old = state.member, member != old { state = State(connectedAt: now) }
        (state.member, state.isRefused, state.checkedAt) = (member ?? state.member, false, nil)
        try secrets.write(Self.secret, Data(token.utf8))
        try save(state)
    }

    /// Forgets the token. It works until it is revoked on LinkedIn.
    public func disconnect(deletingMessages: Bool) throws {
        try secrets.remove(Self.secret)
        try save(nil)
        guard deletingMessages else { return }
        try store.db.transaction {
            try store.history.delete(try store.db.query("SELECT id FROM items WHERE channel = ?", [.text(Channel.linkedin.rawValue)]) { $0.string(0) })
            try store.history.deleteNames(of: .linkedin)
            try store.photos.remove(.linkedin)
            for table in ["connections", "conversations", "messages"] { try store.db.execute("DELETE FROM linkedin_\(table)") }
        }
        try store.forgetProfiles()
    }

    // MARK: Reading

    /// Reads what is new, unless it did so within the hour and nobody asked.
    /// While LinkedIn prepares the first data, it looks every time.
    /// `progress` gets the number of new messages so far. Returns how many
    /// there were.
    @discardableResult
    public func update(now: Date = Date(), isAsked: Bool = false, progress: (@Sendable (Int) -> Void)? = nil) async throws -> Int {
        guard var state = try state() else { return 0 }
        guard !state.isRefused, let token = try secrets.read(Self.secret) else { throw LinkedInError.tokenRefused }
        func isDue(_ last: Date?, _ interval: TimeInterval) -> Bool { last.map { now.timeIntervalSince($0) >= interval || $0 > now } ?? true }
        guard isAsked || state.isPreparing || isDue(state.checkedAt, Self.changesEvery) else { return 0 }
        let client = client(String(decoding: token, as: UTF8.self))
        var added = 0, failure: (any Error)?
        defer { if added > 0 { store.didChange() } }

        /// One part failing doesn't keep the others from being read, unless
        /// they would fail as well.
        func attempt(_ body: () async throws -> Void) async throws {
            do { try await body() } catch let error as LinkedInError {
                switch error {
                // LinkedIn may not know the token's owner yet.
                case .notAllowed where state.member == nil: failure = failure ?? error
                case .tokenRefused, .notAllowed:
                    state.isRefused = true
                    try save(state)
                    throw error
                case .offline: throw error
                case .busy, .failed, .unexpected: failure = failure ?? error
                }
            }
        }
        if state.member == nil { try await attempt { state.member = try await client.member() } }
        if state.name == nil {
            try await attempt {
                let profile = try await client.snapshot(.profile).first
                let name = [profile?["First Name"]?.text, profile?["Last Name"]?.text].compactMap { $0 }.joined(separator: " ")
                if !name.isEmpty { state.name = name }
            }
        }
        if isDue(state.profilesAt, Self.everythingEvery) {
            try await attempt {
                let rows = try await client.snapshot(.connections)
                guard !rows.isEmpty else { return }
                try saveConnections(rows)
                state.profilesAt = now
                try save(state)
            }
        }
        if isDue(state.inboxAt, Self.everythingEvery) {
            try await attempt {
                let rows = try await client.snapshot(.inbox)
                guard !rows.isEmpty else { return }
                try saveInbox(rows, &state, &added, progress)
                state.inboxAt = now
                try save(state)
            }
        }
        try await attempt { try await readChanges(client, &state, &added, now: now, progress) }
        try store.importProfiles(profiles())
        if let failure { throw failure }
        state.checkedAt = now
        try save(state)
        return added
    }

    // MARK: Connections

    private func saveConnections(_ rows: [LinkedInValue]) throws {
        struct Connection { var profile: String, name: String, email: String?, company: String?, position: String? }
        // Some have no address, because they closed their account.
        let found = rows.compactMap { row -> Connection? in
            guard let profile = row["URL"]?.text.flatMap(Reaching.linkedInProfile) else { return nil }
            let name = [row["First Name"]?.text, row["Last Name"]?.text].compactMap { $0 }.joined(separator: " ")
            return Connection(profile: profile, name: name, email: row["Email Address"]?.text, company: row["Company"]?.text, position: row["Position"]?.text)
        }
        // LinkedIn is taking jobs out of its downloads. If they go from here
        // too, the ones already known are better than none.
        let hasJobs = found.contains { $0.company != nil || $0.position != nil }
        try store.db.transaction {
            let old = Dictionary(uniqueKeysWithValues: try store.db.query("SELECT profile, company, position FROM linkedin_connections") {
                ($0.string(0), ($0.optionalString(1), $0.optionalString(2)))
            })
            try store.db.execute("DELETE FROM linkedin_connections")
            for connection in found {
                let job = hasJobs ? (connection.company, connection.position) : old[connection.profile] ?? (nil, nil)
                try store.db.execute("INSERT OR REPLACE INTO linkedin_connections(profile, email, company, position) VALUES(?, ?, ?, ?)",
                                     [.text(connection.profile), SQLValue(connection.email), SQLValue(job.0), SQLValue(job.1)])
            }
            try store.history.saveNames(Dictionary(found.map { (Identity(.linkedin, $0.profile), $0.name) }) { $1 })
        }
        store.didChange()
    }

    private func profiles() throws -> [ImportedProfile] {
        try store.db.query("SELECT profile, email, company, position FROM linkedin_connections ORDER BY profile") {
            ImportedProfile(identity: Identity(.linkedin, $0.string(0)), email: $0.optionalString(1).map { Identity(.email, $0.lowercased()) },
                            organisation: $0.optionalString(2), jobTitle: $0.optionalString(3))
        }
    }

    // MARK: Messages

    /// Who else is in a conversation, by profile.
    private struct Conversation: Equatable {
        var id: String
        var others: [String]
        var title: String?
        var isGroup: Bool { others.count > 1 }
    }

    private func conversation(_ id: String) throws -> Conversation? {
        try store.db.query("SELECT others, title FROM linkedin_conversations WHERE id = ?", [.text(id)]) {
            Conversation(id: id, others: $0.string(0).split(separator: "\n").map(String.init), title: $0.optionalString(1))
        }.first
    }

    private func save(_ conversation: Conversation) throws {
        try store.db.execute("INSERT OR REPLACE INTO linkedin_conversations(id, others, title) VALUES(?, ?, ?)",
                             [.text(conversation.id), .text(conversation.others.joined(separator: "\n")), SQLValue(conversation.title)])
    }

    /// `sentAt` is in seconds, which is all the inbox has. Nil when there is
    /// nobody it was with, or nothing in it.
    private static func item(in conversation: Conversation, isOutgoing: Bool, sender: String?, sentAt: Int, subject: String?, text: String?, hasAttachment: Bool) -> HistoryItem? {
        guard !conversation.others.isEmpty, text != nil || hasAttachment || subject != nil else { return nil }
        let people = conversation.isGroup ? (isOutgoing ? [] : [sender].compactMap { $0 }) : conversation.others
        return HistoryItem(
            id: StableID.make("linkedin", conversation.id, "\(sentAt)", isOutgoing ? "me" : "them"), channel: .linkedin, direction: isOutgoing ? .outgoing : .incoming,
            date: Date(timeIntervalSince1970: Double(sentAt)), participants: people.map { Identity(.linkedin, $0) },
            group: conversation.isGroup ? "linkedin:\(conversation.id)" : nil,
            title: conversation.isGroup ? conversation.title : subject ?? (text == nil ? "Attachment" : nil), text: text)
    }

    /// The same message, if it came from the other source a moment apart.
    private func twin(of item: HistoryItem) throws -> HistoryItem? {
        guard let text = item.text else { return nil }
        return try store.db.query("""
        SELECT id FROM items WHERE channel = 'linkedin' AND at BETWEEN ? AND ? AND direction = ? AND text = ?
        """, [SQLValue(item.date.addingTimeInterval(-Self.sameMoment)), SQLValue(item.date.addingTimeInterval(Self.sameMoment)), .text(item.direction.rawValue), .text(text)]) {
            $0.string(0)
        }.lazy.compactMap { try? store.history.item($0) }.first { $0.group == item.group && (item.group != nil || $0.participants == item.participants) }
    }

    private func saveInbox(_ values: [LinkedInValue], _ state: inout State, _ added: inout Int, _ progress: (@Sendable (Int) -> Void)?) throws {
        let dates = LinkedInRow.dates()
        let rows = values.compactMap { LinkedInRow($0, dates: dates) }
        let connections = Set(try store.db.query("SELECT profile FROM linkedin_connections") { $0.string(0) })
        guard let me = LinkedInRow.own(in: rows, name: state.name, connections: connections) ?? state.me else { return }
        state.me = me

        var names: [Identity: String] = [:], items: [String: HistoryItem] = [:]
        try store.db.transaction {
            for (id, rows) in Dictionary(grouping: rows, by: \.conversation) {
                let others = Set(rows.flatMap { $0.recipients + [$0.sender].compactMap { $0 } }).subtracting([me])
                let conversation = Conversation(id: id, others: others.sorted(), title: rows.lazy.compactMap(\.title).first)
                try save(conversation)
                for row in rows {
                    if let sender = row.sender, sender != me, let name = row.senderName { names[Identity(.linkedin, sender)] = name }
                    let isOutgoing = row.sender == me
                    guard let item = Self.item(in: conversation, isOutgoing: isOutgoing, sender: row.sender, sentAt: row.sentAt, subject: row.subject, text: row.text,
                                               hasAttachment: row.hasAttachment) else { continue }
                    // Two within a second are kept as one.
                    if let other = items[item.id], let text = item.text, let before = other.text {
                        if !before.components(separatedBy: "\n").contains(text), before != text { items[item.id]?.text = [before, text].sorted().joined(separator: "\n") }
                    } else if items[item.id]?.text == nil { items[item.id] = item }
                }
            }
            try store.history.saveNames(names)
        }

        let deleted = Set(try store.db.query("SELECT item FROM linkedin_messages WHERE deleted = 1") { $0.string(0) })
        let exclusions = try store.graph().exclusions
        let all = items.values.filter { !deleted.contains($0.id) && !store.isExcluded($0, by: exclusions) }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        for first in stride(from: 0, to: all.count, by: Self.batchSize) {
            try Task.checkCancellation()
            try store.db.transaction {
                var changed: [HistoryItem] = []
                for item in all[first..<min(first + Self.batchSize, all.count)] {
                    if try store.history.item(item.id) == nil {
                        if try twin(of: item) != nil { continue }
                        added += 1
                    }
                    changed.append(item)
                }
                try store.history.save(changed)
            }
            progress?(added)
        }
    }

    // MARK: Changes

    private func readChanges(_ client: LinkedInClient, _ state: inout State, _ added: inout Int, now: Date, _ progress: (@Sendable (Int) -> Void)?) async throws {
        var start = state.changesFrom ?? Int(now.addingTimeInterval(-LinkedInClient.changesLast).timeIntervalSince1970 * 1000)
        while true {
            try Task.checkCancellation()
            let changes = try await client.changes(since: start)
            let latest = changes.compactMap { $0["processedAt"]?.number }.max().map { Int($0) }
            let isLast = changes.count < LinkedInClient.changesAtOnce
            // The next look starts with the latest of these again. When it
            // gets nothing but the same ones, it has to move past them.
            let next = latest.map { $0 > start || isLast ? max($0, start) : start + 1 } ?? start
            var new = state
            if latest != nil { new.changesFrom = next }
            // The position is saved with the messages, so stopping halfway
            // neither skips nor repeats any.
            let found = changes.compactMap(LinkedInChange.init)
            added += try store.db.transaction {
                let count = try found.reduce(0) { try $0 + save($1) }
                try save(new)
                return count
            }
            try await savePhotos(found, client)
            state = new
            progress?(added)
            if isLast { return }
            start = next
        }
    }

    /// Keeps the pictures of those who a message was with. LinkedIn has them
    /// nowhere else, and their addresses don't last. One that can't be loaded
    /// comes with a later message.
    private func savePhotos(_ changes: [LinkedInChange], _ client: LinkedInClient) async throws {
        guard try store.usesPhotos else { return }
        let people = Dictionary(changes.flatMap { change in (change.others ?? []) + [change.isOutgoing ? nil : change.author].compactMap { $0 } }.compactMap { member in
            member.photo.map { (Identity(.linkedin, member.profile), $0) }
        }) { $1 }
        guard !people.isEmpty else { return }
        let wants = try store.wantsPhoto(), here = Dictionary(uniqueKeysWithValues: try store.photos.all().filter { $0.source == .linkedin }.map { ($0.identity, $0.version) })
        for (identity, picture) in people where wants(identity) && here[identity] != picture.id {
            do {
                let data = try await client.picture(picture.url)
                try store.photos.save(.linkedin, of: identity, version: picture.id) { data }
            } catch is LinkedInError {}
        }
        store.didChange()
    }

    /// Returns how many messages were added.
    private func save(_ change: LinkedInChange) throws -> Int {
        let known = try store.db.query("SELECT item, deleted FROM linkedin_messages WHERE id = ?", [.text(change.message)]) { (item: $0.string(0), isDeleted: $0.bool(1)) }.first
        switch change.kind {
        case .deleted:
            guard let known else { return 0 }
            try store.db.execute("UPDATE linkedin_messages SET deleted = 1 WHERE id = ?", [.text(change.message)])
            try store.history.delete([known.item])
            return 0
        case .edited:
            guard let known, !known.isDeleted, let text = change.text, var item = try store.history.item(known.item), item.text != text else { return 0 }
            item.text = text
            try store.history.save([item])
            store.didChange()
            return 0
        case .created:
            // Without a conversation it comes with the inbox, once a day.
            guard known == nil, let id = change.conversation, let sentAt = change.sentAt, let conversation = try conversation(id) ?? start(id, change.others) else { return 0 }
            try store.history.saveNames(Dictionary(((change.others ?? []) + [change.isOutgoing ? nil : change.author].compactMap { $0 }).compactMap { member in
                member.name.map { (Identity(.linkedin, member.profile), $0) }
            }) { $1 })
            guard let item = Self.item(in: conversation, isOutgoing: change.isOutgoing, sender: change.author?.profile, sentAt: sentAt, subject: nil, text: change.text,
                                       hasAttachment: change.hasAttachment), !store.isExcluded(item, by: try store.graph().exclusions) else { return 0 }
            let same = try store.history.item(item.id) ?? twin(of: item)
            try store.db.execute("INSERT INTO linkedin_messages(id, item) VALUES(?, ?)", [.text(change.message), .text(same?.id ?? item.id)])
            return same == nil ? try store.history.save([item]) : 0
        }
    }

    private func start(_ id: String, _ others: [LinkedInChange.Member]?) throws -> Conversation? {
        guard let others, !others.isEmpty else { return nil }
        let conversation = Conversation(id: id, others: Set(others.map(\.profile)).sorted())
        try save(conversation)
        return conversation
    }
}
