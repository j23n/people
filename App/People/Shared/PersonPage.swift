import PeopleKit
import SwiftUI

/// A contact card: how to reach someone, and the latest between you.
struct PersonPage: View {
    let id: EntityID
    /// Set where it's a column beside a list, not a page of its own.
    var columnWidth: CGFloat?
    @Environment(AppModel.self) private var model
    @State private var nudges: [Nudge] = []
    @State private var due: Date?
    @State private var sheet: PersonSheet?
    /// Whether a page of its own has room for two columns.
    @State private var isWide = false

    /// The column gets its full width once the list has enough. At its smallest,
    /// a phone number still fits beside its icons and a Mac's scroll bar.
    static func width(beside page: CGFloat) -> CGFloat { min(420, max(AppModel.isMac ? 360 : 400, page - 640)) }

    var body: some View {
        if let person = model.graph.person(id) {
            Group { if let columnWidth { column(person, columnWidth) } else { page(person) } }
                .modifier(PersonSheets(sheet: $sheet, person: person))
                .task(id: Reload(id: id, revision: model.revision)) { await load() }
                #if DEBUG
                // For Scripts/screenshots.sh.
                .onAppear {
                    if UserDefaults.standard.bool(forKey: "note") { sheet = .note(nil) }
                    guard UserDefaults.standard.bool(forKey: "answer") else { return }
                    for item in model.matches { if case let .knownName(identity, _, match) = item, match.id == id { model.link(identity, to: match, answering: item) } }
                }
                #endif
        } else {
            MissingPerson().id(id)
        }
    }

    private func page(_ person: Person) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                PersonHeader(person: person, subtitle: subtitle, isWide: isWide, sheet: $sheet)
                if isWide {
                    HStack(alignment: .top, spacing: 18) {
                        VStack(spacing: 0) {
                            VStack(spacing: 10) { questions(person) }.padding(.top, 14)
                            facts(person)
                        }
                        VStack(spacing: 0) {
                            between(person)
                            rest(person)
                        }.padding(.top, 14).frame(width: 360)
                    }
                    .padding(.horizontal, 16).padding(.bottom, 24).frame(maxWidth: PersonHeader.wideWidth)
                } else {
                    VStack(spacing: 14) { questions(person) }
                        .padding(.horizontal, 16).padding(.top, 16).frame(maxWidth: 640)
                    VStack(spacing: 0) {
                        facts(person)
                        between(person)
                        rest(person)
                    }
                    .padding(.horizontal, 16).padding(.bottom, 32).frame(maxWidth: 640)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 800 } action: { isWide = Theme.isDense && $0 }
        .background(Theme.page)
        .colouredTop()
    }

    @ViewBuilder private func rest(_ person: Person) -> some View {
        SectionTitle("Groups")
        GroupPills(person: person)
        SectionTitle("Keep in touch")
        KeepInTouchCard(person: person)
        SectionTitle("More")
        Card { PersonActions(person: person, sheet: $sheet).buttonStyle(RowButton()) }
    }

    private func column(_ person: Person, _ width: CGFloat) -> some View {
        // In a small window on the Mac.
        let isNarrow = width < 400
        let gap: CGFloat = Theme.fit(24, iPad: 18, mac: 16)
        return ScrollView {
            VStack(spacing: 0) {
                ColumnHeader(person: person, subtitle: subtitle, isNarrow: isNarrow, sheet: $sheet)
                VStack(spacing: 14) { questions(person) }.padding(.top, gap)
                facts(person)
                between(person)
                VStack(spacing: 0) {
                    Fold(title: "Groups", value: person.tags.isEmpty ? "None" : person.tags.map(PeopleGraph.title(ofGroup:)).joined(separator: ", ")) { GroupPills(person: person) }
                    Fold(title: "Keep in touch", value: KeepInTouchCard.name(ofInterval: person.intervalDays)) { KeepInTouchCard(person: person) }
                }.padding(.top, gap)
            }
            .padding(.horizontal, isNarrow ? 20 : Theme.fit(28, iPad: 26, mac: 24)).padding(.top, Theme.fit(20, iPad: 16, mac: 20)).padding(.bottom, 24)
        }
        #if DEBUG
        // For Scripts/screenshots.sh.
        .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "end") ? .bottom : nil)
        #endif
        .environment(\.isInColumn, true)
        .background(Theme.card)
        .overlay(alignment: .leading) { Theme.line.frame(width: 1).ignoresSafeArea() }
        .frame(width: width)
    }

    /// What the app would like to know, and reasons to get in touch.
    @ViewBuilder private func questions(_ person: Person) -> some View {
        ReachOutcome(person: person)
        ForEach(model.standing.filter { $0.contact != nil && $0.addition.flatMap { model.graph.resolve($0.person) } == person.id }) { AnsweredCard(decision: $0) }
        if let leftover = model.contacts.leftovers[person.id] { LeftoverCard(person: person, leftover: leftover) }
        ForEach(nudges) { NudgeCard(nudge: $0, sheet: $sheet) }
    }

    @ViewBuilder private func facts(_ person: Person) -> some View {
        NotesSection(person: person, sheet: $sheet)
        DetailsSection(person: person, sheet: $sheet)
    }

    private func between(_ person: Person) -> some View { BetweenYou(subject: .person(person.id), last: last) }

    private struct Reload: Equatable { var id: EntityID; var revision: Int }

    private func load() async {
        let store = model.store, now = model.now, id = id
        if let result = await Task.detached(operation: { try? store.nudges(id, now: now) }).value { (nudges, due) = (result.current, result.due) }
    }

    private var person: EntityID { model.graph.resolve(id) ?? id }
    private var last: LastContact? { model.people.first { $0.id == .person(person) }?.lastContact }

    private var subtitle: String {
        let next = model.digest.upcoming.first { $0.person == person }?.date ?? due.flatMap { $0 > model.now ? $0 : nil }
        return model.phrases.lastContacted(last) + (next.map { "\nNext reminder: \(model.phrases.long($0))" } ?? "")
    }
}

