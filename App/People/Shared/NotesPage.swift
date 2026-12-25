import PeopleKit
import SwiftUI

/// What you wrote, by day, and everything else that happened.
struct NotesPage: View {
    @State private var isWide = AppModel.isMac

    var body: some View {
        Group { if isWide { NotesColumns() } else { NotesFeed() } }
            .background(isWide ? Theme.page : Theme.card)
            .onGeometryChange(for: Bool.self) { AppModel.isMac || $0.size.width >= 900 } action: { isWide = $0 }
    }
}

/// What both ways to show the notes have in common.
private struct NotesFilter {
    var showsEverything = false
    var kind: TimelineEntry.Kind?
    var isSearching = false
    var query = ""

    static var atStart: NotesFilter {
        var filter = NotesFilter()
        #if DEBUG
        // For Scripts/screenshots.sh.
        filter.showsEverything = UserDefaults.standard.bool(forKey: "everything")
        #endif
        return filter
    }

    var words: String { query.trimmingCharacters(in: .whitespaces) }
}

private struct NotesHeader: View {
    @Binding var filter: NotesFilter
    @Environment(AppModel.self) private var model
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.fit(12, iPad: 10, mac: 9)) {
            HStack(spacing: 8) {
                PageTitle(title: "Notes").padding(.leading, Theme.isDense ? -4 : 0)
                RoundButton("Search", symbol: filter.isSearching ? "xmark" : "magnifyingglass") {
                    filter.isSearching.toggle()
                    (filter.query, isFocused) = ("", filter.isSearching)
                }.keyboardShortcut("f")
                if Theme.isDense { PenButton() }
            }
            if filter.isSearching { SearchField(prompt: "Search", text: $filter.query).environment(\.isInColumn, true).focused($isFocused) }
            if filter.words.isEmpty {
                Segments(options: [(false, "Notes"), (true, "Everything")], selection: $filter.showsEverything)
                if filter.showsEverything { Chips(options: TimelineEntry.Kind.filters, selection: $filter.kind).environment(\.isInColumn, true) }
            }
        }
    }
}

extension AppModel {
    /// Notes with text, latest first, that contain all the words.
    func notes(matching words: String) -> [Note] {
        let words = words.split(separator: " ").map(String.init)
        return graph.allNotes.filter { note in
            !note.text.isEmpty && words.allSatisfy { word in note.plain.localizedStandardContains(word) || note.people.contains { graph.person($0)?.name.localizedStandardContains(word) == true } }
        }
    }
}

/// Everything that happened, as far as it was loaded.
private struct Everything {
    var timeline = Timeline()
    var limit = 60
    var hasLoaded = false
}

/// Loads it for a whole list. On the rows, it would run once for each.
private struct LoadsEverything: ViewModifier {
    @Binding var everything: Everything
    let filter: NotesFilter
    @Environment(AppModel.self) private var model

    private struct Key: Equatable { var isShown: Bool; var kind: TimelineEntry.Kind?; var limit: Int; var revision: Int }

    func body(content: Content) -> some View {
        content
            .task(id: Key(isShown: filter.showsEverything, kind: filter.kind, limit: everything.limit, revision: model.revision)) {
                guard filter.showsEverything else { return }
                let found = await model.log(filter.kind, limit: everything.limit)
                if !Task.isCancelled { (everything.timeline, everything.hasLoaded) = (found, true) }
            }
            .onChange(of: filter.kind) { everything.limit = 60 }
    }
}

/// A list that shows more when its end comes in sight.
private struct EverythingRows<Row: View>: View {
    @Binding var everything: Everything
    @ViewBuilder let row: (TimelineEntry) -> Row
    @Environment(AppModel.self) private var model

    var body: some View {
        let entries = everything.timeline.entries
        if everything.hasLoaded, entries.isEmpty { Text("Nothing yet").foregroundStyle(Theme.muted).padding(.top, 22) }
        ForEach(entries.byDay(model.phrases)) { day in
            DayTitle(day.title)
            ForEach(day.entries) { row($0) }
        }
        // It asks once more after each load, for as long as it's in sight.
        if everything.timeline.hasMore || !everything.hasLoaded {
            ProgressView().frame(maxWidth: .infinity).padding(20).task(id: entries.count) { if everything.hasLoaded { everything.limit = entries.count + 60 } }
        }
    }
}

