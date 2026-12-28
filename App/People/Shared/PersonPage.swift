import PeopleKit
import SwiftUI

/// Everything about someone: what to do next, what you wrote, the latest
/// between you, and how to reach them.
struct PersonPage: View {
    let id: EntityID
    /// Why they are up today, where that is why the page is open.
    var pick: Daily.Pick?
    @Environment(AppModel.self) private var model
    @State private var nudges: [Nudge] = []
    @State private var sheet: PersonSheet?
    /// Whether there is room for two columns.
    @State private var isWide = AppModel.isMac

    private static let side: CGFloat = Theme.fit(300, iPad: 290, mac: 270)
    /// How wide a page with two columns gets.
    private static let most: CGFloat = 1120
    private static let gap: CGFloat = Theme.fit(12, iPad: 12, mac: 12)

    var body: some View {
        if let person = model.graph.person(id) {
            page(person)
                .modifier(PersonSheets(sheet: $sheet, person: person))
                .task(id: Reload(id: id, revision: model.revision)) { await load() }
                #if os(iOS)
                .toolbar { if !Theme.isDense { ToolbarItem(placement: .topBarTrailing) { PersonMenu(person: person, sheet: $sheet, isInToolbar: true) } } }
                #endif
                #if DEBUG
                // For Scripts/screenshots.sh.
                .onAppear {
                    if UserDefaults.standard.bool(forKey: "remind") { sheet = .remind }
                    guard UserDefaults.standard.bool(forKey: "answer") else { return }
                    for item in model.matches { if case let .knownName(identity, _, match) = item, match.id == id { model.link(identity, to: match, answering: item) } }
                }
                #endif
        } else {
            ContentUnavailableView("Person not found", systemImage: "person")
        }
    }

    private func page(_ person: Person) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                PersonHeader(person: person, pick: pick, isWide: isWide, sheet: $sheet)
                Group {
                    if isWide {
                        HStack(alignment: .top, spacing: Self.gap) {
                            VStack(spacing: Self.gap) {
                                WriteBox(person: person)
                                questions(person)
                                StoryCard(person: person)
                            }.frame(maxWidth: .infinity)
                            VStack(spacing: Self.gap) {
                                next(person)
                                rest(person)
                            }.frame(width: Self.side)
                        }.frame(maxWidth: Self.most)
                    } else {
                        VStack(spacing: Self.gap) {
                            questions(person)
                            next(person)
                            StoryCard(person: person)
                            rest(person)
                        }.frame(maxWidth: 640)
                    }
                }
                .padding(.horizontal, Theme.margin).padding(.vertical, Theme.fit(14, iPad: 16, mac: 16))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        #if DEBUG
        // For Scripts/screenshots.sh.
        .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "end") ? .bottom : nil)
        #endif
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { isWide = $0 >= Theme.fit(900, iPad: 700, mac: 640) }
        .background(Theme.page)
        .colouredTop()
    }

    /// What the app would like to know.
    @ViewBuilder private func questions(_ person: Person) -> some View { PersonQuestions(person: person) }
    private func next(_ person: Person) -> some View { NextCards(person: person, nudges: nudges.filter { $0.id != pick?.nudge.id || [.plan, .promise, .remembrance].contains($0.kind) }, sheet: $sheet) }

    @ViewBuilder private func rest(_ person: Person) -> some View {
        PersonSection("Contact", action: ("Edit", { sheet = .details })) { PersonDetails(person: person) }
        MonthsInTouch(person: person)
        WrittenTogether(person: person)
        PersonSection("Groups") { GroupPills(person: person) }
        PersonSection("Reminders", action: ("Add", { sheet = .remind })) { ReminderOptions(person: person) }
    }

    private struct Reload: Equatable { var id: EntityID; var revision: Int }

    private func load() async {
        let store = model.store, now = model.now, id = id
        if let result = await Task.detached(operation: { try? store.nudges(id, now: now) }).value { nudges = result.current }
    }
}

/// Someone beside the table: only what helps to get in touch.
struct PersonPanel: View {
    let id: EntityID
    let width: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var nudges: [Nudge] = []
    @State private var sheet: PersonSheet?

    static func width(beside page: CGFloat) -> CGFloat { min(330, max(AppModel.isMac ? 280 : 310, page * 0.24)) }
    private static let entries = 4