/// A section of the column that is closed until someone needs it.
private struct Fold<Content: View>: View {
    let title: String
    let value: String
    @ViewBuilder let content: Content
    @State private var isOpen = Self.startsOpen

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Theme.line.frame(height: 1)
            Button { withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() } } label: {
                HStack(spacing: 10) {
                    Text(title).font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink).fixedSize()
                    Text(value).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                        .rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
                }.padding(.vertical, Theme.fit(18, iPad: 14, mac: 11)).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine).accessibilityHint(isOpen ? "Closes" : "Opens")
            if isOpen { content.padding(.bottom, Theme.fit(18, iPad: 14, mac: 12)) }
        }
    }

    private static var startsOpen: Bool {
        #if DEBUG
        // For Scripts/screenshots.sh.
        UserDefaults.standard.bool(forKey: "end")
        #else
        false
        #endif
    }
}

private extension SectionTitle {
    /// Puts a button at the end of the title's line.
    func action(_ title: String, _ perform: @escaping () -> Void) -> some View {
        overlay(alignment: .bottomTrailing) {
            Button(action: perform) { Text(title).font(.system(size: Theme.fit(14, iPad: 14, mac: 13), weight: .semibold)).foregroundStyle(Theme.accent)
                    .frame(height: Theme.fit(21, iPad: 20, mac: 17) + 2 * SectionTitle.bottom).contentShape(.rect) }.buttonStyle(.plain)
        }
    }
}

/// What has been going on with someone, in a few lines.
struct BetweenYou: View {
    let subject: PersonSummary.Subject
    let last: LastContact?
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @Environment(\.isInColumn) private var isInColumn
    @State private var summary: String?
    @State private var amount = ""

    private struct Key: Equatable { var subject: PersonSummary.Subject; var revision: Int }

    var body: some View {
        if let last {
            if isInColumn { SectionTitle("Between you").action("See everything", seeEverything) } else { SectionTitle("Between you") }
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary ?? last.headline).font(.system(size: Theme.fit(16, iPad: 15, mac: 13), weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(5)
                    Text(amount).font(.system(size: Theme.small)).foregroundStyle(Theme.muted)
                    if !isInColumn { Button("See everything", action: seeEverything).buttonStyle(.pill(.quiet, fills: true)).padding(.top, 6) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, isInColumn ? 0 : 10)
            }
            .task(id: Key(subject: subject, revision: model.revision)) {
                amount = await model.contactThisYear(subject)
                let found = await model.summary(of: subject)
                if !Task.isCancelled { summary = found }
            }
        }
    }

    private func seeEverything() { navigator.open(.history(subject)) }
}

private struct GroupPills: View {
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
        .sheet(isPresented: $isAdding) { GroupEditor(group: nil, firstMember: person.id).environment(\.isInColumn, false) }
    }
}

