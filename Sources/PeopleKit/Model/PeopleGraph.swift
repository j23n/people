import Foundation

/// A birthday or a death day, with or without the year.
public struct Birthday: Hashable, Sendable, Codable {
    public var year: Int?
    public var month: Int
    public var day: Int

    public init(year: Int? = nil, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// Reads "1986-02-14" or "--02-14", the forms used in vCards.
    public init?(_ text: String) {
        let parts = text.replacingOccurrences(of: "--", with: "0-").split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        self.init(year: parts[0] > 0 ? parts[0] : nil, month: parts[1], day: parts[2])
    }

    public var text: String {
        (year.map { String(format: "%04d", $0) } ?? "-") + String(format: "-%02d-%02d", month, day)
    }

    /// The next time it comes round, counting `date`'s own day. A 29 February
    /// birthday falls on 1 March in other years.
    public func next(onOrAfter date: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: date)
        let thisYear = calendar.component(.year, from: today)
        for year in thisYear...(thisYear + 1) {
            if let candidate = calendar.date(from: DateComponents(year: year, month: month, day: day)), candidate >= today { return candidate }
        }
        return today
    }
}

/// One person, after everything known about them has been put together.
public struct Person: Identifiable, Sendable, Hashable {
    public let id: EntityID
    /// This person and everyone merged into them.
    public var members: [EntityID]
    public var name: String
    /// Whether that is a name, and not only a number, an address or "No name".
    public var isNamed: Bool
    public var organisation: String?
    public var jobTitle: String?
    public var address: String?
    public var birthday: Birthday?
    /// The day they died. Nobody is reminded to be in touch with them any more.
    public var deathday: Birthday?
    public var howMet: String?
    public var metThrough: EntityID?
    /// The groups this person is in.
    public var tags: [String]
    /// How many days may pass without contact. Nil means no reminders.
    public var intervalDays: Int?
    /// Nil without reminders, but someone who died stays in theirs.
    public var circle: SocialCircle?
    /// Whether someone said which circle they are in, or that they are in none.
    public var isPlaced: Bool
    /// Whether they are there for work.
    public var isWork: Bool
    /// What to know about them whatever happens next.
    public var goodToKnow: String?
    public var birthdayLeadDays: Int
    /// Whether nudges may use what was said, which is off until turned on.
    public var readsMessages: Bool
    /// Everything that is theirs, also what they no longer use.
    public var identities: [Identity]
    /// The numbers and addresses they no longer use, and what to use instead.
    public var replaced: [Identity: Identity] = [:]
    public var labels: [Identity: String]
    /// The names this person has, or had, in Apple Contacts.
    public var contactNames: [String]
    /// The numbers and addresses that are, or were, in Apple Contacts.
    public var contactIdentities: Set<Identity>
    /// What was changed here and may still be the old way in Apple Contacts.
    public var contactEdits: [ContactEdit] = []
    /// Whether a contact of theirs has, or had, a picture.
    public var hasContactPhoto = false
    /// The picture that the app put on their contact.
    public var savedPhoto: SavedPhoto?
    /// The LinkedIn profile that the app put on their contact.
    public var savedProfile: Identity?
    /// Whether a picture was chosen for them in this app. It may not be on this
    /// device yet.
    public var hasPickedPhoto = false
    /// The pictures there are of them, with the one to show first.
    public var photos: [Photo] = []
    /// Fields that two devices changed at the same time, by field name.
    public var conflicts: [String: [FieldVersion]]

    public var photo: Photo? { photos.first }
    /// The one to put on a contact that has none. Pellicola's never go there.
    public var ownPhoto: Photo? { photos.first { $0.source != .contacts && !$0.source.isFromPellicola } }
    public var hasDied: Bool { deathday != nil }
    public var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }

    public var initials: String {
        let words = name.split(separator: " ").filter { $0.first?.isLetter == true }
        let letters = words.count > 1 ? [words.first, words.last].compactMap { $0?.first } : words.first.map { Array($0.prefix(2)) } ?? []
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }

    /// Where you know them from: their groups, or where they work.
    public var from: String? {
        let groups = tags.filter { !["personal", "work"].contains($0) }
        return groups.isEmpty ? organisation ?? howMet : groups.joined(separator: ", ")
    }

    /// The ones in use.
    public var current: [Identity] { identities.filter { replaced[$0] == nil } }
    public func identities(_ kind: Identity.Kind) -> [Identity] { current.filter { $0.kind == kind } }
}