    var body: some View {
        if let person = model.graph.person(id) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.fit(14, iPad: 12, mac: 10)) {
                    header(person)
                    PersonQuestions(person: person).environment(\.isInColumn, true)
                    ForEach(nudges.filter { $0.kind != .keepInTouch }) { NudgeCard(nudge: $0, isTinted: true, sheet: $sheet) }
                    VStack(alignment: .leading, spacing: 0) {
                        PanelNotes(person: person)
                        let coming = model.coming(for: person.id)
                        if !coming.isEmpty {
                            PersonSection("Reminders", action: ("Add", { sheet = .remind })) {
                                VStack(alignment: .leading, spacing: Theme.fit(10, iPad: 9, mac: 7)) { ForEach(coming) { ReminderText(reminder: $0, sheet: $sheet) } }
                            }
                        }
                        BetweenYou(subject: .person(person.id), limit: Self.entries)
                        PersonSection("Contact", action: ("Edit", { sheet = .details })) { PersonDetails(person: person) }
                    }
                    Button("Open page") { navigator.open(.page(person.id)) }.buttonStyle(.pill(.quiet, fills: true)).padding(.top, 6)
                }
                .padding(.horizontal, Theme.fit(20, iPad: 20, mac: 18)).padding(.top, Theme.fit(20, iPad: 16, mac: 20)).padding(.bottom, 24)
            }
            .environment(\.isInColumn, true)
            .background(Theme.card)
            .overlay(alignment: .leading) { Theme.line.frame(width: 1).ignoresSafeArea() }
            .frame(width: width)
            .modifier(PersonSheets(sheet: $sheet, person: person))
            .task(id: Reload(id: id, revision: model.revision)) {
                let store = model.store, now = model.now, id = id
                if let result = await Task.detached(operation: { try? store.nudges(id, now: now) }).value { nudges = result.current }
            }
        }
    }

    private struct Reload: Equatable { var id: EntityID; var revision: Int }

    @ViewBuilder private func header(_ person: Person) -> some View {
        let hue = Theme.hue(person.id)
        HStack(spacing: Theme.fit(14, iPad: 14, mac: 12)) {
            RingAvatar(person, in: model, size: Theme.fit(76, iPad: 68, mac: 60))
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name).font(.system(size: Theme.fit(21, iPad: 20, mac: 17), weight: .bold)).tracking(-0.2).foregroundStyle(Theme.ink).lineLimit(2).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                Text(person.deathday.map(model.phrases.died) ?? person.about ?? model.phrases.inTouch(model.summary(person.id)?.lastContact)).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).lineLimit(2)
            }.frame(maxWidth: .infinity, alignment: .leading)
            PersonMenu(person: person, sheet: $sheet)
        }
        if !person.hasDied {
            HStack(spacing: 8) {
                Button("Message", systemImage: "bubble.left") { sheet = .message }.buttonStyle(.pill(.filled(hue), fills: true)).reachPopover(.message, person: person, sheet: $sheet)
                Button("Call", systemImage: "phone") { sheet = .call }.buttonStyle(.pill(.tinted(hue), fills: true)).reachPopover(.call, person: person, sheet: $sheet)
            }
        }
        CirclePill(person: person, weight: .plain, fills: true)
    }
}

extension Person {
    var role: String? {
        let parts = [jobTitle, organisation == name ? nil : organisation].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    /// Who they are, in a line.
    var about: String? { role ?? from }
}

extension Phrases {
    /// "In touch 3 weeks ago"
    func inTouch(_ last: LastContact?) -> String { last.map { "In touch \(ago($0.date).lowercased())" } ?? "Not in touch yet" }

    /// "7 months since you talked. You wanted every 2 months."
    func reason(_ nudge: Nudge, _ person: Person) -> String {
        if nudge.kind == .keepInTouch, let days = person.intervalDays { return "\(nudge.detail). You wanted \(every(days: days))." }
        return "\(nudge.title). \(nudge.detail)."
    }
}

// MARK: The top

private struct PersonHeader: View {
    let person: Person
    let pick: Daily.Pick?
    let isWide: Bool
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    private var hue: Hue { Theme.hue(person.id) }
    /// Someone to get in touch with today.
    private var open: Nudge? { pick.flatMap { $0.state == .open ? $0.nudge : nil } }