/// The latest notes, whether they are about contact or not.
private struct NotesSection: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
    @Environment(\.isInColumn) private var isInColumn
    @State private var showsAll = false

    private static let few = 3

    var body: some View {
        let notes = (model.graph.notes[person.id] ?? []).filter { !$0.text.isEmpty }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        if !notes.isEmpty {
            SectionTitle("Notes", isFirst: true)
            Card {
                ForEach(showsAll ? notes : Array(notes.prefix(Self.few))) { note in
                    Button { sheet = .note(note.id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            if !isInColumn { origin(note) }
                            Text(note.text).foregroundStyle(Theme.ink).multilineTextAlignment(.leading).lineLimit(showsAll ? nil : 6)
                            if isInColumn { origin(note) }
                        }
                        .font(.system(size: Theme.fit(16, iPad: 15, mac: 13)))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, Theme.row(9)).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Edit note", systemImage: "pencil") { sheet = .note(note.id) }
                        Button("Copy", systemImage: "doc.on.doc") { copyText(note.text) }
                        Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(note.id) } }
                    }
                }
                if notes.count > Self.few, !showsAll {
                    Button { showsAll = true } label: {
                        Text("Show all \(notes.count)").fontWeight(.semibold).foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, Theme.row(9)).contentShape(.rect)
                    }.buttonStyle(.plain).font(.system(size: Theme.text))
                }
            }
        }
    }

    @ViewBuilder private func origin(_ note: Note) -> some View {
        let day = model.phrases.day(note.date)
        Group {
            if isInColumn {
                Text(note.channel == nil ? day : "\(day), \(note.kind.name.lowercased())")
            } else {
                HStack {
                    Text(day)
                    Spacer()
                    if note.channel != nil { Label(note.kind.name, systemImage: note.kind.symbol) }
                }
            }
        }.font(.system(size: Theme.fit(13, iPad: 13, mac: 12))).foregroundStyle(Theme.muted)
    }
}

