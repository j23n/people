import PeopleKit
import SwiftUI

/// A contact card: how to reach someone, and the latest between you.
struct PersonPage: View {
    let id: EntityID
    @Environment(AppModel.self) private var model
    @State private var nudges: [Nudge] = []
    @State private var due: Date?
    @State private var sheet: PersonSheet?

    var body: some View {
        if let person = model.graph.person(id) {
            ScrollView {
                VStack(spacing: 0) {
                    PersonHeader(person: person, subtitle: subtitle, sheet: $sheet)
                    VStack(spacing: 14) {
                        ReachOutcome(person: person)
                        ForEach(model.decisions.filter { $0.contact != nil && $0.addition.flatMap { model.graph.resolve($0.person) } == person.id }) { AnsweredCard(decision: $0) }
                        if let leftover = model.contacts.leftovers[person.id] { LeftoverCard(person: person, leftover: leftover) }
                        ForEach(nudges) { NudgeCard(nudge: $0, sheet: $sheet) }
                    }
                    .padding(.horizontal, 16).padding(.top, 16).frame(maxWidth: 640)
                    VStack(spacing: 0) {
                        NotesSection(person: person, sheet: $sheet)
                        SectionTitle("Contact")
                        DetailsCard(person: person, sheet: $sheet)
                        BetweenYou(subject: .person(person.id), last: last)
                        GroupsSection(person: person)
                        SectionTitle("Keep in touch")
                        KeepInTouchCard(person: person)
                        PersonActions(person: person, sheet: $sheet)
                    }
                    .padding(.horizontal, 16).padding(.bottom, 32).frame(maxWidth: 640)
                }
                .frame(maxWidth: .infinity)
            }
            .background(Theme.page)
            .colouredTop()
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
            ContentUnavailableView("Person not found", systemImage: "person")
        }
    }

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

/// What has been going on with someone, in a few lines.
struct BetweenYou: View {
    let subject: PersonSummary.Subject
    let last: LastContact?
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var summary: String?
    @State private var amount = ""

    private struct Key: Equatable { var subject: PersonSummary.Subject; var revision: Int }

    var body: some View {
        if let last {
            SectionTitle("Between you")
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary ?? last.headline).font(.system(size: AppModel.isMac ? 14 : 16, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(5)
                    Text(amount).font(.system(size: 14)).foregroundStyle(Theme.muted)
                    Button("See everything") { navigator.open(.history(subject)) }.buttonStyle(.pill(.quiet, fills: true)).padding(.top, 6)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10)
            }
            .task(id: Key(subject: subject, revision: model.revision)) {
                amount = await model.contactThisYear(subject)
                let found = await model.summary(of: subject)
                if !Task.isCancelled { summary = found }
            }
        }
    }
}

private struct GroupsSection: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @State private var isAdding = false

    var body: some View {
        SectionTitle("Groups")
        Flow(spacing: 6) {
            ForEach(model.graph.groups, id: \.self) { group in
                let isMember = person.tags.contains(group)
                Button(PeopleGraph.title(ofGroup: group)) { model.perform { try model.store.setMember(person.id, of: group, to: !isMember) } }
                    .buttonStyle(.pill(isMember ? .marked(Theme.hue(person.id)) : .plain)).accessibilityAddTraits(isMember ? .isSelected : [])
            }
            Button("Group", systemImage: "plus") { isAdding = true }.buttonStyle(.pill(.plain))
        }
        .sheet(isPresented: $isAdding) { GroupEditor(group: nil, firstMember: person.id) }
    }
}

/// The latest notes, whether they are about contact or not.
private struct NotesSection: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
    @State private var showsAll = false

    private static let few = 3

    var body: some View {
        let notes = (model.graph.notes[person.id] ?? []).filter { !$0.text.isEmpty }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        if !notes.isEmpty {
            SectionTitle("Notes")
            Card {
                ForEach(showsAll ? notes : Array(notes.prefix(Self.few))) { note in
                    Button { sheet = .note(note.id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(model.phrases.day(note.date))
                                Spacer()
                                if note.channel != nil { Label(note.kind.name, systemImage: note.kind.symbol) }
                            }.font(.system(size: 13)).foregroundStyle(Theme.muted)
                            Text(note.text).foregroundStyle(Theme.ink).multilineTextAlignment(.leading).lineLimit(showsAll ? nil : 6)
                        }
                        .font(.system(size: AppModel.isMac ? 14 : 16))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 9).contentShape(.rect)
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
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 9).contentShape(.rect)
                    }.buttonStyle(.plain).font(.system(size: 15))
                }
            }
        }
    }
}