public struct Note: Identifiable, Sendable, Hashable {
    public let id: EntityID
    /// Whom it is about first.
    public let person: EntityID
    /// Everyone else it is about, and whether they were there too.
    public let others: [EntityID: Bool]
    /// As it was typed, with ``Markdown``.
    public let text: String
    /// Without what is only there to format it, for where a line has to do.
    public let plain: String
    public let date: Date
    /// Set when the note records something no source sees, such as a coffee.
    public let channel: Channel?

    /// Everyone it is about.
    public var people: [EntityID] { [person] + others.keys.sorted() }
    /// Whether it says that you were in touch with someone it is about.
    public func isContact(with id: EntityID) -> Bool { channel != nil && (id == person || others[id] == true) }
}

public struct Reminder: Identifiable, Sendable, Hashable {
    public let id: EntityID
    public let person: EntityID
    public let title: String
    public let date: Date
    public let source: String?
    public let doneAt: Date?
    /// Nil for those that earlier versions made.
    public let createdAt: Date?

    /// The source of one that says when to talk again.
    public static let talk = "talk"

    /// What one is about if the person didn't say, and its source.
    public static func untitled(about person: Person?) -> (title: String, source: String?) {
        guard let person else { return ("Talk again", talk) }
        return person.hasDied ? ("Think of \(person.firstName)", nil) : ("Talk to \(person.firstName)", talk)
    }

    /// One to talk again has done its job once you talked, unless that was
    /// closer to when it was made. There is none with someone who died.
    public func isSettled(for person: Person, by lastContact: Date?) -> Bool {
        guard source == Self.talk else { return false }
        guard !person.hasDied else { return true }
        guard let createdAt, let lastContact else { return false }
        return lastContact >= createdAt.addingTimeInterval(date.timeIntervalSince(createdAt) / 2)
    }
}

/// A message sent or a call made from the app, kept until the Mac imports it.
public struct Outreach: Identifiable, Sendable, Hashable {
    public let id: EntityID
    public let person: EntityID
    public let channel: Channel
    public let date: Date
}

public struct Relationship: Identifiable, Sendable, Hashable {
    public let id: EntityID
    public let person: EntityID
    public let other: EntityID
    public let type: String
}

/// People and everything that points at them, resolved from the edited records.
/// Merges are links between records, so undoing one brings both people back.
public struct PeopleGraph: Sendable {
    public private(set) var people: [EntityID: Person] = [:]
    public private(set) var notes: [EntityID: [Note]] = [:]
    public private(set) var reminders: [EntityID: [Reminder]] = [:]
    public private(set) var outreach: [EntityID: [Outreach]] = [:]
    public private(set) var relationships: [EntityID: [Relationship]] = [:]
    public private(set) var dismissals: [String: Date] = [:]
    /// When they were put off or dismissed.
    private(set) var dismissedAt: [String: Date] = [:]
    /// The day something had come back before it was put off once more.
    private(set) var cameBack: [String: Date] = [:]
    /// Every note once, latest first.
    public private(set) var allNotes: [Note] = []
    public private(set) var distinct: Set<Set<EntityID>> = []
    public private(set) var exclusions: Set<String> = []
    private(set) var events: [String: EventAnswer] = [:]
    /// The people that numbers, addresses and accounts were taken off.
    private(set) var unlinked: [Identity: Set<EntityID>] = [:]
    private var root: [EntityID: EntityID] = [:]
    private var owner: [Identity: EntityID] = [:]
    private var names: [Identity: String] = [:]
    private var photos: [Identity: [Photo]] = [:]

    public init() {}