    var body: some View {
        Group {
            if isWide {
                HStack(alignment: .center, spacing: 16) {
                    who
                    VStack(alignment: .trailing, spacing: 8) {
                        HStack(spacing: 8) { buttons }
                        HStack(spacing: 8) {
                            CirclePill(person: person, weight: .raised(hue))
                            PersonMenu(person: person, sheet: $sheet, hue: hue)
                        }
                    }.fixedSize()
                }.frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: Theme.fit(12, iPad: 12, mac: 10)) {
                    HStack(spacing: 0) {
                        who
                        if Theme.isDense { PersonMenu(person: person, sheet: $sheet, hue: hue) }
                    }
                    CirclePill(person: person, weight: .raised(hue), fills: true)
                    HStack(spacing: 8) { buttons }
                }.frame(maxWidth: 640).frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, Theme.margin)
        .pageHeader(hue)
    }

    private var who: some View {
        HStack(spacing: Theme.fit(14, iPad: 16, mac: 16)) {
            RingAvatar(person, in: model, size: Theme.fit(98, iPad: 88, mac: 80), track: Theme.raised)
            VStack(alignment: .leading, spacing: 3) {
                Text(person.name).font(.system(size: Theme.fit(27, iPad: 25, mac: 23), weight: .bold)).tracking(-0.3).lineLimit(3).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
                if let about = person.about { Text(about).font(.system(size: Theme.text)).lineLimit(2) }
                Text(open.map { model.phrases.reason($0, person) } ?? person.deathday.map(model.phrases.died) ?? model.phrases.inTouch(model.summary(person.id)?.lastContact))
                    .font(.system(size: Theme.text, weight: isWide || open != nil ? .semibold : .regular)).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var buttons: some View {
        let callsFirst = open?.kind == .keepInTouch
        if !person.hasDied {
            if callsFirst { call(.filled(hue)) }
            Button("Message", systemImage: "bubble.left") { sheet = .message }.buttonStyle(.pill(callsFirst ? .raised(hue) : .filled(hue), fills: !isWide, padding: Self.padding)).fixedSize(horizontal: isWide, vertical: false).reachPopover(.message, person: person, sheet: $sheet)
            if !callsFirst { call(.raised(hue)) }
        }
        if let open {
            Button("Not today") { model.perform { try model.store.dismiss(open, until: model.tomorrow, at: model.now) } }.buttonStyle(.pill(.raised(hue), fills: !isWide, padding: Self.padding)).fixedSize(horizontal: isWide, vertical: false)
        } else if !isWide || person.hasDied {
            Button("Note", systemImage: "pencil") { model.write(about: person.id) }.buttonStyle(.pill(.raised(hue), fills: true, padding: Self.padding))
        }
    }

    private static let padding: CGFloat = Theme.fit(8, iPad: 14, mac: 12)

    private func call(_ weight: PillStyle.Weight) -> some View {
        Button("Call", systemImage: "phone") { sheet = .call }.buttonStyle(.pill(weight, fills: !isWide, padding: Self.padding)).fixedSize(horizontal: isWide, vertical: false).reachPopover(.call, person: person, sheet: $sheet)
    }
}

extension View {
    /// The top of a page about one person, in their colour up to the edges.
    func pageHeader(_ hue: Hue, width: CGFloat? = nil) -> some View {
        let radius: CGFloat = Theme.fit(32, iPad: 0, mac: 0)
        return self.foregroundStyle(hue.ink)
            .frame(maxWidth: width ?? .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.bottom, Theme.fit(18, iPad: 16, mac: 14)).padding(.top, Theme.fit(112, iPad: 84, mac: 16))
            .background(hue.tint, in: .rect(bottomLeadingRadius: radius, bottomTrailingRadius: radius))
    }

    /// Lets a page's header reach the top of the iPhone's screen.
    func colouredTop() -> some View { modifier(ColouredTop()) }
}

/// iOS fades out what is under the status bar. That would wash out the header,
/// so the fade waits until the page has scrolled.
private struct ColouredTop: ViewModifier {
    @State private var isAtTop = true

    func body(content: Content) -> some View {
        content
            .ignoresSafeArea(edges: AppModel.isMac ? [] : .top)
            .scrollEdgeEffectHidden(!AppModel.isMac && isAtTop, for: .top)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 40 } action: { _, isNow in isAtTop = isNow }
    }
}

/// What is seldom needed.
private struct PersonMenu: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    var hue = Hue.plum
    /// iOS draws the button in a toolbar.
    var isInToolbar = false
    @Environment(AppModel.self) private var model

    private static let size: CGFloat = Theme.fit(44, iPad: 38, mac: 28)

    var body: some View {
        let menu = Menu {
            Button("Write a note", systemImage: "pencil") { model.write(about: person.id) }
            Button("Remind me…", systemImage: "bell") { sheet = .remind }
            Button("Edit details", systemImage: "person.text.rectangle") { sheet = .details }
            Button("Merge with…", systemImage: "arrow.triangle.merge") { sheet = .merge }
            ForEach(person.members.filter { $0 != person.id }, id: \.self) { member in
                Button("Undo merge", systemImage: "arrow.uturn.backward") { model.perform { try model.store.separate(member) } }
            }
            Button("Delete…", systemImage: "trash", role: .destructive) { sheet = .delete }
        } label: {
            if isInToolbar { Image(systemName: "ellipsis") } else {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(hue.ink)
                    .frame(width: Self.size, height: Self.size).background(hue.ink == Hue.plum.ink ? Hue.plum.tint : Theme.raised, in: .circle).contentShape(.circle)
            }
        }
        if isInToolbar { menu.accessibilityLabel("More") } else {
            menu.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
        }
    }
}

// MARK: Sections

/// A part of someone's page: a card of its own, or in a column a part between
/// two lines.
struct PersonSection<Content: View>: View {
    let title: String
    let action: (title: String, perform: () -> Void)?
    @ViewBuilder let content: Content
    @Environment(\.isInColumn) private var isInColumn

