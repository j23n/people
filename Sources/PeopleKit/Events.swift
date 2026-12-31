import Foundation

/// How often an event comes back, as far as the wording needs it.
public enum Recurrence: String, Codable, Sendable {
    case daily, weekly, monthly, yearly
    /// On one day of the week, which has a name.
    case weekday
    /// Every other week, for example.
    case other
}

/// Something in the calendar.
public struct Event: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let place: String?
    public let date: Date
    public let end: Date?
    public let isAllDay: Bool
    /// Nil for something that happens once.
    public let recurrence: Recurrence?
    /// The people you know who are there: those invited and those you added,
    /// without those you removed.
    public let people: [EntityID]
    public let invited: Set<EntityID>
    /// Guests who aren't linked to anyone.
    public let unknown: [Identity]
    /// People the title may mean, one list for every name in it. Empty once
    /// you have said who is there.
    public let suggestions: [[EntityID]]
    /// Whether you said who is there. With nobody in `people`, that is nobody.
    public let isSettled: Bool
    /// Whether what you said is about this time only, and not every time.
    public let isException: Bool
    /// The last contact with the first of them before it.
    public let lastContact: LastContact?
    /// The latest note about the first of them.
    public let note: String?

    public var isFromDays: Bool { id.hasPrefix(HistoryItem.daysPrefix) }

    /// Whether nobody has said yet who is there.
    public var isOpen: Bool { people.isEmpty && !isSettled }
}

/// What you said about who is at an event, or at every one in a series.
struct EventAnswer: Sendable, Equatable {
    /// True for those you added, false for guests who weren't there.
    var changes: [Identity: Bool] = [:]
    var isSettled = false

    init(changes: [Identity: Bool] = [:], isSettled: Bool = false) { (self.changes, self.isSettled) = (changes, isSettled) }

    init(_ record: EntityRecord) {
        for (field, value) in record.fields {
            if let identity = Field.identity(ofGuest: field), let isThere = value.bool { changes[identity] = isThere }
        }
        isSettled = record[flag: Field.settled]
    }
}

extension HistoryItem {
    /// What an answer about this event alone is filed under. An event that
    /// happens once keeps its series when it is moved, and gets another id.
    var ownKey: String { recurrence == nil ? series ?? id : id }
    /// What an answer about every time is filed under.
    var seriesKey: String? { recurrence == nil ? nil : series }
    /// Both. An answer about this time replaces the one about every time.
    var answerKeys: [String] { [ownKey, seriesKey].compactMap { $0 } }

    /// Those invited and those added, without those removed. In a large meeting
    /// only the ones who were `added` count as contact.
    func guests(_ changes: [Identity: Bool]) -> (all: [Identity], added: Set<Identity>) {
        let added = changes.filter(\.value).keys.sorted()
        return (participants.filter { changes[$0] != false } + added.filter { !participants.contains($0) }, Set(added))
    }
}

extension Identity {
    /// Stands for someone who was added to an event, who may have no number or
    /// address at all.
    init(person: EntityID) { self.init(key: person.rawValue) }
}

extension Person {
    /// Everything their history is filed under.
    var traces: [Identity] { identities + members.map(Identity.init(person:)) }
}

extension PeopleGraph {
    func answer(for item: HistoryItem) -> EventAnswer? { item.answerKeys.lazy.compactMap { events[$0] }.first }

    /// The identities at an event, or whoever else an item is with.
    func guests(of item: HistoryItem) -> (all: [Identity], added: Set<Identity>) {
        item.channel == .meeting ? item.guests(answer(for: item)?.changes ?? [:]) : (item.participants, [])
    }

    /// The people you know among them.
    func people(at item: HistoryItem) -> [EntityID] { owners(of: guests(of: item).all) }

    /// The people an item is contact with. A large meeting is contact only
    /// with those you added to it.
    func contacts(in item: HistoryItem) -> [EntityID] {
        let guests = guests(of: item)
        return owners(of: item.group == nil ? guests.all : guests.all.filter(guests.added.contains))
    }