    /// `names` are what sources call the identities nobody has named here.
    /// `picked` are the people whose chosen picture SyncKit doesn't have yet.
    public init(records: [EntityRecord], names: [Identity: String] = [:], photos: [Photo] = [], picked: Set<EntityID> = []) {
        self.names = names
        self.photos = Dictionary(grouping: photos, by: \.identity)
        let byKind = Dictionary(grouping: records, by: { $0.id.kind })
        let persons = byKind[.person] ?? []
        root = Self.roots(Dictionary(uniqueKeysWithValues: persons.map { ($0.id, $0[entity: Field.mergedInto]) }))

        for (member, person) in root { owner[Identity(person: member)] = person }
        var identities: [EntityID: [(Identity, String?)]] = [:]
        var inContacts: Set<Identity> = [], replacedBy: [Identity: Identity] = [:]
        for link in byKind[.link] ?? [] {
            let others = link.unlinkedFrom
            if !others.isEmpty { unlinked[Identity(key: link.id.name)] = Set(others) }
            guard let person = link[entity: Field.person], let owner = root[person] else { continue }
            let identity = Identity(key: link.id.name)
            self.owner[identity] = owner
            identities[owner, default: []].append((identity, link[string: Field.label]))
            // Only an import from Contacts gives labels.
            if link[flag: Field.fromContacts] || link[string: Field.label] != nil { inContacts.insert(identity) }
            replacedBy[identity] = link[string: Field.replacedBy].map(Identity.init(key:))
        }
        for (id, members) in Dictionary(grouping: persons, by: { root[$0.id] ?? $0.id }) {
            var person = Self.person(id, members: members, identities: identities[id] ?? [], inContacts: inContacts)
            let found = person.members.map(Identity.init(person:)) + person.identities
            person.photos = Photo.Source.allCases.flatMap { source in found.compactMap { self.photos[$0]?.first { $0.source == source } } }
            person.hasPickedPhoto = members.contains { $0[string: Field.photo] != nil || picked.contains($0.id) }
            person.replaced = Self.replaced(person.identities, by: replacedBy)
            person.contactEdits += person.identities.compactMap { old in person.replaced[old].map { .identity(old, to: $0) } }
            people[id] = person
        }

        for record in byKind[.note] ?? [] {
            var others = record.others(resolve)
            // Whoever it is about first may be deleted since.
            guard let person = resolve(record[entity: Field.person]) ?? others.keys.min() else { continue }
            others[person] = nil
            let text = record[string: Field.text] ?? ""
            let note = Note(id: record.id, person: person, others: others, text: text, plain: Markdown.plain(text),
                            date: record[date: Field.date] ?? record[date: Field.createdAt] ?? .distantPast,
                            channel: record[string: Field.channel].flatMap(Channel.init(rawValue:)))
            allNotes.append(note)
            for person in note.people { notes[person, default: []].append(note) }
        }
        allNotes.sort { ($0.date, $0.id) > ($1.date, $1.id) }
        for record in byKind[.reminder] ?? [] {
            guard let person = resolve(record[entity: Field.person]), let date = record[date: Field.date] else { continue }
            reminders[person, default: []].append(Reminder(
                id: record.id, person: person, title: record[string: Field.title] ?? "", date: date,
                source: record[string: Field.source], doneAt: record[date: Field.doneAt], createdAt: record[date: Field.createdAt]))
        }
        for record in byKind[.outreach] ?? [] {
            guard let person = resolve(record[entity: Field.person]), let date = record[date: Field.date],
                  let channel = record[string: Field.channel].flatMap(Channel.init(rawValue:)) else { continue }
            outreach[person, default: []].append(Outreach(id: record.id, person: person, channel: channel, date: date))
        }
        for record in byKind[.relationship] ?? [] {
            guard let person = resolve(record[entity: Field.person]), let other = resolve(record[entity: Field.other]) else { continue }
            let type = record[string: Field.type] ?? ""
            relationships[person, default: []].append(Relationship(id: record.id, person: person, other: other, type: type))
            relationships[other, default: []].append(Relationship(id: record.id, person: other, other: person, type: type))
        }
        for record in byKind[.dismissal] ?? [] {
            dismissals[record.id.name] = record[date: Field.until] ?? .distantFuture
            dismissedAt[record.id.name] = record[date: Field.createdAt]
            cameBack[record.id.name] = record[date: Field.cameBack]
        }
        for record in byKind[.distinct] ?? [] {
            if let first = record[entity: Field.person], let second = record[entity: Field.other] { distinct.insert([first, second]) }
        }
        exclusions = Set((byKind[.exclusion] ?? []).map(\.id.name))
        for record in byKind[.event] ?? [] {
            var answer = EventAnswer(record)
            // Whoever was added may be deleted since.
            answer.changes = answer.changes.filter { $0.key.kind != nil || owner[$0.key] != nil }
            events[record.id.name] = answer
        }
    }

