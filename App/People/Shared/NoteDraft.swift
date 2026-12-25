import PeopleKit
import SwiftUI

/// A note that is being written, and what the app found in it.
@Observable
final class NoteDraft: Identifiable {
    enum Occasion: Equatable {
        case none
        /// After calling someone from the app.
        case call(Channel)
        /// After something in the calendar, which says already that you met.
        case meeting(String)
        /// Changes a note, from how it was when editing started. What another
        /// device changes meanwhile stays.
        case editing(Note)
    }

    enum TalkAgain: Equatable {
        /// When their circle says.
        case usual
        case sooner
        case on(Date)
    }

    struct Guest: Identifiable, Equatable {
        let id: EntityID
        var isThere: Bool
        /// Everyone else the name in the text may mean.
        var others: [EntityID] = []
    }

    let id = UUID()
    private(set) var occasion: Occasion
    /// As it is saved, with Markdown.
    var text: String { didSet { if text != oldValue { changedAt = Date() } } }
    /// The same as the field shows it, and what is selected there.
    var shown: AttributedString
    var selection = AttributedTextSelection()
    var date: Date
    var talkAgain = TalkAgain.usual
    /// Whether the call counts as contact. It doesn't when nobody answered.
    var countsCall = true
    /// The names in the text, each with everyone it may mean.
    private var names: [(word: String, mention: NoteReading.Mention)] = []
    private var days: [NoteReading.Day] = []
    /// How the text says you were in touch, and how it only might.
    private var foundChannel: Channel?
    private var possibleChannel: Channel?
    /// Whom it is about whatever it says.
    private(set) var pinned: [EntityID]
    /// Whom the person said it isn't about.
    private var removed: Set<EntityID> = []
    /// Who a name in the text means, where the person said so.
    private var chosen: [String: EntityID] = [:]
    /// Who was there, where the person said so.
    private var wasThere: [EntityID: Bool] = [:]
    /// How you were in touch, once the person said so. Nil inside for not at all.
    private var chosenChannel: Channel??
    /// The days in the text that become reminders.
    private(set) var reminders: Set<String> = []
    /// The reminders of your own.
    private(set) var added: [NewReminder] = [] { didSet { changedAt = Date() } }
    /// When the text last changed.
    private(set) var changedAt = Date()

    init(_ occasion: Occasion = .none, about people: [EntityID] = [], on date: Date, text: String = "") {
        (self.occasion, pinned, self.date, self.text, shown) = (occasion, people, date, text, NoteField.styled(text))
    }

    convenience init(editing note: Note) {
        self.init(.editing(note), about: note.people, on: note.date, text: note.text)
        chosenChannel = .some(note.channel)
        for person in note.people { wasThere[person] = note.isContact(with: person) || note.channel == nil && person == note.person }
    }

    /// Goes on with what was written before a call.
    func continueAfterCall(_ channel: Channel, on date: Date) { (occasion, self.date) = (.call(channel), date) }

    /// Finds out what the text says now.
    func read(with reader: NoteReader?) {
        let text = text
        guard let reading = reader?.read(text) else { return }
        names = reading.mentions.map { (text[$0.range].lowercased(), $0) }
        (days, foundChannel, possibleChannel) = (reading.days, reading.channel, reading.possibleChannel)
    }

    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var note: Note? { if case let .editing(note) = occasion { note } else { nil } }
    var isEmpty: Bool { trimmed.isEmpty }
    /// Whether the note itself says that you were in touch. After a call or a
    /// meeting, that is known already.
    var asksForContact: Bool {
        switch occasion { case .none, .editing: true; case .call, .meeting: false }
    }

    // MARK: Who and how

    /// Everyone it is about, whoever was there first.
    var guests: [Guest] {
        var result = pinned.map { Guest(id: $0, isThere: wasThere[$0] ?? false) }
        for (word, mention) in names {
            let choices = mention.people
            guard let person = chosen[word] ?? choices.first(where: pinned.contains) ?? choices.first(where: { !removed.contains($0) }), !removed.contains(person) else { continue }
            if let index = result.firstIndex(where: { $0.id == person }) {
                if mention.isThere, wasThere[person] == nil { result[index].isThere = true }
            } else {
                result.append(Guest(id: person, isThere: wasThere[person] ?? mention.isThere, others: choices.filter { $0 != person }))
            }
        }
        // Contact is with somebody.
        if channel != nil, !result.contains(where: \.isThere), let first = result.first, wasThere[first.id] == nil { result[0].isThere = true }
        return result.filter(\.isThere) + result.filter { !$0.isThere }
    }

