import PeopleKit
import SwiftUI

/// Everything between you and one person, by month.
struct HistorySection: View {
    let subject: PersonSummary.Subject
    @Binding var sheet: PersonSheet?
    @Binding var conversation: Conversation?
    @Environment(AppModel.self) private var model
    @State private var timeline = Timeline()
    @State private var hasLoaded = false
    /// Few at first, so what comes below stays within reach.
    @State private var limit = 8

    private struct Key: Equatable { var subject: PersonSummary.Subject; var revision: Int; var limit: Int }
    private struct Month: Identifiable { var id: String; var entries: [TimelineEntry] }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if timeline.entries.isEmpty {
                SectionTitle("History")
                Card { Text("No history yet").foregroundStyle(Theme.muted).padding(16) }
            }
            ForEach(months) { month in
                SectionTitle(month.id)
                LazyVStack(spacing: 0) {
                    ForEach(month.entries) { entry in
                        if entry.id != month.entries.first?.id { Theme.line.frame(height: 1) }
                        HistoryRow(entry: entry, sheet: $sheet, conversation: $conversation)
                    }
                }
                .background(Theme.card)
                .clipShape(.rect(cornerRadius: 18))
            }
            if timeline.hasMore {
                Button("Show older") { limit += 40 }.buttonStyle(.pill(.plain, fills: true)).padding(.top, 14)
            }
        }
        .task(id: Key(subject: subject, revision: model.revision, limit: limit)) {
            timeline = await model.timeline(subject, limit: limit)
            #if DEBUG
            // For Scripts/screenshots.sh.
            if !hasLoaded, UserDefaults.standard.bool(forKey: "conversation") {
                conversation = timeline.entries.lazy.compactMap { if case let .conversation(talk) = $0.kind, talk.count > 1 { talk } else { nil } }.first
            }
            hasLoaded = true
            #endif
        }
    }

    private var months: [Month] {
        var result: [Month] = []
        for entry in timeline.entries {
            let name = model.phrases.month(entry.date)
            if result.last?.id == name { result[result.count - 1].entries.append(entry) } else { result.append(Month(id: name, entries: [entry])) }
        }
        return result
    }
}

private struct HistoryRow: View {
    let entry: TimelineEntry
    @Binding var sheet: PersonSheet?
    @Binding var conversation: Conversation?
    @Environment(AppModel.self) private var model
    @State private var topics: String?

    var body: some View {
        if let open = opens {
            Button(action: open) { row }.buttonStyle(.plain).contextMenu { menu }
        } else {
            row.contextMenu { menu }
        }
    }

    private var talk: Conversation? { if case let .conversation(talk) = entry.kind { talk } else { nil } }

    private var opens: (() -> Void)? {
        if let talk { return { conversation = talk } }
        if entry.kind == .note, let note = entry.entity { return { sheet = .note(note) } }
        return nil
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.system(size: AppModel.isMac ? 14 : 16, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(3)
                Text(topics.map { "Talked about \($0)" } ?? entry.detail).font(.system(size: AppModel.isMac ? 13 : 14)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
            Text(model.phrases.days(from: entry.date, to: model.now) == 0 ? "Today" : model.phrases.short(entry.date))
                .font(.system(size: AppModel.isMac ? 13 : 14)).foregroundStyle(Theme.muted)
            if talk != nil { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted).accessibilityHidden(true) }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .task(id: talk) { if let talk { topics = await model.topics(of: talk) } }
    }

    @ViewBuilder private var menu: some View {
        if let entity = entry.entity {
            if entry.kind == .note { Button("Edit note", systemImage: "pencil") { sheet = .note(entity) } }
            Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(entity) } }
        }
        Button("Copy", systemImage: "doc.on.doc") { copyText(entry.title) }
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

extension View {
    /// Opens a conversation: on top of the page on the Mac, as the next page
    /// on the iPhone.
    func opensConversation(_ conversation: Binding<Conversation?>) -> some View {
        #if os(macOS)
        let isOpen = conversation.wrappedValue != nil
        return disabled(isOpen).accessibilityHidden(isOpen).overlay {
            if let open = conversation.wrappedValue { ConversationPage(conversation: open) { conversation.wrappedValue = nil } }
        }
        #else
        return navigationDestination(item: conversation) { ConversationPage(conversation: $0) }
        #endif
    }
}

/// The messages of one day, with a way to the days before and after.
struct ConversationPage: View {
    @State private var conversation: Conversation
    private let close: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var messages: [ConversationMessage] = []
    @State private var earlier: Conversation?
    @State private var later: Conversation?
    @State private var topics: String?

