import PeopleKit
import SwiftUI

/// Everything with everyone, day by day.
struct LogPage: View {
    @Environment(AppModel.self) private var model
    @State private var kind: TimelineEntry.Kind?
    @State private var timeline = Timeline()
    @State private var limit = Self.page
    @State private var hasLoaded = false
    @State private var isAdding = false

    private static let page = 60
    private struct Key: Equatable { var kind: TimelineEntry.Kind?; var limit: Int; var revision: Int }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    PageTitle(title: "Log")
                    #if os(macOS)
                    Button("Log interaction") { isAdding = true }.buttonStyle(.pill()).keyboardShortcut("l")
                    #else
                    RoundButton("Log interaction", symbol: "plus") { isAdding = true }
                    #endif
                }
                Chips(options: TimelineEntry.Kind.filters, selection: $kind).padding(.top, 12)
                if hasLoaded, timeline.entries.isEmpty { Text("Nothing yet").foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 22) }
                ForEach(timeline.entries.byDay(model.phrases)) { day in
                    SectionTitle(day.title)
                    Card { ForEach(day.entries) { LogRow(entry: $0) } }
                }
                if timeline.hasMore {
                    ProgressView().frame(maxWidth: .infinity).padding(20).id(timeline.entries.count).onAppear { limit = timeline.entries.count + Self.page }
                }
            }
            .padding(.horizontal, AppModel.isMac ? 28 : 16).padding(.top, AppModel.isMac ? 24 : 16).padding(.bottom, 28)
        }
        .background(Theme.page)
        .task(id: Key(kind: kind, limit: limit, revision: model.revision)) {
            let found = await model.log(kind, limit: limit)
            if !Task.isCancelled { (timeline, hasLoaded) = (found, true) }
        }
        .onChange(of: kind) { limit = Self.page }
        .sheet(isPresented: $isAdding) { LogEditor() }
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "adding") { isAdding = true } }
        #endif
    }
}

struct LogRow: View {
    let entry: TimelineEntry
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var topics: String?

    var body: some View {
        Button {
            if let event = entry.event { navigator.event = OpenedEvent(id: event) } else { navigator.open(.subject(entry.subject)) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                avatar
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(entry.name).fontWeight(.semibold).foregroundStyle(Theme.ink)
                        Spacer(minLength: 0)
                        Label(entry.amount, systemImage: entry.kind.symbol).font(.system(size: 14)).foregroundStyle(Theme.muted).layoutPriority(1)
                    }.lineLimit(1)
                    if !detail.isEmpty { Text(detail).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(1) }
                }
            }.padding(.horizontal, 14).padding(.vertical, 9).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let entity = entry.entity { Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(entity) } } }
        }
        .task(id: entry.conversation) { if let conversation = entry.conversation { topics = await model.topics(of: conversation) } }
    }

    private var detail: String { (topics.map(sentence) ?? entry.detail).replacingOccurrences(of: "\n", with: " ") }

    @ViewBuilder private var avatar: some View {
        if case let .person(id) = entry.subject, let person = model.graph.person(id) { Avatar(person, size: 40) } else { Avatar(initials: "?", hue: .grey, size: 40) }
    }
}

extension TimelineEntry.Kind {
    static let filters: [(TimelineEntry.Kind?, String)] = [(nil, "All"), (.messages, "Messages"), (.met, "Met"), (.call, "Calls"), (.email, "Email")]

    var symbol: String {
        switch self {
        case .messages: "bubble.left"
        case .met: "cup.and.saucer"
        case .call: "phone"
        case .email: "envelope"
        case .note: "pencil"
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

/// Records contact that no source sees.
struct LogEditor: View {
    /// Nil to choose someone first.
    var person: Person?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: EntityID?
    @State private var isPicking = false
    @State private var channel = Channel.inPerson
    @State private var date = Date()
    @State private var text = ""

    private static let suggestions = 5

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Log interaction").font(.system(size: 26, weight: .bold)).tracking(-0.2).padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
                    if person == nil { who }
                    SectionTitle("How")
                    Chips(options: [(Channel.inPerson, "Met"), (.phone, "Call"), (.message, "Message"), (.email, "Email")], selection: $channel)
                    SectionTitle("When")
                    HStack(spacing: 6) {
                        day("Today", 0)
                        day("Yesterday", -1)
                        DatePicker("Day", selection: $date, in: ...model.now, displayedComponents: .date).labelsHidden()
                    }
                    SectionTitle("Note")
                    TextField("Note", text: $text, prompt: Text("Optional").foregroundStyle(Theme.muted), axis: .vertical).textFieldStyle(.plain).lineLimit(3...8)
                        .padding(14).background(Theme.card, in: .rect(cornerRadius: 16))
                }.padding(20)
            }
            HStack(spacing: 8) {
                Button("Cancel") { dismiss() }.buttonStyle(.pill(.plain, fills: true)).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.pill(fills: true)).keyboardShortcut(.defaultAction).disabled(target == nil)
            }.padding(20)
        }
        .foregroundStyle(Theme.ink)
        .background(Theme.page)
        #if os(macOS)
        .frame(width: 460, height: person == nil ? 660 : 500)
        #else
        .presentationDetents([.fraction(0.85), .large]).presentationSizing(FormSizing())
        #endif
        .onAppear { date = model.now }
        .sheet(isPresented: $isPicking) { PersonPicker(title: "Who") { chosen = $0 } }
    }

    private var target: EntityID? { person?.id ?? chosen }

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
        guard let target else { return }
        model.perform { try model.store.addNote(text.trimmingCharacters(in: .whitespacesAndNewlines), about: target, on: min(date, model.now), channel: channel) }
        dismiss()
    }
}
