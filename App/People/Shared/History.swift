import PeopleKit
import SwiftUI

/// Everything with one person, by day, with a search over it.
struct HistoryPage: View {
    let subject: PersonSummary.Subject
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var query = ""
    @State private var kind: TimelineEntry.Kind?
    @State private var timeline = Timeline()
    @State private var limit = Self.page
    @State private var hasLoaded = false
    @State private var opened: Set<String> = []
    @State private var sheet: PersonSheet?

    private static let page = 40
    private struct Key: Equatable { var query: String; var kind: TimelineEntry.Kind?; var limit: Int; var revision: Int }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                #if os(macOS)
                BackButton(navigator.place == .review ? "To review" : "People") { navigator.history = nil }
                // The search goes below a name that doesn't fit beside it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        PageTitle(title: "Everything with \(name)").lineLimit(1)
                        SearchField(prompt: "Search messages and notes", text: $query).frame(width: 260)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        PageTitle(title: "Everything with \(name)")
                        SearchField(prompt: "Search messages and notes", text: $query)
                    }
                }
                #else
                PageTitle(title: "Everything")
                SearchField(prompt: "Search messages and notes", text: $query).padding(.top, 8)
                #endif
                Chips(options: TimelineEntry.Kind.filters, selection: $kind).padding(.top, 12)
                if hasLoaded, timeline.entries.isEmpty { Text(query.isEmpty ? "Nothing yet" : "No results").foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 22) }
                ForEach(timeline.entries.byDay(model.phrases)) { day in
                    SectionTitle(day.title)
                    Card {
                        ForEach(day.entries) { entry in
                            HistoryRow(entry: entry, query: query, isOpen: isOpen(entry), sheet: $sheet)
                        }
                    }
                }
                if timeline.hasMore {
                    ProgressView().frame(maxWidth: .infinity).padding(20).id(timeline.entries.count).onAppear { limit = timeline.entries.count + Self.page }
                }
            }
            .padding(.horizontal, AppModel.isMac ? 28 : 16).padding(.top, AppModel.isMac ? 16 : 0).padding(.bottom, 28)
        }
        .background(Theme.page)
        .background { if case let .person(id) = subject, let person = model.graph.person(id) { Color.clear.modifier(PersonSheets(sheet: $sheet, person: person)) } }
        #if os(iOS)
        .scrollDismissesKeyboard(.immediately)
        #endif
        .task(id: Key(query: query, kind: kind, limit: limit, revision: model.revision)) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            let found = await model.timeline(subject, kind: kind, matching: query, limit: limit)
            guard !Task.isCancelled else { return }
            #if DEBUG
            // For Scripts/screenshots.sh.
            if !hasLoaded, UserDefaults.standard.bool(forKey: "history"), let first = found.entries.first(where: { $0.conversation != nil }) { opened.insert(first.id) }
            #endif
            (timeline, hasLoaded) = (found, true)
        }
        .onChange(of: query) { (limit, opened) = (Self.page, []) }
        .onChange(of: kind) { limit = Self.page }
    }

    private var name: String {
        switch subject {
        case let .person(id): model.graph.person(id)?.name ?? ""
        case let .unnamed(identity): model.graph.name(of: identity)
        }
    }

    /// Search results are open from the start, so a tap closes them.
    private func isOpen(_ entry: TimelineEntry) -> Binding<Bool> {
        .init(get: { opened.contains(entry.id) == query.isEmpty }, set: { _ in opened.formSymmetricDifference([entry.id]) })
    }
}

private struct HistoryRow: View {
    let entry: TimelineEntry
    let query: String
    @Binding var isOpen: Bool
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var topics: String?
    @State private var messages: [ConversationMessage] = []

    private struct Key: Equatable { var isOpen: Bool; var query: String; var conversation: Conversation?; var revision: Int }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if entry.conversation != nil {
                Button { isOpen.toggle() } label: { row }.buttonStyle(.plain).accessibilityValue(isOpen ? "Open" : "Closed")
            } else if let entity = entry.entity, entity.kind == .note {
                Button { sheet = .note(entity) } label: { row }.buttonStyle(.plain)
            } else if let event = entry.event {
                Button { navigator.event = OpenedEvent(id: event) } label: { row }.buttonStyle(.plain)
            } else { row }
            if isOpen, entry.conversation != nil { transcript }
        }
        .contextMenu {
            if let entity = entry.entity {
                if entity.kind == .note { Button("Edit note", systemImage: "pencil") { sheet = .note(entity) } }
                Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(entity) } }
            }
            Button("Copy", systemImage: "doc.on.doc") { copyText(entry.detail) }
        }
        .task(id: entry.conversation) { if let conversation = entry.conversation, query.isEmpty { topics = await model.topics(of: conversation) } }
        .task(id: Key(isOpen: isOpen, query: query, conversation: entry.conversation, revision: model.revision)) {
            guard isOpen, let conversation = entry.conversation else { return }
            let found = await model.messages(in: conversation, matching: query)
            if !Task.isCancelled { messages = found }
        }
    }

    private var row: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label(entry.amount, systemImage: entry.kind.symbol).fontWeight(.semibold).foregroundStyle(Theme.ink)
                let detail = topics.map(sentence) ?? entry.detail
                if !detail.isEmpty { Text(detail).foregroundStyle(Theme.muted).lineLimit(entry.conversation == nil ? nil : 2) }
            }
            Spacer(minLength: 0)
            if entry.conversation != nil {
                Image(systemName: "chevron.right").fontWeight(.semibold).foregroundStyle(Theme.ink).rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
            }
        }
        .font(.system(size: AppModel.isMac ? 14 : 16))
        .padding(.horizontal, 16).padding(.vertical, 11)
        .contentShape(.rect)
    }

    private var transcript: some View {
        LazyVStack(spacing: 4) {
            ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                let previous = index > 0 ? messages[index - 1] : nil
                if previous.map({ message.date.timeIntervalSince($0.date) > 15 * 60 }) ?? true {
                    Text(model.phrases.time(message.date)).font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.top, 8)
                }
                if let sender = message.sender, sender != previous?.sender {
                    Text(sender).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
                }
                bubble(message)
            }
        }.padding(.horizontal, 12).padding(.bottom, 14)
    }

    private var hue: Hue { if case let .person(id) = entry.subject { Theme.hue(model.graph.resolve(id) ?? id) } else { .plum } }

    private func bubble(_ message: ConversationMessage) -> some View {
        Text(marked(message.text, query)).font(.system(size: AppModel.isMac ? 13 : 16)).textSelection(.enabled)
            .foregroundStyle(message.isOutgoing ? hue.ink : Theme.ink)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(message.isOutgoing ? hue.tint : Theme.quiet, in: .rect(cornerRadius: 18))
            .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
            .padding(message.isOutgoing ? .leading : .trailing, 44)
    }
}

func copyText(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}