    init(_ title: String, action: (String, () -> Void)? = nil, @ViewBuilder content: () -> Content) {
        (self.title, self.action, self.content) = (title, action.map { (title: $0.0, perform: $0.1) }, content())
    }

    var body: some View {
        if isInColumn { parts(isInColumn: true) } else {
            // What is on the card looks as on a column, but not the card itself.
            parts(isInColumn: false).environment(\.isInColumn, true).padding(Theme.fit(16, iPad: 14, mac: 12)).onCard()
        }
    }

    private func parts(isInColumn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, isInColumn ? Theme.fit(20, iPad: 16, mac: 14) : 0).padding(.bottom, SectionTitle.bottom)
                .overlay(alignment: .bottomTrailing) {
                    if let action {
                        Button(action: action.perform) {
                            Text(action.title).font(.system(size: Theme.small, weight: .semibold)).foregroundStyle(Theme.accent)
                                .frame(height: Theme.fit(21, iPad: 20, mac: 17) + 2 * SectionTitle.bottom).contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                }
                .overlay(alignment: .top) { if isInColumn { Theme.line.frame(height: 1) } }
            content
        }
        .padding(.bottom, isInColumn ? Theme.fit(14, iPad: 12, mac: 10) : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the app would like to know about someone.
struct PersonQuestions: View {
    let person: Person
    @Environment(AppModel.self) private var model

    var body: some View {
        ReachOutcome(person: person)
        ForEach(model.standing.filter { $0.contact != nil && $0.addition.flatMap { model.graph.resolve($0.person) } == person.id }) { AnsweredCard(decision: $0) }
        if let leftover = model.contacts.leftovers[person.id] { LeftoverCard(person: person, leftover: leftover) }
    }
}

/// What comes next with someone.
private struct NextCards: View {
    let person: Person
    let nudges: [Nudge]
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    var body: some View {
        // How long it has been is at the top already.
        ForEach(nudges.filter { $0.kind != .keepInTouch }) { NudgeCard(nudge: $0, sheet: $sheet) }
        ForEach(model.coming(for: person.id)) { reminder in
            HStack(spacing: 12) {
                ReminderText(reminder: reminder, sheet: $sheet)
                Button("Done") { model.perform { try model.store.finish(reminder.id, at: model.now) } }.buttonStyle(.pill(.tinted(Theme.hue(person.id))))
            }
            .font(.system(size: Theme.text)).padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12).onCard()
            .contextMenu {
                Button("Change", systemImage: "pencil") { sheet = .reminder(reminder) }
                Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(reminder.id) } }
            }
        }
    }
}

/// What a reminder is about, and when. It opens to be changed.
private struct ReminderText: View {
    let reminder: Reminder
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { sheet = .reminder(reminder) } label: {
            TwoLines(title: reminder.title, detail: model.phrases.ahead(reminder.date)).font(.system(size: Theme.text)).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityHint("Changes the reminder")
    }
}

/// What is always good to know about someone, and then everything by day.
private struct StoryCard: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var entries: [TimelineEntry] = []
    @State private var summary: String?
    @State private var hasLoaded = false