private extension Person {
    var role: String? {
        let parts = [jobTitle, organisation == name ? nil : organisation].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// The top of the column: who it is, and what to do.
private struct ColumnHeader: View {
    let person: Person
    let subtitle: String
    /// Whether the buttons have no room for their icons.
    let isNarrow: Bool
    @Binding var sheet: PersonSheet?

    private static var menu: CGFloat { Theme.fit(44, iPad: 38, mac: 28) }

    var body: some View {
        let hue = Theme.hue(person.id)
        VStack(alignment: .leading, spacing: Theme.fit(24, iPad: 18, mac: 14)) {
            HStack(spacing: Theme.fit(18, iPad: 14, mac: 14)) {
                Avatar(person, size: Theme.fit(80, iPad: 68, mac: 60))
                VStack(alignment: .leading, spacing: Theme.fit(5, iPad: 3, mac: 3)) {
                    Text(person.name)
                        .font(.system(size: Theme.fit(26, iPad: 23, mac: 20), weight: .bold)).tracking(-0.4).foregroundStyle(Theme.ink)
                        .lineLimit(3).minimumScaleFactor(0.6)
                        .padding(.trailing, Self.menu + 8)
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle).lineSpacing(Theme.fit(3, iPad: 2, mac: 1))
                    if let role = person.role { Text(role) }
                }.font(.system(size: Theme.small)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .topTrailing) { menu }
            HStack(spacing: 8) {
                button("Message", "bubble.left", .filled(hue)) { sheet = .message }
                    .reachPopover(.message, person: person, sheet: $sheet)
                button("Call", "phone", .tinted(hue)) { sheet = .call }
                    .reachPopover(.call, person: person, sheet: $sheet)
                button("Add note", "pencil", .tinted(hue)) { sheet = .note(nil) }
            }
        }
    }

    private var menu: some View {
        Menu { PersonActions(person: person, sheet: $sheet) } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(Hue.plum.ink)
                .frame(width: Self.menu, height: Self.menu).background(Hue.plum.tint, in: .circle).contentShape(.circle)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("More")
    }

    private func button(_ title: String, _ symbol: String, _ weight: PillStyle.Weight, action: @escaping () -> Void) -> some View {
        Button(action: action) { if isNarrow { Text(title) } else { Label(title, systemImage: symbol) } }
            .buttonStyle(PillStyle(weight: weight, fills: true, padding: 6, height: Theme.fit(44, iPad: 38, mac: 30)))
    }
}

private struct PersonHeader: View {
    let person: Person
    let subtitle: String
    /// Whether the buttons fit beside the name.
    let isWide: Bool
    @Binding var sheet: PersonSheet?

    /// How wide a page with two columns gets.
    static let wideWidth: CGFloat = 1040

    var body: some View {
        let layout = isWide ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.fit(18, iPad: 14, mac: 14)))
        layout {
            HStack(spacing: Theme.fit(16, iPad: 14, mac: 14)) {
                Avatar(person, size: Theme.fit(76, iPad: 64, mac: 60))
                VStack(alignment: .leading, spacing: 3) {
                    Text(person.name)
                        .font(.system(size: Theme.fit(30, iPad: 25, mac: 24), weight: .bold)).tracking(-0.3)
                        .lineLimit(3).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(.system(size: Theme.fit(15, iPad: 14, mac: 14)))
                    if let role = person.role { Text(role).font(.system(size: Theme.small)) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                button("Message", "bubble.left") { sheet = .message }
                    .reachPopover(.message, person: person, sheet: $sheet)
                button("Call", "phone") { sheet = .call }
                    .reachPopover(.call, person: person, sheet: $sheet)
                button("Add note", "pencil") { sheet = .note(nil) }
            }
            .frame(width: isWide ? 360 : nil)
        }
        .padding(.horizontal, isWide || AppModel.isMac ? 16 : 20)
        .pageHeader(Theme.hue(person.id), width: isWide ? Self.wideWidth : 640)
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
                Text(title).font(.system(size: AppModel.isMac ? 12 : 14, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: Theme.fit(62, iPad: 54, mac: 52))
            .background(Theme.raised, in: .rect(cornerRadius: Theme.fit(20, iPad: 15, mac: 14)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// The top of a page about one person, in their colour up to the edges.
    func pageHeader(_ hue: Hue, width: CGFloat = 640) -> some View {
        let radius: CGFloat = Theme.fit(36, iPad: 24, mac: 18)
        return self.foregroundStyle(hue.ink)
            .frame(maxWidth: width, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.bottom, Theme.fit(20, iPad: 16, mac: 16)).padding(.top, Theme.fit(124, iPad: 92, mac: 24))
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

/// What happened after leaving the app to reach someone.
struct ReachOutcome: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @State private var recorded: EntityID?

    var body: some View {
        if let opened = model.opened, model.graph.resolve(opened.person) == person.id {
            VStack(alignment: .leading, spacing: 14) {
                Text("Did you reach \(person.firstName)?").font(.system(size: Theme.fit(19, iPad: 17, mac: 15), weight: .bold))
                HStack(spacing: 8) {
                    Button("Yes") {
                        model.perform { recorded = try model.store.recordOutreach(to: person.id, by: opened.channel) }
                        model.opened = nil
                    }.buttonStyle(.pill(.primary, fills: true))
                    Button("Not yet") { model.opened = nil }.buttonStyle(.pill(.quiet, fills: true))
                }
            }.padding(16).onCard()
        } else if let recorded, model.graph.outreach[person.id]?.contains(where: { $0.id == recorded }) == true {
            HStack {
                Text("Marked as contacted").font(.system(size: 17, weight: .bold))
                Spacer()
                Button("Undo") {
                    model.perform { try model.store.delete(recorded) }
                    self.recorded = nil
                }.buttonStyle(.pill(.quiet))
            }.padding(.horizontal, 16).padding(.vertical, Theme.row(12)).onCard()
        }
    }
}

private struct DetailsSection: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
    @Environment(\.isInColumn) private var isInColumn
    /// What is about to go to someone else.
    @State private var moving: Identity?
    @State private var unlinked: UnlinkedAccount?

    /// What was just taken off this person.
    private struct UnlinkedAccount {
        let title: String
        let detail: String
        let decision: UUID
    }

    var body: some View {
        if isInColumn { SectionTitle("Contact").action("Edit") { sheet = .details } } else { SectionTitle("Contact") }
        Card {
            ForEach(person.identities, id: \.self) { account($0) }
            if let unlinked, let decision = model.standing.first(where: { $0.id == unlinked.decision }) {
                HStack(spacing: 12) {
                    TwoLines(title: unlinked.title, detail: unlinked.detail)
                    Spacer(minLength: 0)
                    Button("Undo") { model.undo(decision) }.buttonStyle(.pill(.quiet))
                }.padding(.horizontal, 16).padding(.vertical, Theme.row(8))
            }
            field("Address", Field.address, person.address)
            field("Birthday", Field.birthday, person.birthday.map { birthday in
                model.phrases.long(birthday.next(onOrAfter: model.now, calendar: .current)) + (birthday.year.map { " \($0)" } ?? "")
            })
            field("How you met", Field.howMet, person.howMet)
            if let through = model.graph.person(person.metThrough) { FactRow(label: "Met through", value: through.name) }
            ForEach(model.graph.relationships[person.id] ?? []) { relationship in
                if let other = model.graph.person(relationship.other) { FactRow(label: relationship.type.capitalized, value: other.name) }
            }
            ForEach([Field.name, Field.organisation, Field.jobTitle].filter { person.conflicts[$0] != nil }, id: \.self) { conflict(name($0), $0) }
            if !isInColumn {
                Button("Edit details") { sheet = .details }
                    .buttonStyle(.plain).font(.system(size: Theme.text, weight: .semibold)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 16).padding(.vertical, Theme.row(11))
            }
        }
        .sheet(isPresented: .init(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
            PersonPicker(title: "Whose is it?", excluding: person.id) { other in
                if let moving { unlink(moving, movingTo: model.graph.person(other)) }
            }
        }
        #if DEBUG
        // For Scripts/screenshots.sh.
        .onAppear { if UserDefaults.standard.bool(forKey: "unlink"), let profile = person.identities(.linkedin).first { unlink(profile) } }
        #endif
    }

    private func account(_ identity: Identity) -> some View {
        let ways = isInColumn ? Reaching.options(for: identity) : []
        // A long address needs the icons' room.
        return ViewThatFits(in: .horizontal) {
            if !ways.isEmpty { account(identity, ways) }
            account(identity, [])
        }
    }

    private func account(_ identity: Identity, _ ways: [Reaching.Option]) -> some View {
        HStack(alignment: isInColumn ? .center : .firstTextBaseline, spacing: 0) {
            FactRow(label: person.labels[identity]?.capitalized ?? Self.label(identity), value: identity.kind == .linkedin ? identity.formatted : model.graph.name(of: identity),
                    url: identity.kind == .linkedin ? Reaching.linkedInURL(identity) : nil)
            if !ways.isEmpty { WayIcons(name: person.name, ways: ways).padding(.leading, -16) }
            Menu {
                Button("Belongs to someone else…", systemImage: "arrow.right") { moving = identity }
                Button("Unlink from \(person.firstName)", systemImage: "minus.circle") { unlink(identity) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    .frame(width: AppModel.isMac ? 28 : ways.isEmpty ? 44 : 36, height: Theme.fit(40, iPad: 34, mac: 24)).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Change \(Self.label(identity))")
            // The row ends with room for it.
            .padding(.leading, !ways.isEmpty ? 0 : AppModel.isMac ? -12 : -16).padding(.trailing, AppModel.isMac ? 8 : 4)
        }
    }

    private func unlink(_ identity: Identity, movingTo other: Person? = nil) {
        // It may be on their contact, and nobody agreed to change that.
        let contacts = person.contactIdentities.contains(identity) ? ". Contacts stays as it is." : ""
        let detail = (other.map { "Now with \($0.name)" } ?? "Now under To review, with its messages") + contacts
        guard let decision = model.unlink(identity, from: person, movingTo: other) else { return }
        unlinked = UnlinkedAccount(title: "\(Self.label(identity)) unlinked", detail: detail, decision: decision)
    }

    private static func label(_ identity: Identity) -> String {
        switch identity.kind { case .email: "Email"; case .signal: "Signal"; case .linkedin: "LinkedIn"; default: "Phone" }
    }

    private func name(_ field: String) -> String {
        switch field { case Field.name: "Name"; case Field.organisation: "Company"; default: "Job title" }
    }

    @ViewBuilder private func field(_ label: String, _ key: String, _ value: String?) -> some View {
        if person.conflicts[key] != nil { conflict(label, key) } else if let value { FactRow(label: label, value: value) }
    }

    /// Shows the value in use, and the one another device gave it.
    @ViewBuilder private func conflict(_ label: String, _ key: String) -> some View {
        let hue = Theme.hue(person.id)
        if let versions = person.conflicts[key], let shown = versions.first {
            VStack(spacing: 0) {
                FactRow(label: label, value: text(shown))
                ForEach(versions.dropFirst(), id: \.self) { other in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("On \(model.deviceName(other.device))").font(.system(size: Theme.small))
                            Text(text(other)).font(.system(size: Theme.small, weight: .bold))
                        }
                        Spacer()
                        Button("Use this") { model.perform { try model.store.use(other, for: key, of: person.id) } }.buttonStyle(.pill(isInColumn ? .tinted(hue) : .filled(hue)))
                    }
                    .foregroundStyle(hue.ink)
                    .padding(isInColumn ? 0 : 12)
                    .background(isInColumn ? .clear : hue.tint, in: .rect(cornerRadius: Theme.innerRadius))
                    // In a column, below the value in use.
                    .padding(.leading, isInColumn ? 16 + FactRow.labelWidth : 12).padding(.trailing, isInColumn ? 16 : 12).padding(.bottom, 12)
                }
            }
        }
    }

    private func text(_ version: FieldVersion) -> String { version.value.string ?? version.value.number.map { "\(Int($0))" } ?? "" }
}

func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

private struct KeepInTouchCard: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @Environment(\.isInColumn) private var isInColumn

    static let intervals: [(String, Int)] = [
        ("Every 2 weeks", 14), ("Every month", 30), ("Every 6 weeks", 42), ("Every 3 months", 91), ("Every 6 months", 182), ("Every year", 365),
    ]

    static func name(ofInterval days: Int?) -> String {
        guard let days, days > 0 else { return "Never" }
        return intervals.first { $0.1 == days }?.0 ?? "Every \(days) days"
    }

    var body: some View {
        Card {
            choice("Remind me", interval) {
                Text("Never").tag(0)
                ForEach(Self.intervals, id: \.1) { Text($0.0).tag($0.1) }
                if let days = person.intervalDays, !Self.intervals.contains(where: { $0.1 == days }) { Text(Self.name(ofInterval: days)).tag(days) }
            }
            if person.birthday != nil {
                choice("Before their birthday", lead) {
                    Text("On the day").tag(0)
                    Text("1 day").tag(1)
                    Text("3 days").tag(3)
                    Text("1 week").tag(7)
                    Text("2 weeks").tag(14)
                }
            }
            Toggle(isOn: reads) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Spot questions and plans")
                    Text(readingStatus).font(.system(size: Theme.fit(13, iPad: 13, mac: 12))).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(OnDeviceModel.problem != nil && !person.readsMessages).padding(.horizontal, 16).padding(.vertical, Theme.row(10))
        }
        .font(.system(size: Theme.text)).foregroundStyle(Theme.ink).tint(Theme.accent)
        #if os(macOS)
        .toggleStyle(.switch)
        #endif
    }

    /// The iPhone shows a picker's label only inside a form.
    private func choice(_ title: String, _ selection: Binding<Int>, @ViewBuilder options: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title).accessibilityHidden(true)
            Spacer(minLength: 0)
            Picker(title, selection: selection, content: options).labelsHidden().fixedSize()
                // The iPad's picker keeps room at its end, which would show without a card.
                .padding(.trailing, isInColumn && !AppModel.isMac ? -12 : 0)
        }.padding(.horizontal, 16).padding(.vertical, Theme.row(8))
    }

    private func set(_ body: @escaping (EntityStore.Draft) throws -> Void) { model.perform { try model.store.edit(person.id, body) } }
    private var interval: Binding<Int> { .init(get: { person.intervalDays ?? 0 }, set: { value in set { $0.set(Field.intervalDays, value) } }) }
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

/// What is seldom needed: rows on a page, and a menu in the column.
private struct PersonActions: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Log interaction") { sheet = .log }
        Button("Merge with…") { sheet = .merge }
        ForEach(person.members.filter { $0 != person.id }, id: \.self) { member in
            Button("Undo merge") { model.perform { try model.store.separate(member) } }
        }
        Button("Delete…", role: .destructive) { sheet = .delete }
    }
}

private struct RowButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: Theme.text)).foregroundStyle(configuration.role == .destructive ? Theme.danger : Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, Theme.row(11))
            .contentShape(.rect).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Says that someone is gone. Waits a moment first, because someone who was
/// just added is read from the database after their page opens.
private struct MissingPerson: View {
    @State private var isGone = false

    var body: some View {
        ContentUnavailableView("Person not found", systemImage: "person")
            .opacity(isGone ? 1 : 0)
            .accessibilityHidden(!isGone)
            .task {
                try? await Task.sleep(for: .seconds(2))
                isGone = !Task.isCancelled
            }
    }
}
