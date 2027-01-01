import Foundation

/// A row in the people list: either a person, or a number nobody has named yet.
public struct PersonSummary: Identifiable, Sendable, Hashable {
    public enum Subject: Hashable, Sendable {
        case person(EntityID)
        case unnamed(Identity)
    }

    public let id: Subject
    public let name: String
    public let initials: String
    /// The groups this person is in.
    public let groups: [String]
    public let lastContact: LastContact?
    public var photo: Photo?
    public var circle: SocialCircle?
    /// How many days may pass without contact.
    public var intervalDays: Int?
    public var isWork = false
    /// Where you know them from: their groups, or where they work.
    public var from: String?

    /// Which of the palette's colours belongs to this person. The same on
    /// every device, because it comes from their identifier.
    public var colour: Int? {
        guard case let .person(id) = id else { return nil }
        return PersonSummary.colour(of: id)
    }

    public static let colourCount = 8
    public static func colour(of person: EntityID) -> Int {
        let hash = person.rawValue.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return Int((hash >> 32) % UInt64(colourCount))
    }
}

public struct SearchResults: Sendable, Equatable {
    public struct Message: Sendable, Identifiable, Equatable {
        public let id: String
        public let person: PersonSummary.Subject?
        public let name: String
        public let detail: String
        public let text: String
        public let date: Date
    }
    public var people: [PersonSummary] = []
    public var notes: [Message] = []
    /// Named after the event, with where it was and who was there.
    public var events: [Message] = []
    public var messages: [Message] = []
    /// False while only the people are known, and the rest is still being looked for.
    public var isComplete = true
    public init() {}
}