    private static let limit = 14
    private struct Key: Equatable { var id: EntityID; var revision: Int }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GoodToKnow(person: person)
            Theme.line.frame(height: 1).padding(.vertical, Theme.fit(14, iPad: 14, mac: 12))
            if let summary {
                part("Lately") { Text(summary).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true) }
            }
            if hasLoaded, entries.isEmpty { Text("Nothing yet").foregroundStyle(Theme.muted) }
            ForEach(entries.byDay(model.phrases)) { day in
                part(day.title) { ForEach(day.entries) { StoryRow(entry: $0, person: person) } }
            }
            if !entries.isEmpty {
                Button("See everything") { navigator.open(.history(.person(person.id))) }.buttonStyle(.plain).font(.system(size: Theme.text, weight: .semibold)).foregroundStyle(Theme.accent)
            }
        }
        .font(.system(size: Theme.fit(16, iPad: 15, mac: 13)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.fit(18, iPad: 16, mac: 14))
        .onCard()
        .task(id: Key(id: person.id, revision: model.revision)) {
            let subject = PersonSummary.Subject.person(person.id)
            let latest = await model.timeline(subject, kind: nil, matching: "", limit: Self.limit)
            // Many messages would push the notes out.
            let notes = await model.timeline(subject, kind: .note, matching: "", limit: Self.limit)
            guard !Task.isCancelled else { return }
            let known = Set(latest.entries.map(\.id))
            entries = (latest.entries + notes.entries.filter { !known.contains($0.id) }).sorted { ($0.date, $0.id) > ($1.date, $1.id) }
            hasLoaded = true
            let found = await model.summary(of: subject)
            if !Task.isCancelled { summary = found }
        }
    }

    private func part(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.fit(5, iPad: 4, mac: 3)) {
            Text(title).font(.system(size: Theme.small, weight: .semibold)).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
            content()
        }.padding(.bottom, Theme.fit(16, iPad: 14, mac: 12)).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A note as text, or being in touch as a line with an icon.
private struct StoryRow: View {
    let entry: TimelineEntry
    let person: Person
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var topics: String?

    private var note: Note? { entry.entity.flatMap { id in model.graph.notes[person.id]?.first { $0.id == id } } }

    var body: some View {
        if let note {
            // Not a button, which would take the taps on links.
            VStack(alignment: .leading, spacing: 4) {
                if !note.text.isEmpty { NoteBody(note: note, person: person.id).foregroundStyle(Theme.ink) }
                if note.isContact(with: person.id) { line(entry.kind.symbol, entry.kind == .met ? "Met" + with(note) : entry.kind.name) } else if note.people.count > 1 { line("person.2", "Also about " + others(note)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            .onTapGesture { model.edit(note) }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { model.edit(note) }
            .noteMenu(note)
        } else {
            Button {
                if let event = entry.event { navigator.event = OpenedEvent(id: event) } else { navigator.open(.history(.person(person.id))) }
            } label: { line(entry.kind.symbol, model.phrases.line(entry, topics: topics)).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
            .buttonStyle(.plain)
            .contextMenu { if let entity = entry.entity { Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(entity) } } } }
            .task(id: entry.conversation) { if let conversation = entry.conversation { topics = await model.topics(of: conversation) } }
        }
    }

    private func others(_ note: Note) -> String { note.people.filter { $0 != person.id }.compactMap { model.graph.person($0)?.firstName }.formatted(.list(type: .and)) }
    private func with(_ note: Note) -> String {
        let there = note.people.filter { $0 != person.id && note.isContact(with: $0) }.compactMap { model.graph.person($0)?.firstName }
        return there.isEmpty ? "" : ", with \(there.formatted(.list(type: .and)))"
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: Theme.fit(14, iPad: 13, mac: 11), weight: .medium)).foregroundStyle(Theme.hue(person.id).ink).frame(width: Theme.fit(20, iPad: 19, mac: 17)).accessibilityHidden(true)
            Text(text).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
        }
    }
}