    func owners(of identities: [Identity]) -> [EntityID] {
        identities.reduce(into: []) { people, identity in
            if let owner = owner(of: identity), !people.contains(owner) { people.append(owner) }
        }
    }
}

/// Finds the people a title mentions, such as "Dinner with Hanna".
struct TitleReader: Sendable {
    /// More people with the same first name than this are no help.
    static let limit = 3
    private static let connectors: Set<String> = ["with", "w", "and", "mit", "und", "avec", "et", "con", "y"]

    private struct Candidate: Sendable { let id: EntityID; let surnames: [String]; let last: Date }
    private var byFirstName: [String: [Candidate]] = [:]

    init(graph: PeopleGraph, contacts: [EntityID: LastContact]) {
        for person in graph.people.values where person.name != person.organisation {
            // Someone called "Dr. Hanna Virtanen" goes by Hanna.
            let words = person.name.split(separator: " ").filter { !$0.hasSuffix(".") }.map { Self.key(String($0)) }
            guard let first = words.first, first.count > 1 else { continue }
            byFirstName[first, default: []].append(Candidate(id: person.id, surnames: Array(words.dropFirst()), last: contacts[person.id]?.date ?? .distantPast))
        }
    }

    static func key(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
    }

    /// "Jonas" for "Jonas’s", "Jonas’" and "Jonas".
    private static func withoutPossessive(_ word: Substring) -> String {
        var word = word.replacingOccurrences(of: "’", with: "'")
        if word.lowercased().hasSuffix("'s") { word.removeLast(2) }
        return word.trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
    }

    /// One list for every name in the title, whoever you saw last first.
    func people(in title: String) -> [[EntityID]] {
        let words = title.split { !($0.isLetter || "'’-".contains($0)) }.map(Self.withoutPossessive).filter { !$0.isEmpty }
        let keys = words.map(Self.key)
        var result: [[EntityID]] = []
        for (index, word) in words.enumerated() {
            guard var found = byFirstName[keys[index]],
                  // "Will call back" isn't about Will.
                  word.first?.isUppercase == true || index > 0 && Self.connectors.contains(keys[index - 1]) else { continue }
            if index + 1 < keys.count {
                let next = keys[index + 1]
                let exact = found.filter { $0.surnames.contains(next) || next.count == 1 && $0.surnames.last?.hasPrefix(next) == true }
                if !exact.isEmpty { found = exact }
            }
            let ids = found.sorted { ($0.last, $1.id) > ($1.last, $0.id) }.prefix(Self.limit).map(\.id)
            if !result.contains(ids) { result.append(ids) }
        }
        return result
    }

    /// Names that are words as well. At the start of a sentence, where every
    /// word has a capital, they are taken for the word.
    private static let words: Set<String> = ["will", "mark", "may", "rose", "grace", "hope", "art", "bill", "sue", "pat", "rich", "frank", "ernst", "april", "june", "august"]

    /// Everyone a text names, and which words that takes. A full name needs no
    /// guess, so it means one person.
    func names(in words: [NoteReader.Word]) -> [(words: Range<Int>, people: [EntityID])] {
        var result: [(words: Range<Int>, people: [EntityID])] = [], index = 0
        while index < words.count {
            let word = words[index], name = Self.withoutPossessive(word.text)
            defer { index = max(index + 1, result.last?.words.upperBound ?? 0) }
            guard word.text.first?.isUppercase == true, var found = byFirstName[Self.key(name)] else { continue }
            var end = index + 1
            if end < words.count, words[end].sentence == word.sentence, words[end].text.first?.isUppercase == true {
                let next = Self.key(Self.withoutPossessive(words[end].text)), exact = found.filter { $0.surnames.contains(next) }
                if !exact.isEmpty { (found, end) = (exact, end + 1) }
            }
            if end == index + 1, word.isFirst, Self.words.contains(word.key) { continue }
            let ids = found.sorted { ($0.last, $1.id) > ($1.last, $0.id) }.prefix(Self.limit).map(\.id)
            result.append((index..<end, ids))
        }
        return result
    }