    /// `close` is for places without a back button of their own.
    init(conversation: Conversation, close: (() -> Void)? = nil) {
        _conversation = State(initialValue: conversation)
        self.close = close
    }

    private struct Key: Equatable { var id: String; var revision: Int }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                if let close { BackButton(name, action: close) }
                HStack(alignment: .firstTextBaseline) {
                    Text(model.phrases.full(conversation.day)).font(.system(size: AppModel.isMac ? 20 : 26, weight: .bold)).tracking(-0.4)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                }
                Text(subtitle).font(.system(size: 14)).foregroundStyle(Theme.muted)
                HStack {
                    step(earlier, "chevron.left", "Earlier")
                    Spacer()
                    step(later, "chevron.right", "Later")
                }.padding(.top, 8)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Theme.card)
            Theme.line.frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        let previous = index > 0 ? messages[index - 1] : nil
                        if previous.map({ message.date.timeIntervalSince($0.date) > 15 * 60 }) ?? true {
                            Text(model.phrases.time(message.date)).font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.top, 10)
                        }
                        if let sender = message.sender, sender != previous?.sender {
                            Text(sender).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
                        }
                        bubble(message)
                    }
                }.padding(12)
            }
            .id(conversation.id)
        }
        .foregroundStyle(Theme.ink)
        .background(Theme.page)
        #if os(iOS)
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: Key(id: conversation.id, revision: model.revision)) {
            let page = await model.page(of: conversation)
            guard !Task.isCancelled else { return }
            (messages, earlier, later) = (page.messages, page.earlier, page.later)
            topics = await model.topics(of: conversation)
        }
    }

    private var name: String {
        switch conversation.subject {
        case let .person(id): model.graph.person(id)?.name ?? ""
        case let .unnamed(identity): model.graph.name(of: identity)
        }
    }

    private var subtitle: String {
        let count = "\(messages.count) message\(messages.count == 1 ? "" : "s")"
        let place = conversation.group == nil ? "" : " in \(conversation.groupName ?? "a group")"
        return count + place + (topics.map { "\nTalked about \($0)" } ?? "")
    }

    @ViewBuilder private func step(_ target: Conversation?, _ symbol: String, _ label: String) -> some View {
        if let target {
            Button {
                (conversation, topics) = (target, nil)
            } label: {
                HStack(spacing: 6) {
                    if label == "Earlier" { Image(systemName: symbol) }
                    Text(model.phrases.short(target.day))
                    if label == "Later" { Image(systemName: symbol) }
                }
            }
            .buttonStyle(.pill(.quiet)).accessibilityLabel("\(label), \(model.phrases.long(target.day))")
        }
    }

    private var colour: Color { if case let .person(id) = conversation.subject { Theme.colour(model.graph.resolve(id) ?? id) } else { Theme.sky } }

    private func bubble(_ message: ConversationMessage) -> some View {
        Text(message.text).font(.system(size: AppModel.isMac ? 13 : 16)).textSelection(.enabled)
            .foregroundStyle(message.isOutgoing ? Theme.onColour : Theme.ink)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(message.isOutgoing ? colour : Theme.card, in: .rect(cornerRadius: 16))
            .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
            .padding(message.isOutgoing ? .leading : .trailing, 44)
    }
}