private struct DayTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: Theme.fit(14, iPad: 13, mac: 12), weight: .semibold)).foregroundStyle(Theme.muted)
            .padding(.top, Theme.fit(20, iPad: 16, mac: 13)).padding(.bottom, Theme.fit(8, iPad: 5, mac: 3)).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
    }
}

// MARK: One column

/// On the iPhone, a place to write comes first.
private struct NotesFeed: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var filter = NotesFilter.atStart
    @State private var everything = Everything()

    private struct Day: Identifiable { let id: String; var notes: [Note] }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                NotesHeader(filter: $filter)
                if filter.showsEverything, filter.words.isEmpty {
                    EverythingRows(everything: $everything) { EntryRow(entry: $0).padding(.bottom, 10) }
                } else {
                    if filter.words.isEmpty {
                        write.padding(.top, 12)
                        recall
                    }
                    let days = days
                    if days.isEmpty { Text(filter.words.isEmpty ? "What you write shows here" : "No results").foregroundStyle(Theme.muted).padding(.top, 22) }
                    ForEach(days) { day in
                        DayTitle(day.id)
                        ForEach(day.notes) { row($0).padding(.bottom, 14) }
                    }
                }
            }
            .padding(.horizontal, Theme.margin + 4).padding(.top, Theme.fit(16, iPad: 4, mac: 16)).padding(.bottom, 28)
            .frame(maxWidth: 680).frame(maxWidth: .infinity)
        }
        .modifier(LoadsEverything(everything: $everything, filter: filter))
        #if os(iOS)
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await model.sync() }
        #endif
    }

    private var days: [Day] {
        var days: [Day] = []
        for note in model.notes(matching: filter.words) {
            let title = model.phrases.day(note.date)
            if days.last?.id == title { days[days.count - 1].notes.append(note) } else { days.append(Day(id: title, notes: [note])) }
        }
        return days
    }

    private var write: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { model.write() } label: {
                Text("Who did you see? What did they say?").font(.system(size: 16)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain)
            ForEach(model.missingNotes.prefix(3)) { nudge in
                if let person = model.graph.person(nudge.person) {
                    let hue = Theme.hue(person.id)
                    Button { model.write(about: nudge) } label: {
                        HStack(spacing: 8) {
                            Avatar(person, size: 30)
                            Text(nudge.detail).font(.system(size: 14, weight: .semibold)).foregroundStyle(hue.ink).lineLimit(1)
                        }.padding(.leading, 5).padding(.trailing, 14).padding(.vertical, 5).background(hue.tint, in: .capsule).contentShape(.capsule)
                    }.buttonStyle(.plain).contextMenu { Button("Nothing to write", systemImage: "xmark") { model.dismiss(meeting: nudge) } }
                }
            }
        }.padding(14).background(Theme.quiet, in: .rect(cornerRadius: 22))
    }

    /// The latest note about someone you see today.
    @ViewBuilder private var recall: some View {
        if let (event, note) = model.recall, let person = model.graph.person(event.people.first { note.people.contains($0) }) {
            let hue = Theme.hue(person.id)
            DayTitle("For \(model.shortTitle(of: event).lowercased())" + (event.isAllDay ? "" : " at \(model.phrases.time(event.date))"))
            Button { navigator.open(.person(person.id)) } label: {
                HStack(alignment: .top, spacing: 12) {
                    Avatar(person, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(person.name).font(.system(size: 15, weight: .bold))
                        Text(formatted: model.coloured(note, without: person.id)).font(.system(size: 16)).multilineTextAlignment(.leading)
                        Text("Your note, \(model.phrases.long(note.date))").font(.system(size: 13))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.foregroundStyle(hue.ink).padding(15).background(hue.tint, in: .rect(cornerRadius: 22)).contentShape(.rect)
            }.buttonStyle(.plain)
        }
    }

    private func row(_ note: Note) -> some View {
        Button { navigator.open(.person(note.person)) } label: {
            HStack(alignment: .top, spacing: 12) {
                NoteFaces(note: note, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(NoteNames.text(note, model).fontWeight(.bold))\(Text(NoteNames.how(note)).foregroundStyle(Theme.muted))").font(.system(size: 15)).multilineTextAlignment(.leading)
                    Group {
                        if filter.words.isEmpty { NoteBody(note: note, person: note.people.count == 1 ? note.person : nil) } else { Text(marked(note.plain, filter.words)).multilineTextAlignment(.leading) }
                    }.font(.system(size: 16)).foregroundStyle(Theme.ink)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.contentShape(.rect)
        }.buttonStyle(.plain).noteMenu(note)
    }
}

/// The names of the people a note is about, each in their color.
private enum NoteNames {
    static func text(_ note: Note, _ model: AppModel) -> Text {
        let people = note.people.compactMap { model.graph.person($0) }
        var result = AttributedString()
        for (index, person) in people.enumerated() {
            if index > 0 {
                var comma = AttributedString(index == people.count - 1 ? " and " : ", ")
                comma.foregroundColor = Theme.muted
                result += comma
            }
            var name = AttributedString(people.count == 1 ? person.name : person.firstName)
            name.foregroundColor = Theme.hue(person.id).ink
            result += name
        }
        return Text(result)
    }

    static func how(_ note: Note) -> String {
        switch note.channel.map(TimelineEntry.Kind.init) {
        case .met: ", in person"
        case .call: ", on the phone"
        case .messages: ", in a message"
        case .email: ", by email"
        case .note, nil: ""
        }
    }
}

/// The face of whoever a note is about, or of the first two.
private struct NoteFaces: View {
    let note: Note
    let size: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        let people = note.people.prefix(2).compactMap { model.graph.person($0) }
        ZStack(alignment: .topLeading) {
            if people.count == 1 { Avatar(people[0], size: size) } else if people.count > 1 {
                Avatar(people[0], size: size * 0.72)
                Avatar(people[1], size: size * 0.72).overlay { Circle().stroke(Theme.card, lineWidth: 2) }.offset(x: size * 0.28, y: size * 0.28)
            }
        }.frame(width: size, height: size, alignment: .topLeading)
    }
}

/// One line of everything that happened. Notes are in a box.
private struct EntryRow: View {
    let entry: TimelineEntry
    var isSelected = false
    var open: ((EntityID) -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var topics: String?

    private var note: Note? { entry.entity.flatMap(model.note) }
    private var person: Person? { if case let .person(id) = entry.subject { model.graph.person(id) } else { nil } }

    var body: some View {
        let isNote = note.map { !$0.text.isEmpty } ?? false
        Button {
            if let person { if let open { open(person.id) } else { navigator.open(.person(person.id)) } } else { navigator.open(.subject(entry.subject)) }
        } label: {
            HStack(alignment: .top, spacing: Theme.fit(12, iPad: 11, mac: 9)) {
                if let person { Avatar(person, size: Theme.fit(36, iPad: 34, mac: 28)) } else { Avatar(initials: "?", hue: .grey, size: Theme.fit(36, iPad: 34, mac: 28)) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name).fontWeight(.semibold).foregroundStyle(Theme.ink).lineLimit(1)
                    Text(isNote ? entry.detail : model.phrases.line(entry, topics: topics)).foregroundStyle(isNote ? Theme.ink : Theme.muted).lineLimit(isNote ? 4 : 1).multilineTextAlignment(.leading)
                }.font(.system(size: Theme.text)).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: entry.kind == .note || isNote ? "note.text" : entry.kind.symbol).font(.system(size: Theme.fit(14, iPad: 13, mac: 11), weight: .medium))
                    .foregroundStyle(person.map { Theme.hue($0.id).ink } ?? Theme.muted).accessibilityLabel(entry.kind.name)
            }
            .padding(isNote || open != nil ? Theme.fit(11, iPad: 9, mac: 7) : 0)
            .background(isSelected ? person.map { Theme.hue($0.id).tint } ?? Theme.quiet : isNote ? Theme.quiet : .clear, in: .rect(cornerRadius: Theme.innerRadius + 2))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let note { Button("Edit note", systemImage: "pencil") { model.edit(note) } }
            if let event = entry.event { Button("Who was there", systemImage: "person.2") { navigator.event = OpenedEvent(id: event) } }
            if let entity = entry.entity { Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(entity) } } }
        }
        .task(id: entry.conversation) { if let conversation = entry.conversation { topics = await model.topics(of: conversation) } }
    }
}