    /// Leaves out names that someone who is already there goes by. `guests` are
    /// names on a list, which say more than the title.
    func suggestions(for title: String, guests: [String] = [], without people: [EntityID]) -> [[EntityID]] {
        let invited = self.people(in: guests.joined(separator: " - ")), known = Set(invited.joined())
        return (invited + self.people(in: title).filter { known.isDisjoint(with: $0) }).filter { !$0.contains(where: people.contains) }
    }
}

extension PeopleStore {
    /// How long after an event the app asks who was there.
    public static let askingDays = 30

    public func event(_ id: String, now: Date = Date()) throws -> Event? {
        guard let item = try history.item(id), item.channel == .meeting else { return nil }
        return try events([item], graph(), contacts: contacts(now: now)).first
    }

    /// Events that are over and still need an answer, latest first.
    /// Someone unknown who was the only guest is among the unnamed instead.
    public func openEvents(now: Date = Date()) throws -> [Event] {
        let graph = try graph()
        var asked: Set<String> = []
        let items = try history.meetings(from: now.addingTimeInterval(-Double(Self.askingDays) * 86400), before: now).reversed().filter { item in
            item.group == nil && item.isOver(at: now) && !item.isWithStrangers && (item.participants.count != 1 || item.participants[0].kind == .name)
                // Once is enough for something that comes back every week.
                && (item.seriesKey.map { asked.insert($0).inserted } ?? true)
        }
        return try events(items, graph, contacts: contacts(now: now)).filter {
            // A day off or a deadline isn't something people come to.
            $0.isOpen && !$0.isAllDay || !$0.suggestions.isEmpty
        }
    }

    func contacts(now: Date) throws -> [EntityID: LastContact] {
        try lastContacts(graph(), latest: history.latestDirect(until: now), phrases: Phrases(now: now))
    }

    func events(_ items: [HistoryItem], _ graph: PeopleGraph, contacts: [EntityID: LastContact]) -> [Event] {
        let reader = TitleReader(graph: graph, contacts: contacts)
        return items.map { item in
            let answer = graph.answer(for: item), people = graph.people(at: item), title = item.title ?? "Event"
            // Days asks who a guest is, and nobody is an answer there too.
            let isSettled = answer?.isSettled ?? item.isWithStrangers
            // With people invited there is nothing to ask, unless you started
            // to add others yourself.
            let asks = !isSettled && (people.isEmpty || answer != nil)
            return Event(
                id: item.id, title: title, place: item.text, date: item.date, end: item.duration.map(item.date.addingTimeInterval), isAllDay: item.duration == nil,
                recurrence: item.recurrence, people: people, invited: Set(graph.owners(of: item.participants)),
                // Without a kind, it is someone who was deleted here.
                unknown: item.participants.filter { $0.kind != nil && graph.owner(of: $0) == nil },
                suggestions: asks ? reader.suggestions(for: title, guests: item.participants.filter { $0.kind == .name }.map(\.value), without: people) : [], isSettled: isSettled,
                isException: item.seriesKey != nil && graph.events[item.ownKey] != nil, lastContact: people.first.flatMap { contacts[$0] },
                note: people.first.flatMap { graph.notes[$0]?.filter { !$0.text.isEmpty }.max { $0.date < $1.date }?.text }
            )
        }
    }

    // MARK: Saying who is there

    /// What was said about an event before a change, to go back to.
    public struct EventAnswers: Sendable {
        let answers: [String: EventAnswer?]
    }

    /// Sets who is at an event, and at every other one in the series with
    /// `everyTime`. Nothing in the calendar changes. `isSettled` is false while
    /// the title may mention others.
    @discardableResult
    public func setPeople(_ people: [EntityID], at event: String, everyTime: Bool, isSettled: Bool = true) throws -> EventAnswers {
        try change { try set(people, at: event, everyTime: everyTime, isSettled: isSettled, graph()) }
    }