    /// The day something comes back that was put off. Nil for what was not, or
    /// was dismissed for good.
    private func putOff(_ nudge: String) -> Date? { dismissals[nudge].flatMap { $0 == .distantFuture ? nil : $0 } }
    /// When someone is up again after this nudge, or the distant future if never.
    /// Nil if it isn't hidden.
    public func hidden(_ nudge: Nudge, at now: Date) -> Date? { dismissals[nudge.id].flatMap { $0 > now ? $0 : nil } }
    /// The day a reminder comes up: its own, or the one it was put off to.
    public func day(of reminder: Reminder) -> Date { max(reminder.date, putOff(NudgeEngine.id(of: reminder)) ?? reminder.date) }
    /// The same for the day `date` of any other nudge.
    func day(of nudge: String, _ date: Date) -> Date { max(date, putOff(nudge) ?? date) }

    /// The person a record belongs to now, following merges.
    public func resolve(_ id: EntityID?) -> EntityID? { id.flatMap { root[$0] } }
    public func person(_ id: EntityID?) -> Person? { resolve(id).flatMap { people[$0] } }
    public func owner(of identity: Identity) -> EntityID? { owner[identity] }
    /// Whether it was linked to this person by mistake, and taken off them.
    func isUnlinked(_ identity: Identity, from person: Person) -> Bool { unlinked[identity].map { !$0.isDisjoint(with: person.members) } ?? false }
    /// "Ines Cardoso, Jonas Meier"
    public func names(of note: Note) -> String { note.people.compactMap { person($0)?.name }.formatted(.list(type: .and, width: .narrow)) }
    /// How an identity is shown. A Signal account's own identifier would mean
    /// nothing to anyone, and a LinkedIn profile's often ends in random digits.
    public func name(of identity: Identity) -> String {
        [.signal, .linkedin].contains(identity.kind) ? names[identity] ?? identity.formatted : identity.formatted
    }
    /// What an invitation or an account calls someone.
    public func givenName(of identity: Identity) -> String? { names[identity] }
    /// The picture an account has.
    public func photo(of identity: Identity) -> Photo? { photos[identity]?.first }
    public func areDistinct(_ a: Person, _ b: Person) -> Bool {
        a.members.contains { first in b.members.contains { distinct.contains([first, $0]) } }
    }

    /// Follows every merge to its end. When two devices merged the same people
    /// in opposite directions the links form a loop, and the smallest name in
    /// it wins, so every device picks the same person.
    static func roots(_ mergedInto: [EntityID: EntityID?]) -> [EntityID: EntityID] {
        var result: [EntityID: EntityID] = [:]
        for start in mergedInto.keys {
            var path = [start]
            var current = start
            while let next = mergedInto[current] ?? nil, mergedInto[next] != nil {
                if let loop = path.firstIndex(of: next) {
                    current = path[loop...].min()!
                    break
                }
                path.append(next)
                current = next
            }
            result[start] = current
        }
        return result
    }

    /// Follows every old number to the one used now. When two devices replaced
    /// them by each other, the first one is used.
    private static func replaced(_ identities: [Identity], by next: [Identity: Identity]) -> [Identity: Identity] {
        let next = next.filter { identities.contains($0.key) && identities.contains($0.value) }
        return identities.reduce(into: [:]) { result, start in
            var path = [start]
            while let last = path.last, let following = next[last] {
                if let loop = path.firstIndex(of: following) {
                    path.append(path[loop...].min() ?? following)
                    break
                }
                path.append(following)
            }
            if let last = path.last, last != start { result[start] = last }
        }
    }