extension Phrases {
    /// "Budget review", "FaceTime call, 31 min", "“See you at 6”"
    func line(_ entry: TimelineEntry, topics: String? = nil) -> String {
        if let topics { return sentence(topics) }
        let detail = entry.detail.replacingOccurrences(of: "\n", with: " ")
        return switch entry.kind {
        case .call: entry.amount == entry.kind.name || detail == entry.amount ? detail : "\(detail), \(entry.amount)"
        case .messages: detail.isEmpty ? entry.amount : detail.hasPrefix("“") || entry.entity != nil ? detail : "“\(detail)”"
        case .met, .email, .note: detail.isEmpty ? entry.amount : detail
        }
    }
}

extension AppModel {
    func edit(_ note: Note) { open(NoteDraft(editing: note)) }
    func note(_ id: EntityID) -> Note? { id.kind == .note ? graph.allNotes.first { $0.id == id } : nil }
}

extension View {
    func noteMenu(_ note: Note) -> some View { modifier(NoteMenu(note: note)) }
}

private struct NoteMenu: ViewModifier {
    let note: Note
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.contextMenu {
            Button("Edit note", systemImage: "pencil") { model.edit(note) }
            Button("Copy", systemImage: "doc.on.doc") { copyText(note.text) }
            Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(note.id) } }
        }
    }
}

/// A few words about someone that stay on top.
private struct GoodToKnow: View {
    let person: Person
    @Environment(AppModel.self) private var model
    /// As it was when editing started. Nil while nobody is writing.
    @State private var before: String?
    @State private var text = ""
    @FocusState private var isWriting: Bool

    var body: some View {
        let hue = Theme.hue(person.id)
        VStack(alignment: .leading, spacing: Theme.fit(5, iPad: 4, mac: 3)) {
            Text("Always good to know").font(.system(size: Theme.small, weight: .bold)).foregroundStyle(hue.ink).accessibilityAddTraits(.isHeader)
            if let before {
                TextField("Allergies, family, favorite things", text: $text, prompt: Text("Allergies, family, favorite things").foregroundStyle(Theme.muted), axis: .vertical)
                    .textFieldStyle(.plain).focused($isWriting).foregroundStyle(Theme.ink)
                    .padding(Theme.fit(12, iPad: 11, mac: 9)).background(Theme.quiet, in: .rect(cornerRadius: Theme.innerRadius))
                HStack(spacing: 8) {
                    Button("Save") {
                        model.perform { try model.store.setGoodToKnow(text.trimmingCharacters(in: .whitespacesAndNewlines), from: before, of: person.id) }
                        self.before = nil
                    }.buttonStyle(.pill(.filled(hue)))
                    Button("Cancel") { self.before = nil }.buttonStyle(.pill(.quiet))
                }.padding(.top, 4)
            } else {
                Button {
                    (before, text) = (person.goodToKnow ?? "", person.goodToKnow ?? "")
                    isWriting = true
                } label: {
                    Text(person.goodToKnow ?? "Allergies, family, favorite things").foregroundStyle(person.goodToKnow == nil ? Theme.muted : Theme.ink).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityHint("Edits it")
                ForEach(person.conflicts[Field.goodToKnow]?.dropFirst().map { $0 } ?? [], id: \.self) { other in
                    if let value = other.value.string {
                        HStack(alignment: .top) {
                            TwoLines(title: value, detail: "On \(model.deviceName(other.device))")
                            Spacer(minLength: 0)
                            Button("Use this") { model.perform { try model.store.use(other, for: Field.goodToKnow, of: person.id) } }.buttonStyle(.pill(.tinted(hue)))
                        }.padding(.top, 8)
                    }
                }
            }
        }
    }
}

/// On how many days you were in touch in each of the last twelve months.
private struct MonthsInTouch: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @State private var months: [(month: Date, days: Int)] = []
    @State private var amount = ""

    private struct Key: Equatable { var id: EntityID; var revision: Int }
    private static let most = 4

    var body: some View {
        let dot: CGFloat = Theme.fit(9, iPad: 8, mac: 7), tallest = max(1, min(Self.most, months.map(\.days).max() ?? 1))
        PersonSection("Last 12 months") {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(months, id: \.month) { month, days in
                    VStack(spacing: 3) {
                        if days == 0 { Capsule().fill(Theme.line).frame(width: dot, height: 2).padding(.bottom, dot / 2 - 1) }
                        ForEach(0..<min(days, Self.most), id: \.self) { _ in Circle().fill(Theme.hue(person.id).ink).frame(width: dot, height: dot) }
                        Text(month, format: .dateTime.month(.narrow)).font(.system(size: Theme.fit(12, iPad: 11, mac: 10))).foregroundStyle(Theme.muted).padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore).accessibilityLabel("\(month.formatted(.dateTime.month(.wide))), \(days) day\(days == 1 ? "" : "s")")
                }
            }.frame(minHeight: CGFloat(tallest) * (dot + 3) + 18, alignment: .bottom)
            Text(amount).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.top, Theme.fit(8, iPad: 7, mac: 6))
        }
        .task(id: Key(id: person.id, revision: model.revision)) {
            let store = model.store, now = model.now, id = person.id
            let found = await Task.detached { (try? store.monthsInTouch(with: id, now: now)) ?? [] }.value
            let count = await model.contactThisYear(.person(id))
            if !Task.isCancelled { (months, amount) = (found, count) }
        }
    }
}

