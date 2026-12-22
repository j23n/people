import PeopleKit
import SwiftUI

/// One person: how to reach them, why to, and everything between you.
struct PersonPage: View {
    let id: EntityID
    @Environment(AppModel.self) private var model
    @State private var timeline: [TimelineEntry] = []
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
                        ForEach(nudges) { NudgeCard(nudge: $0, person: person, sheet: $sheet, isInline: true) }
                    }
                    .padding(.horizontal, 16).padding(.top, 16)
                    VStack(spacing: 0) {
                        SectionTitle("Between you")
                        TimelineCard(entries: timeline, sheet: $sheet)
                        SectionTitle("Details")
                        DetailsCard(person: person, sheet: $sheet)
                        SectionTitle("Keep in touch")
                        KeepInTouchCard(person: person)
                        PersonActions(person: person, sheet: $sheet)
                    }
                    .padding(.horizontal, 16).padding(.bottom, 32)
                }
            }
            .background(Theme.page)
            .ignoresSafeArea(edges: AppModel.isMac ? [] : .top)
            .modifier(PersonSheets(sheet: $sheet, person: person))
            .task(id: Reload(id: id, revision: model.revision)) { await load() }
        } else {
            ContentUnavailableView("No one here", systemImage: "person")
        }
    }

    private struct Reload: Equatable { var id: EntityID; var revision: Int }

    private func load() async {
        timeline = await model.timeline(.person(id))
        let store = model.store, now = model.now, id = id
        if let result = await Task.detached(operation: { try? store.nudges(id, now: now) }).value { (nudges, due) = (result.current, result.due) }
    }

    private var subtitle: String {
        let phrases = model.phrases
        let last = model.people.first { $0.id == .person(model.graph.resolve(id) ?? id) }?.lastContact
        var text = last.map { contact in
            phrases.days(from: contact.date, to: model.now) < 1 ? "Last spoke today." : "Spoke \(phrases.ago(contact.date).lowercased())."
        } ?? "No contact on record yet."
        if let due { text += due > model.now ? " Next nudge \(phrases.long(due))" : " Time to catch up" }
        return text
    }
}

private struct PersonHeader: View {
    let person: Person
    let subtitle: String
    @Binding var sheet: PersonSheet?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(person.name)
                .font(.system(size: AppModel.isMac ? 34 : 44, weight: .bold)).tracking(-1.4)
                .lineLimit(3).minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.system(size: AppModel.isMac ? 14 : 16, weight: .medium)).padding(.top, 4)
            if let role { Text(role).font(.system(size: 14)).padding(.top, 2) }
            HStack(spacing: 8) {
                button("Message", "bubble.left") { sheet = .message }
                    .popover(isPresented: shows(.message), arrowEdge: .bottom) { ReachList(person: person, kind: .message, sheet: $sheet).frame(width: 300) }
                button("Call", "phone") { sheet = .call }
                    .popover(isPresented: shows(.call), arrowEdge: .bottom) { ReachList(person: person, kind: .call, sheet: $sheet).frame(width: 300) }
                button("Add note", "pencil") { sheet = .note(nil) }
            }
            .padding(.top, 16)
        }
        .foregroundStyle(Theme.onColour)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.bottom, 18)
        .padding(.top, AppModel.isMac ? 28 : 108)
        .background(Theme.colour(person.id))
    }

    private var role: String? {
        let parts = [person.jobTitle, person.organisation == person.name ? nil : person.organisation].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// On the Mac the choices open beside the button. The iPhone uses a sheet.
    private func shows(_ which: PersonSheet) -> Binding<Bool> {
        .init(get: { AppModel.isMac && sheet == which }, set: { if !$0, sheet == which { sheet = nil } })
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                Text(title).font(.system(size: AppModel.isMac ? 12 : 14, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: AppModel.isMac ? 52 : 62)
            .background(.white, in: .rect(cornerRadius: 16))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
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
                    Text("Other apps don’t tell us. This also clears by itself once your Mac imports the message or call.")
                        .font(.system(size: 15))
                    HStack(spacing: 8) {
                        Button("Yes, clear it") {
                            model.perform { recorded = try model.store.recordOutreach(to: person.id, by: opened.channel) }
                            model.opened = nil
                        }.buttonStyle(.pill(.primary, fills: true))
                        Button("Not yet") { model.opened = nil }.buttonStyle(.pill(.quiet, fills: true))
                    }.padding(.top, 8)
                }.padding(16)
            }
        } else if let recorded, model.graph.outreach[person.id]?.contains(where: { $0.id == recorded }) == true {
            Card {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Nudge cleared").font(.system(size: 19, weight: .bold))
                        Text("The message or call joins the timeline after your Mac imports it.").font(.system(size: 15))
                    }
                    Spacer()
                    Button("Undo") {
                        model.perform { try model.store.delete(recorded) }
                        self.recorded = nil
                    }.buttonStyle(.pill(.quiet))
                }.padding(16)
            }
        }
    }
}