// MARK: A list with someone beside it

private struct NotesColumns: View {
    @Environment(AppModel.self) private var model
    @State private var filter = NotesFilter.atStart
    @State private var everything = Everything()
    /// The note or the entry that was picked, and whose it is.
    @State private var picked: (id: String, person: EntityID)?

    var body: some View {
        let notes = model.notes(matching: filter.words)
        let isEverything = filter.showsEverything && filter.words.isEmpty
        let shown = picked.flatMap { one in model.graph.resolve(one.person).map { (id: one.id, person: $0) } } ?? notes.first.map { (id: $0.id.rawValue, person: $0.person) }
        HStack(spacing: 0) {
            ListColumn {
                NotesHeader(filter: $filter).padding(.bottom, Theme.fit(6, iPad: 6, mac: 5))
                if isEverything {
                    EverythingRows(everything: $everything) { entry in EntryRow(entry: entry, isSelected: entry.id == picked?.id) { picked = (entry.id, $0) }.padding(.horizontal, -7).padding(.bottom, 2) }
                } else {
                    if notes.isEmpty { Text(filter.words.isEmpty ? "What you write shows here" : "No results").foregroundStyle(Theme.muted).padding(.top, 14) }
                    ForEach(notes) { note in row(note, isSelected: note.id.rawValue == shown?.id) }
                }
            }
            if let person = shown?.person ?? model.daily.current?.id { PersonPage(id: person).id(person).frame(maxWidth: .infinity) } else {
                ContentUnavailableView("No notes yet", systemImage: "note.text").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.modifier(LoadsEverything(everything: $everything, filter: filter))
    }

    private func row(_ note: Note, isSelected: Bool) -> some View {
        let days = model.phrases.days(from: note.date, to: model.now)
        return Button { picked = (note.id.rawValue, note.person) } label: {
            HStack(alignment: .top, spacing: Theme.fit(11, iPad: 11, mac: 9)) {
                NoteFaces(note: note, size: Theme.fit(38, iPad: 38, mac: 32))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(model.graph.names(of: note)).fontWeight(.semibold).foregroundStyle(Theme.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(days <= 1 ? model.phrases.ago(note.date) : model.phrases.short(note.date)).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).fixedSize()
                    }
                    Text(filter.words.isEmpty ? AttributedString(note.plain) : marked(note.plain, filter.words)).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
                }.font(.system(size: Theme.text))
            }
            .padding(.horizontal, 8).padding(.vertical, Theme.fit(8, iPad: 8, mac: 6))
            .background(isSelected ? Theme.hue(note.person).tint : .clear, in: .rect(cornerRadius: Theme.innerRadius)).contentShape(.rect)
            .padding(.horizontal, -8)
        }.buttonStyle(.plain).noteMenu(note).accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: Kinds and days

extension TimelineEntry.Kind {
    static let filters: [(TimelineEntry.Kind?, String)] = [(nil, "All"), (.note, "Notes"), (.messages, "Messages"), (.met, "Met"), (.call, "Calls"), (.email, "Email")]

    var symbol: String {
        switch self {
        case .messages: "bubble.left"
        case .met: "person.2"
        case .call: "phone"
        case .email: "envelope"
        case .note: "note.text"
        }
    }
}

struct TimelineDay: Identifiable {
    /// "Yesterday" or "Tuesday 1 December", which no other day has.
    let title: String
    var entries: [TimelineEntry]
    var id: String { title }
}

extension [TimelineEntry] {
    /// The entries are newest first already.
    func byDay(_ phrases: Phrases) -> [TimelineDay] {
        var days: [TimelineDay] = []
        for entry in self {
            let title = phrases.day(entry.date)
            if days.last?.title == title { days[days.count - 1].entries.append(entry) } else { days.append(TimelineDay(title: title, entries: [entry])) }
        }
        return days
    }
}