/// Everything the two apps read and change, on top of one encrypted database.
public final class PeopleStore: Sendable {
    public let db: Database
    public let entities: EntityStore
    public let history: HistoryStore
    public let photos: PhotoStore
    /// Where the database is.
    private let path: String
    /// Names this installation, for as long as its database is there.
    public let device: String
    private let cache = Cache()

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var graph: PeopleGraph?
        var generation = 0
        var observers: [@Sendable () -> Void] = []
    }

    /// Opens or creates the database. `key` must be 32 random bytes that stay
    /// on this device; nil is only for tests.
    public init(path: String, key: Data?) throws {
        self.path = path
        db = try Database(path: path, key: key)
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS signals(item TEXT PRIMARY KEY, signal BLOB NOT NULL);
        """)
        let device: String
        if let known = try db.query("SELECT value FROM settings WHERE key = 'device'", [], { $0.data(0) }).first.flatMap({ String(data: $0, encoding: .utf8) }) {
            device = known
        } else {
            device = UUID().uuidString.lowercased()
            try db.execute("INSERT INTO settings(key, value) VALUES('device', ?)", [.blob(Data(device.utf8))])
        }
        let history = try HistoryStore(db: db)
        self.history = history
        photos = try PhotoStore(db: db)
        self.device = device
        entities = try EntityStore(db: db) { id, record in
            try history.setAnswer(record.map { EventAnswer($0).changes }, for: id.name)
        }
        // What was read out of a message goes when the message does.
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS topics(id TEXT PRIMARY KEY, since REAL NOT NULL, until REAL NOT NULL, count INTEGER NOT NULL, text TEXT NOT NULL);
        CREATE TRIGGER IF NOT EXISTS items_forget AFTER DELETE ON items BEGIN
            DELETE FROM signals WHERE item = old.id;
            DELETE FROM topics WHERE since <= old.at AND until > old.at;
        END;
        """)
    }

    /// The database, with what SQLite keeps next to it.
    var files: [URL] { ["", "-wal", "-shm"].map { URL(filePath: path + $0) } }

    /// The copies from before SyncKit, and of what SyncKit couldn't read
    /// (``PeopleSync/setCopyAside(_:folder:now:)``). They stay next to the
    /// database.
    var olderCopies: [URL] {
        let folder = URL(filePath: path).deletingLastPathComponent()
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("before-synckit") || $0.lastPathComponent.hasPrefix("sync-unreadable-") }
    }

    /// Has everything handed over to SyncKit again, whose copy is gone.
    func prepareNewCopy() throws {
        try change {
            // Before the records lose what SyncKit called them.
            try photos.pickAgain(entities.records(.person))
            try entities.makeAllAgain()
            try dropUnusedPhotos()
            try history.forgetPacks()
            try photos.forgetEntities()
            try setSetting("sync.codeChanged", to: nil as Date?)
        }
    }

    public func setting<T: Decodable>(_ key: String, as type: T.Type = T.self) throws -> T? {
        try db.query("SELECT value FROM settings WHERE key = ?", [.text(key)]) { try Wire.decode([T].self, from: $0.data(0)).first }.first ?? nil
    }

    public func setSetting(_ key: String, to value: (some Encodable)?) throws {
        if let value {
            try db.execute("INSERT INTO settings(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [.text(key), .blob(try Wire.encode([value]))])
        } else {
            try db.execute("DELETE FROM settings WHERE key = ?", [.text(key)])
        }
    }

    // MARK: Changes

    /// Calls `observer` after anything changes, on whichever thread changed it.
    public func observe(_ observer: @escaping @Sendable () -> Void) {
        cache.lock.withLock { cache.observers.append(observer) }
    }

    /// Drops what was worked out from the old data and tells the observers.
    public func didChange() {
        let observers = cache.lock.withLock {
            cache.graph = nil
            cache.generation += 1
            return cache.observers
        }
        for observer in observers { observer() }
    }

    @discardableResult
    func change<T>(_ body: () throws -> T) throws -> T {
        let result = try db.transaction(body)
        didChange()
        return result
    }

    // MARK: Reading

    /// Whether nothing was added or imported yet.
    public var isEmpty: Bool {
        get throws {
            let graph = try self.graph()
            return try graph.people.isEmpty && graph.notes.isEmpty && history.count == 0
        }
    }

    public func graph() throws -> PeopleGraph {
        let (known, generation) = cache.lock.withLock { (cache.graph, cache.generation) }
        if let known { return known }
        let records = try entities.records(.person, .link, .note, .reminder, .relationship, .dismissal, .distinct, .exclusion, .outreach, .event)
        let graph = try PeopleGraph(records: records, names: history.names(), photos: usesPhotos ? photos.picked(of: records) + photos.portraits() + photos.all() : [], picked: photos.waitingPeople())
        // A change may have landed while this was being built.
        cache.lock.withLock { if cache.generation == generation { cache.graph = graph } }
        return graph
    }

    public func people(now: Date = Date()) throws -> [PersonSummary] {
        let graph = try graph()
        let contacts = lastContacts(graph, latest: try history.latestDirect(until: now), phrases: Phrases(now: now))
        return Self.sorted(graph.people.values.map { summary($0, contact: contacts[$0.id], graph) })
    }

    /// How to reach everyone, one way per app.
    public func ways(now: Date = Date()) throws -> [EntityID: [Reaching.Option]] {
        let used = try history.lastUsed(until: now)
        return try graph().people.mapValues { Reaching.ways(for: $0, used: used) }
    }

    /// Numbers and accounts you were in touch with that belong to nobody yet.
    public func unnamed(now: Date = Date()) throws -> [PersonSummary] {
        let graph = try graph()
        let phrases = Phrases(now: now)
        let isKnowable = try knowable(graph), guests = try recentGuests(now: now)
        let latest = try history.latestDirect(until: now)
        // What was taken off someone is here even without any history, or
        // nobody could link it again.
        return Self.sorted(Set(latest.keys).union(graph.unlinked.keys).compactMap { identity in
            guard graph.owner(of: identity) == nil, !graph.exclusions.contains(identity.key), graph.dismissals[Self.ignored(identity)] == nil else { return nil }
            let item = latest[identity]
            guard graph.unlinked[identity] != nil || guests.contains(identity) || item.map({ isKnowable(identity, $0.channel) }) ?? false else { return nil }
            return PersonSummary(id: .unnamed(identity), name: graph.name(of: identity), initials: "?", groups: [],
                                 lastContact: item.map { LastContact(date: $0.date, headline: phrases.headline($0), channel: $0.channel) }, photo: graph.photo(of: identity))
        })
    }

    /// Tells whether someone without a name is worth showing. Companies that
    /// text without a number, short codes and people who were only ever invited
    /// to the same meeting would swamp the lists. So would every shop that ever
    /// sent an email, and every recruiter on LinkedIn. What was taken off
    /// someone stays in sight.
    func knowable(_ graph: PeopleGraph) throws -> (Identity, Channel) -> Bool {
        let answered = try history.answered()
        return { identity, channel in
            if graph.unlinked[identity] != nil { return channel != .meeting && !graph.exclusions.contains(identity.key) }
            return identity.kind != .sender && (identity.kind != .phone || identity.value.hasPrefix("+")) && channel != .meeting
                && (![.email, .linkedin].contains(channel) || answered.contains(identity)) && !graph.exclusions.contains(identity.key)
        }
    }

    private static func sorted(_ people: [PersonSummary]) -> [PersonSummary] {
        people.sorted {
            let (a, b) = ($0.lastContact?.date ?? .distantPast, $1.lastContact?.date ?? .distantPast)
            return a == b ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending : a > b
        }
    }

    private func summary(_ person: Person, contact: LastContact?, _ graph: PeopleGraph) -> PersonSummary {
        PersonSummary(id: .person(person.id), name: person.name, initials: person.initials, groups: person.tags, lastContact: contact, photo: person.photo,
                      circle: person.circle, intervalDays: person.intervalDays, isWork: person.isWork, from: person.from)
    }

    func lastContacts(_ graph: PeopleGraph, latest: [Identity: HistoryItem], phrases: Phrases) -> [EntityID: LastContact] {
        graph.people.mapValues { person -> LastContact? in
            var options = person.traces.compactMap { latest[$0] }.filter { $0.date <= phrases.now }.map {
                LastContact(date: $0.date, headline: phrases.headline($0), channel: $0.channel)
            }
            options += (graph.notes[person.id] ?? []).compactMap { note in
                note.isContact(with: person.id) ? note.channel.map { LastContact(date: note.date, headline: note.text.isEmpty ? $0.name : note.plain, channel: $0) } : nil
            }
            options += (graph.outreach[person.id] ?? []).map { LastContact(date: $0.date, headline: Self.headline($0), channel: $0.channel) }
            return options.filter { $0.date <= phrases.now }.max { $0.date < $1.date }
        }.compactMapValues { $0 }
    }

    public func lastContact(_ person: EntityID, now: Date = Date()) throws -> LastContact? {
        let graph = try graph()
        guard let person = graph.person(person) else { return nil }
        let latest = try history.items(with: person.traces, directOnly: true, before: now, limit: 1).first
        let known = latest.map { item in Dictionary(uniqueKeysWithValues: person.traces.prefix(1).map { ($0, item) }) } ?? [:]
        return lastContacts(graph, latest: known, phrases: Phrases(now: now))[person.id]
    }

    static func headline(_ outreach: Outreach) -> String {
        switch outreach.channel {
        case .phone, .facetime, .facetimeAudio, .signalCall: "Call made"
        default: "Message sent"
        }
    }

    public func digest(now: Date = Date(), calendar: Calendar = .current) throws -> Digest { try nudgeEngine(graph(), now: now, calendar: calendar).digest() }

    /// The nudges for one person, and when keep in touch runs out for them.
    public func nudges(_ person: EntityID, now: Date = Date(), calendar: Calendar = .current) throws -> (current: [Nudge], due: Date?) {
        let graph = try graph()
        guard let person = graph.person(person) else { return ([], nil) }
        let engine = try nudgeEngine(graph, now: now, calendar: calendar)
        return (engine.nudges(for: person).filter { graph.dismissals[$0.id].map { $0 <= now } ?? true }.sorted { $0.kind < $1.kind }, engine.dueDate(person))
    }

    /// With `morning`, nothing that happened since then counts, except that
    /// what the history has got meanwhile is there.
    func nudgeEngine(_ graph: PeopleGraph, now: Date, calendar: Calendar, asOf morning: Date? = nil) throws -> NudgeEngine {
        let phrases = Phrases(now: now, calendar: calendar)
        // A moment before midnight, because midnight is today.
        let end = morning?.addingTimeInterval(-0.001) ?? now
        let latest = try history.latestDirect(until: end)
        var readable: [EntityID: [(HistoryItem, MessageSignal)]] = [:]
        for person in graph.people.values where person.readsMessages {
            readable[person.id] = try readableItems(person, now: end).compactMap { item in try storedSignal(item.id).map { (item, $0) } }
        }
        var meetings: [EntityID: HistoryItem] = [:]
        let since = now.addingTimeInterval(-Double(NudgeEngine.planDays) * 86400)
        for item in try recentMeetings(since: since, until: now) {
            for person in graph.contacts(in: item) where meetings[person] == nil { meetings[person] = item }
        }
        return NudgeEngine(graph: graph, phrases: phrases, lastContact: lastContacts(graph, latest: latest, phrases: Phrases(now: end, calendar: calendar)),
                           readable: readable, recentMeetings: meetings, morning: morning)
    }

    private func recentMeetings(since: Date, until: Date) throws -> [HistoryItem] {
        try db.query("SELECT \(HistoryStore.columns) FROM items WHERE at >= ? AND at <= ? AND channel = 'meeting' ORDER BY at DESC", [SQLValue(since), SQLValue(until)]) {
            HistoryStore.item($0)
        }
    }

    private func readableItems(_ person: Person, now: Date) throws -> [HistoryItem] {
        try history.items(with: person.identities, directOnly: true, before: now, since: now.addingTimeInterval(-Double(NudgeEngine.planDays) * 86400), limit: 40)
            .filter { [.message, .signal, .linkedin].contains($0.channel) && $0.text != nil }
    }

    private func storedSignal(_ item: String) throws -> MessageSignal? {
        try db.query("SELECT signal FROM signals WHERE item = ?", [.text(item)]) { try Wire.decode(MessageSignal.self, from: $0.data(0)) }.first
    }

    public func saveSignal(_ signal: MessageSignal, for item: String) throws {
        try db.execute("INSERT OR REPLACE INTO signals(item, signal) VALUES(?, ?)", [.text(item), .blob(try Wire.encode(signal))])
    }

    private static let contextMessages = 3

    /// Judges every recent message that hasn't been yet, newest first, for the
    /// people this was turned on for. Results stay on this device.
    /// `progress` gets how many messages are left.
    public func readSignals(with reader: some SignalReader, now: Date = Date(), progress: (@Sendable (Int) -> Void)? = nil) async throws {
        var waiting: [(person: Person, items: [HistoryItem], index: Int)] = []
        for person in try graph().people.values where person.readsMessages {
            let items = try readableItems(person, now: now)
            for index in items.indices where try storedSignal(items[index].id) == nil { waiting.append((person, items, index)) }
        }
        waiting.sort { $0.items[$0.index].date > $1.items[$1.index].date }
        for (done, next) in waiting.enumerated() {
            try Task.checkCancellation()
            progress?(waiting.count - done)
            let context = next.items[next.index...].prefix(Self.contextMessages + 1).reversed().map { item in
                ConversationMessage(id: item.id, text: item.text ?? "", isOutgoing: item.direction == .outgoing, sender: nil, channel: item.channel, date: item.date)
            }
            guard let signal = await reader.read(context, with: next.person.firstName),
                  // It may have been deleted, or turned off, in the meantime.
                  try history.contains(next.items[next.index].id), try graph().person(next.person.id)?.readsMessages == true else { continue }
            try saveSignal(signal, for: next.items[next.index].id)
            if signal.asksForAnswer || signal.plan != nil { didChange() }
        }
        progress?(0)
    }

    public func reviewItems() throws -> [ReviewItem] {
        let graph = try graph()
        var result: [ReviewItem] = []
        for link in try entities.records(.link) {
            guard let versions = link.conflicts[Field.person] else { continue }
            var seen: Set<EntityID> = []
            let choices = versions.compactMap { version -> ReviewItem.Choice? in
                guard let person = graph.person(version.value.string.map(EntityID.init(rawValue:))), seen.insert(person.id).inserted else { return nil }
                return .init(person: person, device: version.device, changedAt: version.changedAt)
            }
            // Merging the two people settles the question as well.
            if choices.count > 1 { result.append(.identity(Identity(key: link.id.name), choices: choices)) }
        }
        for record in try entities.records(.person, .note, .reminder, .relationship) {
            guard let dispute = record.dispute else { continue }
            let person = record.id.kind == .person ? graph.resolve(record.id) : graph.resolve(record[entity: Field.person])
            let name = graph.person(person)?.firstName ?? "someone"
            let title = switch record.id.kind {
            case .note: "Keep this note about \(name)?"
            case .reminder: "Keep this reminder about \(name)?"
            case .relationship: "Keep this connection to \(name)?"
            default: "Keep \(graph.person(person)?.name ?? "this person")?"
            }
            let preview = record[string: Field.text] ?? record[string: Field.title] ?? record[string: Field.type] ?? graph.person(person)?.name ?? ""
            result.append(.deletion(record.id, title: title, preview: preview, dispute: dispute, person: person))
        }
        let unlinked = try history.names().filter { graph.owner(of: $0.key) == nil }
        return result + Matching.candidates(in: graph, unlinked: unlinked)
    }

    /// Who matches, and the notes, events and messages that do.
    public func search(_ text: String, now: Date = Date()) throws -> SearchResults {
        var results = try searchContents(text, now: now)
        results.people = try graph().summaries(matching: text, among: people(now: now) + unnamed(now: now))
        return results
    }

    /// The notes, events and messages that match, without the people. They take
    /// longer to find than people, for whom `PeopleGraph.summaries(matching:among:)`
    /// needs no database.
    public func searchContents(_ text: String, now: Date = Date()) throws -> SearchResults {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SearchResults() }
        let graph = try graph()
        let phrases = Phrases(now: now)
        var results = SearchResults()
        results.notes = graph.allNotes.filter { PeopleGraph.contains(query, in: $0.plain) }.map {
            .init(id: $0.id.rawValue, person: .person($0.person), name: graph.names(of: $0), detail: "Note, \(phrases.short($0.date))", text: $0.plain, date: $0.date)
        }
        let hits = try history.search(query)
        results.events = hits.filter { $0.item.channel == .meeting }.map { hit in
            let people = graph.people(at: hit.item).compactMap(graph.person)
            let unknown = graph.guests(of: hit.item).all.filter { graph.owner(of: $0) == nil }.map { graph.givenName(of: $0) ?? graph.name(of: $0) }
            return .init(id: hit.id, person: (people.first?.id).map(PersonSummary.Subject.person), name: hit.item.title ?? "Event", detail: phrases.short(hit.item.date),
                         text: ([hit.item.text].compactMap { $0 } + people.map(\.name) + unknown).joined(separator: ", "), date: hit.item.date)
        }
        results.messages = hits.filter { $0.item.channel != .meeting }.map { hit in
            let subject = graph.guests(of: hit.item).all.first.map { identity in graph.owner(of: identity).map(PersonSummary.Subject.person) ?? .unnamed(identity) }
            let name: String = switch subject {
            case let .person(id): graph.person(id)?.name ?? ""
            case let .unnamed(identity): graph.name(of: identity)
            case nil: hit.item.title ?? "Group"
            }
            let source = hit.item.channel == .message ? "Text" : hit.item.channel.name
            return .init(id: hit.id, person: subject, name: hit.item.direction == .outgoing ? "You to \(name)" : name,
                         detail: "\(source), \(phrases.short(hit.item.date))", text: (hit.item.channel == .email ? hit.item.subjectAndText : hit.item.text ?? hit.item.title) ?? "", date: hit.item.date)
        }
        return results
    }

    // MARK: People

    @discardableResult
    public func addPerson(named name: String, identities: [Identity] = []) throws -> EntityID {
        try change {
            let id = EntityID.new(.person)
            try entities.edit(id) { $0.set(Field.name, name) }
            for identity in identities { try entities.edit(identity.linkID) { $0.set(Field.person, id) } }
            return id
        }
    }

    public func edit(_ id: EntityID, _ body: (EntityStore.Draft) throws -> Void) throws {
        try change { _ = try entities.edit(id, body) }
    }

    /// Moves history to an identity that turned out to be the same one, and
    /// links it to the same person unless it already has one or was taken off
    /// them.
    public func replace(_ old: Identity, with new: Identity) throws {
        let graph = try graph()
        try change {
            try history.replace(old, with: new)
            guard graph.owner(of: new) == nil else { return }
            if let owner = graph.person(graph.owner(of: old)), !graph.isUnlinked(new, from: owner) { _ = try entities.edit(new.linkID) { $0.set(Field.person, owner.id) } }
            // The old one is nobody's any more, so the new one says who it isn't.
            if let others = graph.unlinked[old] {
                _ = try entities.edit(new.linkID) { draft in for other in others.sorted() { draft.set(Field.isNot(other), true) } }
                try entities.delete(old.linkID)
            }
        }
    }

    /// Joins two people. Nothing is deleted, so `separate` undoes it.
    public func merge(_ other: EntityID, into person: EntityID) throws {
        guard other != person, let graph = try? graph(), let target = graph.resolve(person), let source = graph.resolve(other), source != target else { return }
        try change { _ = try entities.edit(source) { $0.set(Field.mergedInto, target) } }
    }

    public func separate(_ member: EntityID) throws {
        try change { _ = try entities.edit(member) { $0.set(Field.mergedInto, to: nil) } }
    }

    public func markDistinct(_ a: EntityID, _ b: EntityID) throws {
        let pair = [a, b].sorted()
        try change {
            _ = try entities.edit(Self.distinctID(a, b)) {
                $0.set(Field.person, pair[0])
                $0.set(Field.other, pair[1])
            }
        }
    }

    public func unmarkDistinct(_ a: EntityID, _ b: EntityID) throws { try delete(Self.distinctID(a, b)) }

    private static func distinctID(_ a: EntityID, _ b: EntityID) -> EntityID {
        EntityID(.distinct, [a, b].sorted().map(\.name).joined(separator: "+"))
    }

    /// Swaps in the other value of a field that two devices changed at once.
    public func use(_ version: FieldVersion, for field: String, of person: EntityID) throws {
        try change {
            for member in try graph().person(person)?.members ?? [person] where try entities.record(member)?.conflicts[field] != nil {
                if field == Field.photo { try photos.unpick(member) }
                try entities.edit(member) { draft in draft.set(field, to: version.value) }
            }
        }
    }

    // MARK: Notes, reminders and nudges

    /// `channel` records contact that no source sees, such as a coffee. Without
    /// one, the note is in the history but doesn't count as contact. `others`
    /// are the other people it is about, and whether they were there too.
    @discardableResult
    public func addNote(_ text: String, about person: EntityID, also others: [EntityID: Bool] = [:], on date: Date = Date(), channel: Channel? = nil) throws -> EntityID {
        try change {
            let id = EntityID.new(.note)
            try entities.edit(id) {
                $0.set(Field.person, person)
                $0.setText(Field.text, text)
                $0.set(Field.createdAt, Date())
                $0.set(Field.date, date)
                $0.set(Field.channel, channel?.rawValue)
                for (other, isThere) in others where other != person { $0.set(Field.also(other), isThere) }
            }
            return id
        }
    }

    public func setNote(_ id: EntityID, text: String) throws {
        try change { _ = try entities.edit(id) { $0.setText(Field.text, text) } }
    }

    /// Changes what differs from `note`, which is how it was when editing
    /// started. What another device changed since then stays.
    /// `people` are everyone it is about now, whoever comes first in front, and
    /// whether they were there.
    public func setNote(_ note: Note, text: String, on date: Date, channel: Channel?, people: [(id: EntityID, isThere: Bool)]? = nil) throws {
        let graph = try graph()
        try change {
            _ = try entities.edit(note.id) {
                if text != note.text { $0.setText(Field.text, EntityDocument.merge(text, into: $0[Field.text]?.string ?? "", from: note.text)) }
                if date != note.date { $0.set(Field.date, date) }
                if channel != note.channel { $0.set(Field.channel, channel?.rawValue) }
                if let people, let first = people.first { Self.setPeople(first.id, Dictionary(people.dropFirst().map { ($0.id, $0.isThere) }, uniquingKeysWith: { $0 || $1 }), in: $0, graph) }
            }
        }
    }

    /// Changes who a note is about, and only the fields of those who differ.
    static func setPeople(_ first: EntityID, _ others: [EntityID: Bool], in draft: EntityStore.Draft, _ graph: PeopleGraph) {
        if graph.resolve(draft[Field.person]?.string.map(EntityID.init(rawValue:))) != first { draft.set(Field.person, first) }
        let known = draft.record.others(graph.resolve)
        // Someone who was merged since can have several fields.
        for field in draft.record.fields.keys.sorted() {
            guard let other = graph.resolve(Field.person(ofAlso: field)) else { continue }
            if other == first || others[other] != known[other] { draft.set(field, to: nil) }
        }
        for (other, isThere) in others where other != first && known[other] != isThere { draft.set(Field.also(other), isThere) }
    }

    /// Changes what is always good to know about someone, from how it was when
    /// editing started. What another device changed since then stays.
    public func setGoodToKnow(_ text: String, from before: String, of person: EntityID) throws {
        guard text != before, let person = try graph().person(person) else { return }
        try change {
            // A merged person shows everyone's, so it's all in one place now.
            for member in person.members.dropFirst() { try entities.edit(member) { if $0[Field.goodToKnow] != nil { $0.set(Field.goodToKnow, to: nil) } } }
            let isOne = person.members.count == 1
            try entities.edit(person.id) { $0.setText(Field.goodToKnow, isOne ? EntityDocument.merge(text, into: $0[Field.goodToKnow]?.string ?? "", from: before) : text) }
        }
    }

    public func delete(_ id: EntityID) throws { try change { try entities.delete(id) } }
    public func keep(_ id: EntityID) throws { try change { try entities.keep(id) } }
    /// Brings back what was deleted.
    public func restore(_ record: EntityRecord) throws { try change { _ = try entities.restore(record) } }

    @discardableResult
    public func addReminder(_ title: String, about person: EntityID, on date: Date, source: String? = nil, at now: Date = Date()) throws -> EntityID {
        try change {
            let id = EntityID.new(.reminder)
            try entities.edit(id) {
                $0.set(Field.person, person)
                $0.set(Field.title, title)
                $0.set(Field.date, date)
                $0.set(Field.source, source)
                $0.set(Field.createdAt, now)
            }
            return id
        }
    }

    /// Reminds of someone on a day. Without a title, it is about talking to
    /// them, and done as soon as you did.
    @discardableResult
    public func remind(of person: EntityID, _ title: String = "", on day: Date, calendar: Calendar = .current, at now: Date = Date()) throws -> EntityID {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines), day = calendar.startOfDay(for: day)
        guard title.isEmpty else { return try addReminder(title, about: person, on: day, at: now) }
        let untitled = Reminder.untitled(about: try graph().person(person))
        return try addReminder(untitled.title, about: person, on: day, source: untitled.source, at: now)
    }

    /// Changes what differs from `reminder`, which is how it was when editing
    /// started. What another device changed since then stays.
    public func setReminder(_ reminder: Reminder, _ title: String, on day: Date, calendar: Calendar = .current) throws {
        let graph = try graph(), title = title.trimmingCharacters(in: .whitespacesAndNewlines), day = calendar.startOfDay(for: day)
        // The day that it was put off to shows as its own.
        let isMoved = day != calendar.startOfDay(for: graph.day(of: reminder))
        try change {
            _ = try entities.edit(reminder.id) {
                if title.isEmpty {
                    if reminder.source == nil {
                        let untitled = Reminder.untitled(about: graph.person(reminder.person))
                        $0.set(Field.title, untitled.title)
                        $0.set(Field.source, untitled.source)
                    }
                } else if title != reminder.title {
                    $0.set(Field.title, title)
                    // Having talked may not settle this any more.
                    if reminder.source == Reminder.talk { $0.set(Field.source, nil as String?) }
                }
                if isMoved { $0.set(Field.date, day) }
            }
            // It was put off from the old day.
            let nudge = NudgeEngine.id(of: reminder)
            if isMoved, graph.dismissals[nudge] != nil { try entities.delete(EntityID(.dismissal, nudge)) }
        }
    }

    public func finish(_ reminder: EntityID, at date: Date? = Date()) throws {
        try change { _ = try entities.edit(reminder) { $0.set(Field.doneAt, date) } }
    }

    /// Hides a nudge until a date, or for good. The next one of its kind still
    /// appears, because it will have a different identifier.
    public func dismiss(_ nudge: Nudge, until date: Date? = nil, at now: Date = Date()) throws {
        try change {
            _ = try entities.edit(EntityID(.dismissal, nudge.id)) {
                if let before = $0.record[date: Field.until], before <= now { $0.set(Field.cameBack, before) }
                $0.set(Field.until, date ?? .distantFuture)
                $0.set(Field.createdAt, now)
            }
        }
    }

    /// Hides a nudge until a day, and brings whoever it is about back on it. A
    /// birthday is over by then, or a message too old, so those get a reminder.
    public func putOff(_ nudge: Nudge, until day: Date, at now: Date = Date(), calendar: Calendar = .current) throws {
        let day = calendar.startOfDay(for: day)
        try change {
            try dismiss(nudge, until: day, at: now)
            guard !nudge.lasts(until: day, calendar: calendar) else { return }
            let reminder = switch nudge.kind {
            // The title says when it was.
            case .birthday, .remembrance: try remind(of: nudge.person, on: day, calendar: calendar, at: now)
            default: try addReminder(nudge.title, about: nudge.person, on: day, source: nudge.item, at: now)
            }
            _ = try entities.edit(EntityID(.dismissal, nudge.id)) { $0.set(Field.reminder, reminder) }
        }
    }

    /// Shows a nudge again that was put off or dismissed.
    public func undismiss(_ nudge: Nudge) throws {
        let id = EntityID(.dismissal, nudge.id)
        try change {
            guard let record = try entities.record(id) else { return }
            if let reminder = record[entity: Field.reminder] { try entities.delete(reminder) }
            // It had come back from an earlier day, and still has.
            guard let before = record[date: Field.cameBack] else { return try entities.delete(id) }
            _ = try entities.edit(id) {
                $0.set(Field.until, before)
                for field in [Field.cameBack, Field.reminder] { $0.set(field, to: nil) }
            }
        }
    }

    public func dismissName(_ identity: Identity) throws {
        try change { _ = try entities.edit(EntityID(.dismissal, "name:\(identity.key)")) { $0.set(Field.until, .distantFuture as Date) } }
    }

    public func undismissName(_ identity: Identity) throws { try delete(EntityID(.dismissal, "name:\(identity.key)")) }

    static func ignored(_ identity: Identity) -> String { "unnamed:\(identity.key)" }

    /// Stops asking whose number this is.
    public func ignore(_ identity: Identity) throws {
        try change { _ = try entities.edit(EntityID(.dismissal, Self.ignored(identity))) { $0.set(Field.until, .distantFuture as Date) } }
    }

    public func unignore(_ identity: Identity) throws { try delete(EntityID(.dismissal, Self.ignored(identity))) }

    /// Notes that the person sent something or called, which clears nudges.
    @discardableResult
    public func recordOutreach(to person: EntityID, by channel: Channel, at date: Date = Date()) throws -> EntityID {
        try change {
            let id = EntityID.new(.outreach)
            try entities.edit(id) {
                $0.set(Field.person, person)
                $0.set(Field.channel, channel.rawValue)
                $0.set(Field.date, date)
            }
            return id
        }
    }

    // MARK: Leaving things out

    /// Stops keeping messages with an identity and erases the ones kept so far.
    public func exclude(_ identity: Identity) throws {
        try change {
            _ = try entities.edit(EntityID(.exclusion, identity.key)) { $0.set(Field.createdAt, Date()) }
            try history.deleteAll(with: identity)
        }
    }

    public func include(_ identity: Identity) throws { try delete(EntityID(.exclusion, identity.key)) }

    /// Deletes history that another device excluded.
    func applyExclusions() throws {
        for exclusion in try graph().exclusions {
            if exclusion.hasPrefix("group:") {
                try history.deleteAll(inGroup: String(exclusion.dropFirst(6)))
            } else {
                try history.deleteAll(with: Identity(key: exclusion))
            }
        }
    }

    public func isExcluded(_ item: HistoryItem, by exclusions: Set<String>) -> Bool {
        if let group = item.group { return exclusions.contains("group:\(group)") }
        return item.participants.contains { exclusions.contains($0.key) }
    }
}