/// The people that notes are about as well.
private struct WrittenTogether: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        let people = people
        if !people.isEmpty {
            PersonSection("Written about together") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: Theme.fit(5, iPad: 4, mac: 4)), alignment: .leading, spacing: 8) {
                    ForEach(people) { other in
                        Button { navigator.open(.person(other.id)) } label: {
                            VStack(spacing: 4) {
                                Avatar(other, size: Theme.fit(44, iPad: 40, mac: 34))
                                Text(other.firstName).font(.system(size: Theme.small)).foregroundStyle(Theme.ink).lineLimit(1)
                            }.frame(maxWidth: .infinity).contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var people: [Person] {
        var counts: [EntityID: Int] = [:]
        for note in model.graph.notes[person.id] ?? [] { for other in note.people where other != person.id { counts[other, default: 0] += 1 } }
        return counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(6).compactMap { model.graph.person($0.key) }
    }
}

/// The latest notes, beside the table.
private struct PanelNotes: View {
    let person: Person
    @Environment(AppModel.self) private var model

    var body: some View {
        let notes = (model.graph.notes[person.id] ?? []).filter { !$0.text.isEmpty }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }.prefix(3)
        PersonSection("Notes", action: ("Write", { model.write(about: person.id) })) {
            VStack(alignment: .leading, spacing: Theme.fit(10, iPad: 9, mac: 7)) {
                if let known = person.goodToKnow { Text(known).fontWeight(.medium).foregroundStyle(Theme.hue(person.id).ink) }
                ForEach(notes) { note in
                    Button { model.edit(note) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(formatted: model.coloured(note, without: person.id)).foregroundStyle(Theme.ink).multilineTextAlignment(.leading).lineLimit(5)
                            Text(model.phrases.day(note.date)).font(.system(size: Theme.small)).foregroundStyle(Theme.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }.buttonStyle(.plain).noteMenu(note)
                }
                if notes.isEmpty, person.goodToKnow == nil { Text("Nothing yet").foregroundStyle(Theme.muted) }
            }.font(.system(size: Theme.text))
        }
    }
}

/// The latest that happened with someone, in a few lines.
struct BetweenYou: View {
    let subject: PersonSummary.Subject
    var limit = 5
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var entries: [TimelineEntry] = []

    private struct Key: Equatable { var subject: PersonSummary.Subject; var revision: Int }

    var body: some View {
        // An empty group would never load them.
        VStack(spacing: 0) {
            if !entries.isEmpty {
                PersonSection("Between you", action: ("See everything", { navigator.open(.history(subject)) })) {
                    VStack(spacing: Theme.fit(9, iPad: 8, mac: 6)) {
                        ForEach(entries) { entry in
                            HStack(spacing: 8) {
                                Image(systemName: entry.kind.symbol).font(.system(size: Theme.fit(14, iPad: 13, mac: 11), weight: .medium)).foregroundStyle(ink).frame(width: Theme.fit(20, iPad: 19, mac: 17)).accessibilityHidden(true)
                                Text(model.phrases.line(entry)).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
                                Text(model.phrases.short(entry.date)).foregroundStyle(Theme.muted).layoutPriority(1)
                            }.lineLimit(1).accessibilityElement(children: .combine)
                        }
                    }.font(.system(size: Theme.text))
                }
            }
        }
        .task(id: Key(subject: subject, revision: model.revision)) {
            // Notes are above these.
            let found = await model.timeline(subject, kind: nil, matching: "", limit: limit * 3).entries.filter { $0.kind != .note }
            if !Task.isCancelled { entries = Array(found.prefix(limit)) }
        }
    }

    private var ink: Color { if case let .person(id) = subject { Theme.hue(id).ink } else { Theme.muted } }
}

struct GroupPills: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @State private var isAdding = false

    var body: some View {
        Flow(spacing: 6) {
            ForEach(model.graph.groups, id: \.self) { group in
                let isMember = person.tags.contains(group)
                Button(PeopleGraph.title(ofGroup: group)) { model.perform { try model.store.setMember(person.id, of: group, to: !isMember) } }
                    .buttonStyle(.pill(isMember ? .marked(Theme.hue(person.id)) : .plain)).accessibilityAddTraits(isMember ? .isSelected : [])
            }
            Button("Group", systemImage: "plus") { isAdding = true }.buttonStyle(.pill(.plain))
        }
        .sheet(isPresented: $isAdding) { GroupEditor(group: nil, firstMembers: [person.id]).environment(\.isInColumn, false) }
    }
}

/// What happened after leaving the app to write to someone.
struct ReachOutcome: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @State private var recorded: EntityID?

    var body: some View {
        if let opened = model.opened, model.graph.resolve(opened.person) == person.id {
            VStack(alignment: .leading, spacing: Theme.fit(12, iPad: 10, mac: 8)) {
                Text("Did you reach \(person.firstName)?").font(.system(size: Theme.sectionTitle, weight: .bold))
                HStack(spacing: 8) {
                    Button("Yes") {
                        model.perform { recorded = try model.store.recordOutreach(to: person.id, by: opened.channel, at: model.now) }
                        model.opened = nil
                    }.buttonStyle(.pill(.primary, fills: true))
                    Button("Not yet") { model.opened = nil }.buttonStyle(.pill(.quiet, fills: true))
                }
            }.foregroundStyle(Theme.ink).padding(16).onCard()
        } else if let recorded, model.graph.outreach[person.id]?.contains(where: { $0.id == recorded }) == true {
            HStack {
                Text("Marked as contacted").font(.system(size: Theme.sectionTitle, weight: .bold))
                Spacer()
                Button("Undo") {
                    model.perform { try model.store.delete(recorded) }
                    self.recorded = nil
                }.buttonStyle(.pill(.quiet))
            }.foregroundStyle(Theme.ink).padding(.horizontal, 16).padding(.vertical, Theme.row(12)).onCard()
        }
    }
}