    /// How you were in touch, as the text says or as the person did.
    var channel: Channel? {
        guard asksForContact else { return nil }
        return chosenChannel ?? foundChannel
    }

    /// What to offer: how the text says you were in touch, even if it isn't sure.
    var offeredChannel: Channel? { channel ?? foundChannel ?? possibleChannel }

    func setChannel(_ channel: Channel?) { chosenChannel = .some(channel) }
    func setThere(_ person: EntityID, _ isThere: Bool) { wasThere[person] = isThere }

    func add(_ person: EntityID) {
        removed.remove(person)
        if !pinned.contains(person) { pinned.append(person) }
    }

    func remove(_ person: EntityID) {
        pinned.removeAll { $0 == person }
        removed.insert(person)
    }

    /// Says that a name means someone else.
    func replace(_ person: EntityID, with other: EntityID) {
        for (word, mention) in names where mention.people.contains(person) && mention.people.contains(other) { chosen[word] = other }
        wasThere[other] = wasThere[person]
        if let index = pinned.firstIndex(of: person) { pinned[index] = other }
        removed.remove(other)
    }

    // MARK: Days

    struct Offer: Identifiable, Equatable {
        let title: String
        let date: Date
        let person: EntityID
        var id: String { "\(title) \(date.timeIntervalSince1970)" }
    }

    /// The days in the text that could become reminders.
    var offers: [Offer] {
        // Those of an old note were offered when it was written.
        if let note, note.text == text { return [] }
        guard let first = guests.first?.id else { return [] }
        let known = Set(guests.map(\.id))
        return days.map { day in Offer(title: day.title, date: day.date, person: day.person.flatMap { known.contains($0) ? $0 : nil } ?? first) }
    }

    func toggle(_ offer: Offer) { reminders.formSymmetricDifference([offer.id]) }

    // MARK: Your own reminders

    func add(_ reminder: NewReminder) { added.append(reminder) }
    func change(_ reminder: NewReminder) { if let index = added.firstIndex(where: { $0.id == reminder.id }) { added[index] = reminder } }
    func drop(_ reminder: NewReminder) { added.removeAll { $0.id == reminder.id } }

    // MARK: Saving

    /// Whether something would be lost without this note.
    var hasSomethingToKeep: Bool {
        if case .call = occasion { return true }
        return !isEmpty || !added.isEmpty
    }

    /// After a call, there is something to save without a word.
    var isReady: Bool {
        if case .call = occasion { return true }
        return !guests.isEmpty && (!isEmpty || channel != nil || !added.isEmpty)
    }
}

extension AppModel {
    /// Shows a note. One that is being written waits underneath.
    func open(_ draft: NoteDraft) {
        if let writing, writing !== draft, writing.hasSomethingToKeep { underneath.append(writing) }
        writing = draft
    }

    /// Whether a menu can start one, without a sheet in the way.
    var canStartNote: Bool { opening == .app && writing == nil && !isPlacing }

    /// Goes on with the note underneath, after an empty one was swiped away.
    func openNextNote() { if writing == nil { writing = underneath.popLast() } }

    /// Opens a note about someone, or about nobody yet.
    func write(about person: EntityID? = nil, text: String = "", as channel: Channel? = nil) {
        let draft = NoteDraft(about: person.map { [$0] } ?? [], on: now, text: text)
        if let channel { draft.setChannel(channel) }
        open(draft)
    }

    /// Opens a note about a meeting that has none yet.
    func write(about meeting: Nudge) { open(draft(about: meeting)) }

    func draft(about meeting: Nudge) -> NoteDraft {
        let event = Self.event(of: meeting)
        return NoteDraft(.meeting(title(of: meeting)), about: [meeting.person] + daily.missingNotes.filter { $0.person != meeting.person && Self.event(of: $0) == event }.map(\.person), on: meeting.date)
    }

    /// The meetings without a note, once each, whoever was there.
    var missingNotes: [Nudge] {
        var seen: Set<String> = []
        return daily.missingNotes.filter { seen.insert(Self.event(of: $0)).inserted }
    }

    /// Says that there is nothing to write about a meeting.
    func dismiss(meeting: Nudge) {
        let event = Self.event(of: meeting)
        perform { for nudge in daily.missingNotes where Self.event(of: nudge) == event { try store.dismiss(nudge, at: now) } }
    }

    /// The event's identifier. The nudge's own ends with whom it's about.
    static func event(of meeting: Nudge) -> String { String(meeting.id.dropFirst("meeting:".count).dropLast(meeting.person.name.count + 1)) }