private struct PersonHeader: View {
    let person: Person
    let subtitle: String
    @Binding var sheet: PersonSheet?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AppModel.isMac ? 14 : 16) {
                Avatar(person, size: AppModel.isMac ? 60 : 76)
                VStack(alignment: .leading, spacing: 3) {
                    Text(person.name)
                        .font(.system(size: AppModel.isMac ? 24 : 30, weight: .bold)).tracking(-0.3)
                        .lineLimit(3).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(.system(size: AppModel.isMac ? 14 : 15))
                    if let role { Text(role).font(.system(size: 14)) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                button("Message", "bubble.left") { sheet = .message }
                    .reachPopover(.message, person: person, sheet: $sheet)
                button("Call", "phone") { sheet = .call }
                    .reachPopover(.call, person: person, sheet: $sheet)
                button("Add note", "pencil") { sheet = .note(nil) }
            }
            .padding(.top, 18)
        }
        .padding(.horizontal, AppModel.isMac ? 16 : 20)
        .pageHeader(Theme.hue(person.id))
    }

    private var role: String? {
        let parts = [person.jobTitle, person.organisation == person.name ? nil : person.organisation].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
                Text(title).font(.system(size: AppModel.isMac ? 12 : 14, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: AppModel.isMac ? 52 : 62)
            .background(Theme.raised, in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// The top of a page about one person, in their colour up to the edges.
    func pageHeader(_ hue: Hue) -> some View {
        self.foregroundStyle(hue.ink)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 20).padding(.top, AppModel.isMac ? 28 : 124)
            .background(hue.tint, in: .rect(bottomLeadingRadius: AppModel.isMac ? 28 : 36, bottomTrailingRadius: AppModel.isMac ? 28 : 36))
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
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Did you reach \(person.firstName)?").font(.system(size: 19, weight: .bold))
                    HStack(spacing: 8) {
                        Button("Yes") {
                            model.perform { recorded = try model.store.recordOutreach(to: person.id, by: opened.channel) }
                            model.opened = nil
                        }.buttonStyle(.pill(.primary, fills: true))
                        Button("Not yet") { model.opened = nil }.buttonStyle(.pill(.quiet, fills: true))
                    }.padding(.top, 8)
                }.padding(.horizontal, 16).padding(.vertical, 10)
            }
        } else if let recorded, model.graph.outreach[person.id]?.contains(where: { $0.id == recorded }) == true {
            Card {
                HStack {
                    Text("Marked as contacted").font(.system(size: 17, weight: .bold))
                    Spacer()
                    Button("Undo") {
                        model.perform { try model.store.delete(recorded) }
                        self.recorded = nil
                    }.buttonStyle(.pill(.quiet))
                }.padding(.horizontal, 16).padding(.vertical, 6)
            }
        }
    }
}

private struct DetailsCard: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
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
        Card {
            ForEach(person.identities, id: \.self) { account($0) }
            if let unlinked, let decision = model.decisions.first(where: { $0.id == unlinked.decision }) {
                HStack(spacing: 12) {
                    TwoLines(title: unlinked.title, detail: unlinked.detail)
                    Spacer(minLength: 0)
                    Button("Undo") { model.undo(decision) }.buttonStyle(.pill(.quiet))
                }.padding(.horizontal, 16).padding(.vertical, 8)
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
            Button("Edit details") { sheet = .details }
                .buttonStyle(.plain).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent)
                .padding(.horizontal, 16).padding(.vertical, 11)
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
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            FactRow(label: person.labels[identity]?.capitalized ?? Self.label(identity), value: identity.kind == .linkedin ? identity.formatted : model.graph.name(of: identity),
                    url: identity.kind == .linkedin ? Reaching.linkedInURL(identity) : nil)
            Menu {
                Button("Belongs to someone else…", systemImage: "arrow.right") { moving = identity }
                Button("Unlink from \(person.firstName)", systemImage: "minus.circle") { unlink(identity) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    .frame(width: AppModel.isMac ? 28 : 44, height: AppModel.isMac ? 24 : 40).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Change \(Self.label(identity))")
            // The row ends with room for it.
            .padding(.leading, AppModel.isMac ? -12 : -16).padding(.trailing, AppModel.isMac ? 8 : 4)
        }
    }

    private func unlink(_ identity: Identity, movingTo other: Person? = nil) {
        // It may be on their contact, and nobody agreed to change that.
        let contacts = person.contactIdentities.contains(identity) ? ". Contacts stays as it is." : ""
        let detail = (other.map { "Now with \($0.name)" } ?? "Under To review, with its messages") + contacts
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
        if let versions = person.conflicts[key], let shown = versions.first {
            VStack(spacing: 0) {
                FactRow(label: label, value: text(shown))
                ForEach(versions.dropFirst(), id: \.self) { other in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("On \(model.deviceName(other.device))").font(.system(size: 14))
                            Text(text(other)).font(.system(size: 14, weight: .bold))
                        }
                        Spacer()
                        Button("Use this") { model.perform { try model.store.use(other, for: key, of: person.id) } }.buttonStyle(.pill(.filled(Theme.hue(person.id))))
                    }
                    .foregroundStyle(Theme.hue(person.id).ink)
                    .padding(12)
                    .background(Theme.hue(person.id).tint, in: .rect(cornerRadius: 16))
                    .padding(.horizontal, 12).padding(.bottom, 12)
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

    static let intervals: [(String, Int)] = [
        ("Every 2 weeks", 14), ("Every month", 30), ("Every 6 weeks", 42), ("Every 3 months", 91), ("Every 6 months", 182), ("Every year", 365),
    ]

    var body: some View {
        Card {
            choice("Remind me", interval) {
                Text("Never").tag(0)
                ForEach(Self.intervals, id: \.1) { Text($0.0).tag($0.1) }
                if let days = person.intervalDays, !Self.intervals.contains(where: { $0.1 == days }) { Text("Every \(days) days").tag(days) }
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
                    Text(readingStatus).font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(OnDeviceModel.problem != nil && !person.readsMessages).padding(.horizontal, 16).padding(.vertical, 10)
        }
        .font(.system(size: 15)).foregroundStyle(Theme.ink).tint(Theme.accent)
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
        }.padding(.horizontal, 16).padding(.vertical, 8)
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

private struct PersonActions: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    var body: some View {
        SectionTitle("More")
        Card {
            row("Log interaction") { sheet = .log }
            row("Merge with…") { sheet = .merge }
            ForEach(person.members.filter { $0 != person.id }, id: \.self) { member in
                row("Undo merge") { model.perform { try model.store.separate(member) } }
            }
        }
    }

    private func row(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).font(.system(size: 15)).foregroundStyle(Theme.ink).padding(.horizontal, 16).padding(.vertical, 11)
    }
}
