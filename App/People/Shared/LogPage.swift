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
    /// Whether a row fits on one line.
    @State private var isWide = AppModel.isMac
    /// Whether the days fit beside their rows.
    @State private var hasDaysBeside = AppModel.isMac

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
                Chips(options: TimelineEntry.Kind.filters, selection: $kind).padding(.top, Theme.fit(12, iPad: 10, mac: 8))
                if hasLoaded, timeline.entries.isEmpty { Text("Nothing yet").foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 22) }
                let days = timeline.entries.byDay(model.phrases)
                if hasDaysBeside {
                    if !days.isEmpty { oneCard(days) }
                } else {
                    ForEach(days) { day in
                        SectionTitle(day.title)
                        Card { ForEach(day.entries) { LogRow(entry: $0, isOnOneLine: isWide) } }
                    }
                }
                if timeline.hasMore {
                    // Once more after each load, for as long as it's in sight.
                    ProgressView().frame(maxWidth: .infinity).padding(20).task(id: timeline.entries.count) { limit = timeline.entries.count + Self.page }
                }
            }
            .pagePadding()
        }
        .background(Theme.page)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { (isWide, hasDaysBeside) = (Theme.isDense && $0 >= 500, Theme.isDense && $0 >= 700) }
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

    /// Every day in one card, with its name at the left, like the letters in
    /// the People list.
    private func oneCard(_ days: [TimelineDay]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(days) { day in
                HStack(alignment: .top, spacing: 0) {
                    Text(day.shortTitle).font(.system(size: Theme.fit(14, iPad: 14, mac: 12), weight: .bold)).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: Theme.fit(126, iPad: 126, mac: 108), height: LogRow.height, alignment: .leading).padding(.leading, 14)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) { ForEach(day.entries) { LogRow(entry: $0, isOnOneLine: true) } }
                }
                .padding(.vertical, 2)
                .overlay(alignment: .top) { if day.id != days.first?.id { Theme.line.frame(height: 1).padding(.horizontal, 12) } }
            }
        }.padding(.vertical, Theme.fit(6, iPad: 5, mac: 4)).onCard(hasShadow: false).padding(.top, 10)
    }
}

struct LogRow: View {
    let entry: TimelineEntry
    var isOnOneLine = false
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var topics: String?

    var body: some View {
        Button {
            if let event = entry.event { navigator.event = OpenedEvent(id: event) } else { navigator.open(.subject(entry.subject)) }
        } label: {
            Group { if isOnOneLine { oneLine } else { twoLines } }
                .padding(.horizontal, 14).padding(.vertical, isOnOneLine ? 0 : Theme.fit(9, iPad: 7, mac: 5)).frame(height: isOnOneLine ? Self.height : nil).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let entity = entry.entity { Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(entity) } } }
        }
        .task(id: entry.conversation) { if let conversation = entry.conversation { topics = await model.topics(of: conversation) } }
    }

    /// Of a row on one line.
    static let height: CGFloat = Theme.fit(44, iPad: 40, mac: 28)

    private var oneLine: some View {
        HStack(spacing: 10) {
            avatar(Theme.fit(40, iPad: 28, mac: 22))
            Text(entry.name).fontWeight(.semibold).foregroundStyle(Theme.ink).frame(width: Theme.fit(150, iPad: 160, mac: 140), alignment: .leading)
            Text(detail).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
            amount
        }.lineLimit(1)
    }

    private var twoLines: some View {
        HStack(alignment: .top, spacing: 12) {
            avatar(Theme.fit(40, iPad: 34, mac: 30))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.name).fontWeight(.semibold).foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                    amount
                }.lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).lineLimit(1) }
            }
        }
    }

    private var amount: some View {
        Label(entry.amount, systemImage: entry.kind.symbol).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).layoutPriority(1)
    }

    private var detail: String { (topics.map(sentence) ?? entry.detail).replacingOccurrences(of: "\n", with: " ") }

    @ViewBuilder private func avatar(_ size: CGFloat) -> some View {
        if case let .person(id) = entry.subject, let person = model.graph.person(id) { Avatar(person, size: size) } else { Avatar(initials: "?", hue: .grey, size: size) }
    }
}

extension TimelineEntry.Kind {
    static let filters: [(TimelineEntry.Kind?, String)] = [(nil, "All"), (.note, "Notes"), (.messages, "Messages"), (.met, "Met"), (.call, "Calls"), (.email, "Email")]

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
    /// "Tue Dec 1"
    let shortTitle: String
    var entries: [TimelineEntry]
    var id: String { title }
}

extension [TimelineEntry] {
    /// The entries are newest first already.
    func byDay(_ phrases: Phrases) -> [TimelineDay] {
        var days: [TimelineDay] = []
        for entry in self {
            let title = phrases.day(entry.date)
            if days.last?.title == title { days[days.count - 1].entries.append(entry) } else { days.append(TimelineDay(title: title, shortTitle: phrases.shortDay(entry.date), entries: [entry])) }
        }
        return days
    }
}
