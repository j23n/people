import PeopleKit
import SwiftUI

/// Writes or changes a dated note. It can stand alone, or be about contact that
/// no source sees.
struct NoteEditor: View {
    /// Nil to choose someone first.
    private let person: Person?
    /// Whether the note itself comes first, and not the kind of contact.
    private let startsWithText: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// As it was when this opened, also if another device changes it meanwhile.
    /// Nil for a new one.
    @State private var note: Note?
    @State private var chosen: EntityID?
    @State private var isPicking = false
    /// Nil for a note without contact.
    @State private var channel: Channel?
    @State private var date: Date
    @State private var text: String
    @FocusState private var isWriting: Bool

    /// The part to keep in sight while writing.
    private static let words = "words"
    private static let suggestions = 5
    private static let kinds: [(Channel?, String)] = ([nil, .inPerson, .phone, .message, .email] as [Channel?]).map { ($0, ($0.map(TimelineEntry.Kind.init) ?? .note).name) }

    /// `channel` is what a new one starts with.
    init(person: Person? = nil, note: Note? = nil, channel: Channel? = nil) {
        self.person = person
        startsWithText = note != nil || channel == nil
        _note = State(initialValue: note)
        _channel = State(initialValue: note == nil ? channel : note?.channel)
        _date = State(initialValue: note?.date ?? Date())
        _text = State(initialValue: note?.text ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 26, weight: .bold)).tracking(-0.2).padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
                    if person == nil { who }
                    if startsWithText {
                        words.padding(.top, 16)
                        when
                        what
                    } else {
                        what
                        when
                        SectionTitle("Note")
                        words
                    }
                }.padding(20)
            }
            .keepsInSight(isWriting ? Self.words : nil)
            HStack(spacing: 8) {
                Button("Cancel") { dismiss() }.buttonStyle(.pill(.plain, fills: true)).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.pill(fills: true)).disabled(!isReady)
                    // Return starts a new line while writing.
                    .keyboardShortcut(isWriting ? KeyboardShortcut(.return, modifiers: .command) : .defaultAction)
            }.padding(20)
        }
        .foregroundStyle(Theme.ink)
        .background(Theme.page)
        #if os(macOS)
        .frame(width: 460, height: person == nil ? 700 : 540)
        #else
        // Choosing someone takes more room.
        .formSheet(person == nil ? .large : .fraction(0.85))
        #endif
        .onAppear {
            if note == nil { date = model.now }
            if startsWithText { isWriting = true }
        }
        .sheet(isPresented: $isPicking) { PersonPicker(title: "Who") { chosen = $0 } }
    }

    private var title: String { note != nil ? "Edit note" : startsWithText ? "New note" : "Log interaction" }
    private var target: EntityID? { person?.id ?? chosen }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// A note without contact has to say something.
    private var isReady: Bool { target != nil && (channel != nil || !trimmed.isEmpty) }

    private var words: some View {
        TextEditor(text: $text).font(.system(size: AppModel.isMac ? 14 : 17)).scrollContentBackground(.hidden).focused($isWriting)
            // Some Macs always show a scroll bar, also next to nothing.
            .scrollIndicators(text.isEmpty ? .never : .automatic)
            // On the iPhone, the rest has to fit above the keyboard.
            .frame(height: AppModel.device == "iPhone" ? 104 : 130)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(channel == nil ? "Write a note" : "Optional").font(.system(size: AppModel.isMac ? 14 : 17)).foregroundStyle(Theme.muted)
                        // Where the editor starts its own text.
                        .padding(.leading, 5).padding(.top, AppModel.isMac ? 0 : 8).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .accessibilityLabel("Note")
            .padding(AppModel.isMac ? 12 : 8).background(Theme.card, in: .rect(cornerRadius: 16))
            .id(Self.words)
    }

    @ViewBuilder private var what: some View {
        SectionTitle("What")
        // All five fit next to each other on an iPhone.
        Chips(options: Self.kinds, selection: $channel, padding: AppModel.isMac ? 16 : 12)
    }

    @ViewBuilder private var when: some View {
        SectionTitle("When")
        HStack(spacing: 6) {
            day("Today", 0)
            day("Yesterday", -1)
            DatePicker("Day", selection: $date, in: ...max(date, model.now), displayedComponents: .date).labelsHidden()
        }
    }

    /// The people you were in touch with last, and whoever was picked.
    private var people: [Person] {
        var ids = model.people.prefix(Self.suggestions).compactMap { if case let .person(id) = $0.id { id } else { nil } }
        if let chosen, !ids.contains(chosen) { ids = [chosen] + ids.prefix(Self.suggestions - 1) }
        return ids.compactMap { model.graph.person($0) }
    }

    @ViewBuilder private var who: some View {
        SectionTitle("Who")
        HStack(spacing: 4) {
            ForEach(people) { person in
                Button { chosen = person.id } label: {
                    VStack(spacing: 6) {
                        Avatar(person, size: 50).padding(3).overlay { if chosen == person.id { Circle().stroke(Theme.hue(person.id).ink, lineWidth: 2.5) } }
                        Text(person.firstName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    }.frame(maxWidth: .infinity).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityAddTraits(chosen == person.id ? .isSelected : [])
            }
        }
        Button("Someone else") { isPicking = true }.buttonStyle(.pill(.plain, fills: true)).padding(.top, 10)
    }

    private func day(_ title: String, _ offset: Int) -> some View {
        let isOn = model.phrases.days(from: model.now, to: date) == offset
        return Button(title) { date = Calendar.current.date(byAdding: .day, value: offset, to: model.now) ?? model.now }.buttonStyle(.pill(isOn ? .primary : .plain))
    }

    private func save() {
        guard let target, isReady else { return }
        model.perform {
            if let note {
                try model.store.setNote(note, text: text == note.text ? text : trimmed, on: date, channel: channel)
            } else {
                try model.store.addNote(trimmed, about: target, on: min(date, model.now), channel: channel)
            }
        }
        dismiss()
    }
}