    /// "Budget review", without the day that is in the nudge's detail.
    func title(of meeting: Nudge) -> String {
        guard let end = meeting.detail.range(of: ", ", options: .backwards) else { return meeting.detail }
        return String(meeting.detail[..<end.lowerBound])
    }

    /// Saves a note with everything that was agreed to. `isWithoutText` is for
    /// a call that nothing is written about.
    func save(_ draft: NoteDraft, withoutText: Bool = false) {
        let guests = draft.guests, text = draft.trimmed
        perform {
            if case let .call(channel) = draft.occasion, let person = draft.pinned.first, draft.countsCall { try store.recordOutreach(to: person, by: channel, at: draft.date) }
            if !withoutText, let first = guests.first, !text.isEmpty || draft.channel != nil {
                if let note = draft.note {
                    try store.setNote(note, text: draft.text == note.text ? draft.text : text, on: draft.date, channel: draft.channel, people: guests.map { ($0.id, $0.isThere) })
                } else {
                    try store.addNote(text, about: first.id, also: Dictionary(guests.dropFirst().map { ($0.id, $0.isThere) }, uniquingKeysWith: { a, _ in a }), on: min(draft.date, now), channel: draft.channel)
                }
                for offer in draft.offers where draft.reminders.contains(offer.id) { try store.addReminder(offer.title, about: offer.person, on: Calendar.current.startOfDay(for: offer.date)) }
            }
            if !withoutText, let first = guests.first { for reminder in draft.added { try store.remind(of: reminder.person ?? first.id, reminder.title, on: reminder.date) } }
            if case .call = draft.occasion, let person = graph.person(draft.pinned.first), let day = talkAgain(draft, person) { try store.remind(of: person.id, on: day) }
            forget(draft)
        }
    }

    private func talkAgain(_ draft: NoteDraft, _ person: Person) -> Date? {
        let today = Calendar.current.startOfDay(for: now)
        return switch draft.talkAgain {
        case .usual: nil
        case .sooner: person.intervalDays.flatMap { Calendar.current.date(byAdding: .day, value: max(1, $0 / 2), to: today) }
        case let .on(day): Calendar.current.startOfDay(for: day)
        }
    }

    /// Closes a note without saving it.
    func forget(_ draft: NoteDraft) {
        underneath.removeAll { $0 === draft }
        if writing === draft { writing = underneath.popLast() }
        drafts = drafts.filter { $0.value !== draft }
        keepDrafts()
    }

    // MARK: Until they are saved

    /// What is being written, so that it's still there after the app was
    /// stopped. It's in the database, like the notes.
    nonisolated struct KeptDraft: Codable, Sendable {
        var people: [EntityID]
        var call: Channel?
        var meeting: String?
        var date: Date
        var text: String
        /// Nil in what earlier versions kept.
        var reminders: [NewReminder]?
    }

    private static let keptDrafts = "drafts"

    func keepDrafts() {
        let open = Array(drafts.values) + underneath + (writing.map { [$0] } ?? [])
        let kept = open.compactMap { draft -> KeptDraft? in
            switch draft.occasion {
            case .none: draft.hasSomethingToKeep ? KeptDraft(people: draft.pinned, date: draft.date, text: draft.text, reminders: draft.added) : nil
            case let .meeting(title): draft.hasSomethingToKeep ? KeptDraft(people: draft.pinned, meeting: title, date: draft.date, text: draft.text, reminders: draft.added) : nil
            // It happened, whether something is written about it or not.
            case let .call(channel): KeptDraft(people: draft.pinned, call: channel, date: draft.date, text: draft.text, reminders: draft.added)
            // The note itself is still there.
            case .editing: nil
            }
        }
        do { try store.setSetting(Self.keptDrafts, to: kept.isEmpty ? nil : kept) } catch { problem = "Couldn’t keep what you’re writing. \(error)" }
    }

    /// Goes on with what was being written when the app was stopped.
    func openKeptDrafts() {
        guard let kept = try? store.setting(Self.keptDrafts, as: [KeptDraft].self) else { return }
        for one in kept {
            let occasion: NoteDraft.Occasion = one.call.map { .call($0) } ?? one.meeting.map { .meeting($0) } ?? .none
            let draft = NoteDraft(occasion, about: one.people, on: one.date, text: one.text)
            for reminder in one.reminders ?? [] { draft.add(reminder) }
            if Theme.isDense, let person = one.people.first, one.meeting == nil { drafts[person] = draft } else { open(draft) }
        }
    }
}
