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
    public init() {}
}

/// Everything the two apps read and change, on top of one encrypted database.
public final class PeopleStore: Sendable {
    public let db: Database
    public let entities: EntityStore
    public let history: HistoryStore
    public let photos: PhotoStore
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

    /// Has everything handed over to SyncKit again, whose copy is gone.
    func prepareNewCopy() throws {
        try change {
            try entities.makeAllAgain()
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

    public func graph() throws -> PeopleGraph {
        let (known, generation) = cache.lock.withLock { (cache.graph, cache.generation) }
        if let known { return known }
        let graph = try PeopleGraph(records: entities.records(.person, .link, .note, .reminder, .relationship, .dismissal, .distinct, .exclusion, .outreach, .event), names: history.names(), photos: usesPhotos ? photos.all() : [])
        // A change may have landed while this was being built.
        cache.lock.withLock { if cache.generation == generation { cache.graph = graph } }
        return graph
    }

    public func people(now: Date = Date()) throws -> [PersonSummary] {
        let graph = try graph()
        let contacts = lastContacts(graph, latest: try history.latestDirect(until: now), phrases: Phrases(now: now))
        return Self.sorted(graph.people.values.map { summary($0, contact: contacts[$0.id]) })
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

    private func summary(_ person: Person, contact: LastContact?) -> PersonSummary {
        PersonSummary(id: .person(person.id), name: person.name, initials: person.initials, groups: person.tags, lastContact: contact, photo: person.photo)
    }

    func lastContacts(_ graph: PeopleGraph, latest: [Identity: HistoryItem], phrases: Phrases) -> [EntityID: LastContact] {
        graph.people.mapValues { person -> LastContact? in
            var options = person.traces.compactMap { latest[$0] }.filter { $0.date <= phrases.now }.map {
                LastContact(date: $0.date, headline: phrases.headline($0), channel: $0.channel)
            }
            options += (graph.notes[person.id] ?? []).compactMap { note in
                note.channel.map { LastContact(date: note.date, headline: note.text.isEmpty ? $0.name : note.text, channel: $0) }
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

    public func digest(now: Date = Date(), calendar: Calendar = .current) throws -> Digest { try nudgeEngine(now: now, calendar: calendar).digest() }

    /// The nudges for one person, and when keep in touch runs out for them.
    public func nudges(_ person: EntityID, now: Date = Date(), calendar: Calendar = .current) throws -> (current: [Nudge], due: Date?) {
        let graph = try graph()
        guard let person = graph.person(person) else { return ([], nil) }
        let engine = try nudgeEngine(now: now, calendar: calendar)
        return (engine.nudges(for: person).filter { graph.dismissals[$0.id].map { $0 <= now } ?? true }.sorted { $0.kind < $1.kind }, engine.dueDate(person))
    }

    private func nudgeEngine(now: Date, calendar: Calendar) throws -> NudgeEngine {
        let graph = try graph()
        let phrases = Phrases(now: now, calendar: calendar)
        let latest = try history.latestDirect(until: now)
        var readable: [EntityID: [(HistoryItem, MessageSignal)]] = [:]
        for person in graph.people.values where person.readsMessages {
            readable[person.id] = try readableItems(person, now: now).compactMap { item in try storedSignal(item.id).map { (item, $0) } }
        }
        var meetings: [EntityID: HistoryItem] = [:]
        let since = now.addingTimeInterval(-Double(NudgeEngine.planDays) * 86400)
        for item in try recentMeetings(since: since, until: now) {
            for person in graph.contacts(in: item) where meetings[person] == nil { meetings[person] = item }
        }
        return NudgeEngine(graph: graph, phrases: phrases, lastContact: lastContacts(graph, latest: latest, phrases: phrases), readable: readable, recentMeetings: meetings)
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

    public func search(_ text: String, now: Date = Date()) throws -> SearchResults {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SearchResults() }
        let graph = try graph()
        let phrases = Phrases(now: now)
        var results = SearchResults()
        func matches(_ text: String?) -> Bool { text?.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        let digits = query.filter(\.isNumber)
        results.people = try (people(now: now) + unnamed(now: now)).filter { summary in
            guard case let .person(id) = summary.id, let person = graph.person(id) else { return matches(summary.name) }
            return [person.name, person.organisation, person.jobTitle, person.address, person.howMet].contains(where: matches)
                || person.tags.contains(where: matches)
                || person.identities.contains { matches($0.value) || (digits.count >= 4 && $0.value.contains(digits)) }
        }
        results.notes = graph.notes.values.joined().filter { matches($0.text) }.sorted { $0.date > $1.date }.map {
            .init(id: $0.id.rawValue, person: .person($0.person), name: graph.person($0.person)?.name ?? "", detail: "Note, \(phrases.short($0.date))", text: $0.text, date: $0.date)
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
                         detail: "\(source), \(phrases.short(hit.item.date))", text: hit.item.text ?? hit.item.title ?? "", date: hit.item.date)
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

    public func link(_ identity: Identity, to person: EntityID?) throws {
        let members = try graph().person(person)?.members ?? []
        try change {
            _ = try entities.edit(identity.linkID) { draft in
                draft.set(Field.person, person?.rawValue ?? "")
                // It was unlinked from them before, and is theirs after all.
                for member in members { draft.set(Field.isNot(member), to: nil) }
            }
        }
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
                try entities.edit(member) { draft in draft.set(field, to: version.value) }
            }
        }
    }

    // MARK: Notes, reminders and nudges

    /// `channel` records contact that no source sees, such as a coffee. Without
    /// one, the note is in the history but doesn't count as contact.
    @discardableResult
    public func addNote(_ text: String, about person: EntityID, on date: Date = Date(), channel: Channel? = nil) throws -> EntityID {
        try change {
            let id = EntityID.new(.note)
            try entities.edit(id) {
                $0.set(Field.person, person)
                $0.setText(Field.text, text)
                $0.set(Field.createdAt, Date())
                $0.set(Field.date, date)
                $0.set(Field.channel, channel?.rawValue)
            }
            return id
        }
    }

    public func setNote(_ id: EntityID, text: String) throws {
        try change { _ = try entities.edit(id) { $0.setText(Field.text, text) } }
    }

    /// Changes what differs from `note`, which is how it was when editing
    /// started. What another device changed since then stays.
    public func setNote(_ note: Note, text: String, on date: Date, channel: Channel?) throws {
        try change {
            _ = try entities.edit(note.id) {
                if text != note.text { $0.setText(Field.text, EntityDocument.merge(text, into: $0[Field.text]?.string ?? "", from: note.text)) }
                if date != note.date { $0.set(Field.date, date) }
                if channel != note.channel { $0.set(Field.channel, channel?.rawValue) }
            }
        }
    }

    public func delete(_ id: EntityID) throws { try change { try entities.delete(id) } }
    public func keep(_ id: EntityID) throws { try change { try entities.keep(id) } }
    /// Brings back what was deleted.
    public func restore(_ record: EntityRecord) throws { try change { _ = try entities.restore(record) } }

    @discardableResult
    public func addReminder(_ title: String, about person: EntityID, on date: Date, source: String? = nil) throws -> EntityID {
        try change {
            let id = EntityID.new(.reminder)
            try entities.edit(id) {
                $0.set(Field.person, person)
                $0.set(Field.title, title)
                $0.set(Field.date, date)
                $0.set(Field.source, source)
            }
            return id
        }
    }

    public func finish(_ reminder: EntityID, at date: Date? = Date()) throws {
        try change { _ = try entities.edit(reminder) { $0.set(Field.doneAt, date) } }
    }

    /// Hides a nudge until a date, or for good. The next one of its kind still
    /// appears, because it will have a different identifier.
    public func dismiss(_ nudge: Nudge, until date: Date? = nil) throws {
        try change { _ = try entities.edit(EntityID(.dismissal, nudge.id)) { $0.set(Field.until, date ?? .distantFuture) } }
    }

    public func undismiss(_ nudge: Nudge) throws { try delete(EntityID(.dismissal, nudge.id)) }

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