nonisolated func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

/// What else the app may say about someone.
private struct ReminderOptions: View {
    let person: Person
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.fit(12, iPad: 10, mac: 8)) {
            if person.birthday != nil || person.hasDied {
                let days = !person.hasDied ? "Birthday" : person.birthday == nil ? "Death day" : "Birthday and death day"
                HStack(spacing: 12) {
                    Text(days).accessibilityHidden(true)
                    Spacer(minLength: 0)
                    // The iPhone shows a picker's label only inside a form.
                    Picker("When to remind you: \(days)", selection: lead) {
                        Text("On the day").tag(0)
                        Text("1 day before").tag(1)
                        Text("3 days before").tag(3)
                        Text("1 week before").tag(7)
                        Text("2 weeks before").tag(14)
                    }.labelsHidden().fixedSize().padding(.trailing, AppModel.isMac ? 0 : -12)
                }
            }
            if !person.hasDied {
                Toggle(isOn: reads) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Spot questions and plans")
                        Text(readingStatus).font(.system(size: Theme.fit(13, iPad: 13, mac: 12))).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.disabled(OnDeviceModel.problem != nil && !person.readsMessages)
            }
        }
        .font(.system(size: Theme.text)).foregroundStyle(Theme.ink).tint(Theme.accent)
        #if os(macOS)
        .toggleStyle(.switch).controlSize(.small)
        #endif
    }

    private func set(_ body: @escaping (EntityStore.Draft) throws -> Void) { model.perform { try model.store.edit(person.id, body) } }
    private var lead: Binding<Int> { .init(get: { person.birthdayLeadDays }, set: { value in set { $0.set(Field.birthdayLeadDays, value) } }) }
    private var reads: Binding<Bool> {
        .init(get: { person.readsMessages }, set: { value in
            set { $0.set(Field.readsMessages, value) }
            if value { Task { await model.readSignals() } }
        })
    }

    private var readingStatus: String {
        if let problem = OnDeviceModel.problem { return problem }
        if person.readsMessages, let left = model.signalsLeft, left > 0 { return "Reading, \(left) message\(left == 1 ? "" : "s") left" }
        return "Reads your last 45 days of texts on this device"
    }
}
