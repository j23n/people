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
        .sheet(isPresented: $isAdding) { NoteEditor(channel: .inPerson) }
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
    static let filters: [(TimelineEntry.Kind?, String)] = [(nil, "All"), (.messages, "Messages"), (.met, "Met"), (.call, "Calls"), (.email, "Email"), (.note, "Notes")]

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