    /// Says that nobody else was at any of these, or at the others in their series.
    @discardableResult
    public func settle(_ events: [Event]) throws -> EventAnswers {
        let graph = try graph()
        return try change {
            EventAnswers(answers: try events.reduce(into: [:]) { before, event in
                before.merge(try set(event.people, at: event.id, everyTime: !event.isException, isSettled: true, graph).answers) { first, _ in first }
            })
        }
    }

    /// Links an event this app is adding to the calendar, before it is read
    /// from there. `identifier` is what the calendar calls it.
    public func linkNewEvent(_ identifier: String, to person: EntityID) throws {
        try change { try save(EventAnswer(changes: [Identity(person: person): true], isSettled: true), under: StableID.make("calendar", identifier)) }
    }

    private func set(_ people: [EntityID], at event: String, everyTime: Bool, isSettled: Bool, _ graph: PeopleGraph) throws -> EventAnswers {
        guard let item = try history.item(event), item.channel == .meeting else { return EventAnswers(answers: [:]) }
        let before = EventAnswers(answers: Dictionary(uniqueKeysWithValues: item.answerKeys.map { ($0, graph.events[$0]) }))
        let people = people.compactMap(graph.resolve), invited = graph.owners(of: item.participants)
        var changes: [Identity: Bool] = [:]
        for identity in item.participants { if let owner = graph.owner(of: identity), !people.contains(owner) { changes[identity] = false } }
        for person in people where !invited.contains(person) { changes[Identity(person: person)] = true }
        let series = everyTime ? item.seriesKey : nil
        try save(EventAnswer(changes: changes, isSettled: isSettled), under: series ?? item.ownKey)
        if series != nil { try save(nil, under: item.ownKey) }
        return before
    }

    public func restore(_ answers: EventAnswers) throws {
        try change { for (key, answer) in answers.answers { try save(answer, under: key) } }
    }

    private func save(_ answer: EventAnswer?, under key: String) throws {
        let id = EntityID(.event, key)
        guard let answer else { return try entities.delete(id) }
        let known = try entities.record(id).map(EventAnswer.init)?.changes ?? [:]
        try entities.edit(id) { draft in
            for identity in known.keys where answer.changes[identity] == nil { draft.set(Field.guest(identity), to: nil) }
            for (identity, isThere) in answer.changes { draft.set(Field.guest(identity), isThere) }
            draft.set(Field.settled, answer.isSettled)
        }
    }

    /// People you met one-to-one lately, to ask who they are.
    func recentGuests(now: Date) throws -> Set<Identity> {
        Set(try history.meetings(from: now.addingTimeInterval(-Double(Self.askingDays) * 86400), before: now).compactMap { item in
            item.group == nil && item.participants.count == 1 && item.isOver(at: now) ? item.participants.first.flatMap { [nil, .name, .sender].contains($0.kind) ? nil : $0 } : nil
        })
    }
}

extension HistoryItem {
    func isOver(at now: Date) -> Bool {
        // An all-day event has no length, and is over the day after.
        date.addingTimeInterval(duration ?? 86400) <= now
    }
}

extension Phrases {
    /// "every Wednesday", "every month", "every time"
    public func every(_ recurrence: Recurrence, from date: Date) -> String {
        switch recurrence {
        case .daily: "every day"
        case .weekday: "every \(weekdayName(date))"
        case .weekly: "every week"
        case .monthly: "every month"
        case .yearly: "every year"
        case .other: "every time"
        }
    }

    /// "Tomorrow, 17:00 to 18:30", "Saturday 19 December"
    public func when(_ event: Event) -> String {
        let day = days(from: now, to: event.date) == 1 ? "Tomorrow" : self.day(event.date)
        guard !event.isAllDay else { return day }
        return "\(day), \(time(event.date))" + (event.end.map { $0 > event.date ? " to \(time($0))" : "" } ?? "")
    }
}