    private static func person(_ id: EntityID, members: [EntityRecord], identities: [(Identity, String?)], inContacts: Set<Identity>) -> Person {
        let ordered = members.sorted { ($0.id == id ? 0 : 1, $0.id) < ($1.id == id ? 0 : 1, $1.id) }
        // What was typed here goes before what Contacts says, and the person
        // who was kept goes before the ones merged into them.
        func inContact(_ field: String) -> String? { ordered.lazy.compactMap { $0[string: Field.contacts(field)] }.first }
        func first(_ field: String) -> String? {
            if let typed = ordered.lazy.compactMap({ $0[string: field] }).first { return typed }
            let there = inContact(field)
            // Whoever took it out here doesn't want it from Contacts.
            return ordered.contains { $0.fields[Field.replaced(field)]?.string == there && there != nil } ? nil : there
        }
        let edits = ContactEdit.Detail.allCases.compactMap { detail -> ContactEdit? in
            guard let record = ordered.first(where: { $0.fields[Field.replaced(detail.rawValue)] != nil }), let old = record.fields[Field.replaced(detail.rawValue)]?.string,
                  let new = record[string: detail.rawValue], new == first(detail.rawValue) else { return nil }
            return .detail(detail, from: old.isEmpty ? nil : old, to: new)
        }
        let sorted = identities.sorted { $0.0 < $1.0 }
        var organisation = first(Field.organisation), jobTitle = first(Field.jobTitle)
        // Both or neither, so that a job never ends up at another employer.
        if organisation == nil, jobTitle == nil, let record = ordered.first(where: { record in
            [Field.organisation, Field.jobTitle].contains { record[string: Field.linkedIn($0)] != nil }
        }) {
            (organisation, jobTitle) = (record[string: Field.linkedIn(Field.organisation)], record[string: Field.linkedIn(Field.jobTitle)])
        }
        let tags = Set(ordered.flatMap { record in record.fields.compactMap { $0.key.hasPrefix("tag.") && $0.value.bool == true ? String($0.key.dropFirst(4)) : nil } }).sorted()
        // The circle goes with the days, so both come from the same one.
        let placed = ordered.first { $0[int: Field.intervalDays] != nil }
        let days = placed?[int: Field.intervalDays].flatMap { $0 > 0 ? $0 : nil }
        let deathday = first(Field.deathday).flatMap(Birthday.init)
        let good = ordered.compactMap { $0[string: Field.goodToKnow] }.joined(separator: "\n")
        let name = first(Field.name) ?? organisation
        return Person(
            id: id, members: ordered.map(\.id),
            name: name ?? sorted.first?.0.formatted ?? "No name", isNamed: name != nil,
            organisation: organisation, jobTitle: jobTitle, address: first(Field.address),
            birthday: first(Field.birthday).flatMap(Birthday.init), deathday: deathday, howMet: first(Field.howMet),
            metThrough: ordered.lazy.compactMap { $0[entity: Field.metThrough] }.first,
            tags: tags, intervalDays: deathday == nil ? days : nil,
            circle: days.map { placed?[string: Field.circle].flatMap(SocialCircle.init(rawValue:)) ?? .fitting(days: $0) },
            isPlaced: placed != nil || ordered.contains { $0[string: Field.circle] != nil },
            // Early versions had a group for each. Otherwise a company that
            // isn't only from LinkedIn tells.
            isWork: ordered.lazy.compactMap { $0.fields[Field.isWork]?.bool }.first ?? (tags.contains("work") || !tags.contains("personal") && first(Field.organisation) != nil),
            goodToKnow: good.isEmpty ? nil : good,
            birthdayLeadDays: ordered.lazy.compactMap { $0[int: Field.birthdayLeadDays] }.first ?? 1,
            readsMessages: ordered.contains { $0[flag: Field.readsMessages] },
            identities: sorted.map(\.0),
            labels: Dictionary(sorted.compactMap { identity, label in label.map { (identity, $0) } }, uniquingKeysWith: { a, _ in a }),
            contactNames: ordered.compactMap { $0[string: Field.contacts(Field.name)] },
            contactIdentities: inContacts.intersection(sorted.map(\.0)), contactEdits: edits,
            hasContactPhoto: ordered.contains { $0[flag: Field.contacts(Field.hasPhoto)] },
            savedPhoto: ordered.lazy.compactMap { $0[string: Field.contacts(Field.savedPhoto)].flatMap(SavedPhoto.init) }.first,
            savedProfile: ordered.lazy.compactMap { $0[string: Field.contacts(Field.savedProfile)].map(Identity.init(key:)) }.first,
            conflicts: ordered.reduce(into: [:]) { result, record in
                for (field, versions) in record.conflicts where !["contacts.", "linkedin.", "tag."].contains(where: field.hasPrefix) {
                    if result[field] == nil { result[field] = versions }
                }
            }
        )
    }
}

extension EntityRecord {
    /// Who else a note is about, following merges.
    func others(_ resolve: (EntityID?) -> EntityID?) -> [EntityID: Bool] {
        fields.reduce(into: [:]) { others, field in
            guard let person = resolve(Field.person(ofAlso: field.key)), let isThere = field.value.bool else { return }
            others[person] = others[person] == true || isThere
        }
    }

    /// The people that a link was taken off.
    var unlinkedFrom: [EntityID] { fields.compactMap { $0.value.bool == true ? Field.person(ofIsNot: $0.key) : nil }.sorted() }
}