struct TimelineCard: View {
    let entries: [TimelineEntry]
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    var body: some View {
        if entries.isEmpty {
            Card { Text("Messages, calls, meetings and your notes will show up here.").foregroundStyle(Theme.muted).padding(16) }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(entries) { entry in
                    if entry.id != entries.first?.id { Theme.line.frame(height: 1) }
                    row(entry)
                }
            }
            .background(Theme.card)
            .clipShape(.rect(cornerRadius: 18))
        }
    }

    private func row(_ entry: TimelineEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.system(size: AppModel.isMac ? 14 : 16, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(6)
                Text(entry.detail).font(.system(size: AppModel.isMac ? 13 : 14)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            Text(model.phrases.days(from: entry.date, to: model.now) == 0 ? "Today" : model.phrases.short(entry.date))
                .font(.system(size: AppModel.isMac ? 13 : 14)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .contextMenu {
            if let entity = entry.entity {
                if entry.kind == .note { Button("Edit note", systemImage: "pencil") { sheet = .note(entity) } }
                Button("Delete", systemImage: "trash", role: .destructive) { model.perform { try model.store.delete(entity) } }
            }
            Button("Copy", systemImage: "doc.on.doc") { copyText(entry.title) }
        }
        .onTapGesture { if let entity = entry.entity, entry.kind == .note { sheet = .note(entity) } }
        .accessibilityElement(children: .combine)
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

private struct DetailsCard: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            ForEach(person.identities, id: \.self) { identity in
                if identity.kind == .linkedin {
                    FactRow(label: "LinkedIn", value: identity.value)
                } else {
                    FactRow(label: person.labels[identity]?.capitalized ?? (identity.kind == .email ? "Email" : "Phone"), value: identity.formatted)
                }
            }
            field("Home", Field.address, person.address)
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
                .buttonStyle(.plain).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                .padding(.horizontal, 16).padding(.vertical, 13)
        }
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
                            Text("\(sentence(model.deviceName(other.device))) said").font(.system(size: 14))
                            Text(text(other)).font(.system(size: 14, weight: .bold))
                        }
                        Spacer()
                        Button("Use this") { model.perform { try model.store.use(other, for: key, of: person.id) } }.buttonStyle(.pill(.onColour))
                    }
                    .foregroundStyle(Theme.onColour)
                    .padding(12)
                    .background(Theme.colour(person.id).mix(with: .white, by: 0.7), in: .rect(cornerRadius: 14))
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
            Picker("Remind me", selection: interval) {
                Text("Never").tag(0)
                ForEach(Self.intervals, id: \.1) { Text($0.0).tag($0.1) }
                if let days = person.intervalDays, !Self.intervals.contains(where: { $0.1 == days }) { Text("Every \(days) days").tag(days) }
            }.padding(.horizontal, 16).padding(.vertical, 8)
            if person.birthday != nil {
                Picker("Before their birthday", selection: lead) {
                    Text("On the day").tag(0)
                    Text("1 day").tag(1)
                    Text("3 days").tag(3)
                    Text("1 week").tag(7)
                    Text("2 weeks").tag(14)
                }.padding(.horizontal, 16).padding(.vertical, 8)
            }
            Toggle("Personal", isOn: tag(Person.personal)).padding(.horizontal, 16).padding(.vertical, 8)
            Toggle("Work", isOn: tag(Person.work)).padding(.horizontal, 16).padding(.vertical, 8)
            Toggle(isOn: reads) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Spot questions and plans")
                    Text("Looks at what you two write, on this device only, to remind you of an unanswered question or a plan. It sometimes guesses wrong.")
                        .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .font(.system(size: 15)).foregroundStyle(Theme.ink).tint(Theme.green)
        #if os(macOS)
        .toggleStyle(.switch)
        #endif
    }

    private func set(_ body: @escaping (EntityStore.Draft) throws -> Void) { model.perform { try model.store.edit(person.id, body) } }
    private var interval: Binding<Int> { .init(get: { person.intervalDays ?? 0 }, set: { value in set { try $0.set(Field.intervalDays, value) } }) }
    private var lead: Binding<Int> { .init(get: { person.birthdayLeadDays }, set: { value in set { try $0.set(Field.birthdayLeadDays, value) } }) }
    private var reads: Binding<Bool> { .init(get: { person.readsMessages }, set: { value in set { try $0.set(Field.readsMessages, value) } }) }
    private func tag(_ name: String) -> Binding<Bool> {
        .init(get: { person.tags.contains(name) }, set: { value in model.perform { try model.store.setTag(name, on: person.id, to: value) } })
    }
}

private struct PersonActions: View {
    let person: Person
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
    @State private var confirmsExclusion = false

    var body: some View {
        SectionTitle("More")
        Card {
            row("Log a coffee, visit or call") { sheet = .log }
            row("Same as someone else…") { sheet = .merge }
            ForEach(person.members.filter { $0 != person.id }, id: \.self) { member in
                row("Separate a person joined to \(person.firstName)") { model.perform { try model.store.separate(member) } }
            }
            if isExcluded {
                row("Keep messages with \(person.firstName) again") {
                    model.perform { for identity in excluded { try model.store.include(identity) } }
                }
            } else {
                Button("Stop keeping messages with \(person.firstName)", role: .destructive) { confirmsExclusion = true }
                    .buttonStyle(.plain).font(.system(size: 15)).foregroundStyle(Theme.danger).padding(.horizontal, 16).padding(.vertical, 13)
                    .confirmationDialog("Stop keeping messages with \(person.firstName)?", isPresented: $confirmsExclusion, titleVisibility: .visible) {
                        Button("Erase and stop keeping", role: .destructive) {
                            model.perform { for identity in person.identities where identity.kind != .linkedin { try model.store.exclude(identity) } }
                        }
                    } message: { Text("This app’s copies of your one-to-one history are erased on all your devices. The originals in Messages stay.") }
            }
        }
    }

    private var excluded: [Identity] { person.identities.filter { model.graph.exclusions.contains($0.key) } }
    private var isExcluded: Bool { !excluded.isEmpty }

    private func row(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).font(.system(size: 15)).foregroundStyle(Theme.ink).padding(.horizontal, 16).padding(.vertical, 13)
    }
}
