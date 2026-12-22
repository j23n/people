import PeopleKit
import SwiftUI

enum PersonSheet: Identifiable, Hashable {
    case message, call
    /// A new note, or an existing one to edit.
    case note(EntityID?)
    case log, details, merge
    /// Picks a day for a plan someone suggested.
    case plan(Nudge)
    #if os(iOS)
    case writeMessage(Identity), writeEmail(Identity), event(Date)
    #endif

    var id: Self { self }
    /// Shown as a popover on the Mac instead.
    var isPopover: Bool { AppModel.isMac && (self == .message || self == .call) }
}

/// Everything that can open on top of a person's page.
struct PersonSheets: ViewModifier {
    @Binding var sheet: PersonSheet?
    let person: Person
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.sheet(item: .init(get: { sheet?.isPopover == true ? nil : sheet }, set: { sheet = $0 })) { sheet in
            switch sheet {
            case .message: ReachList(person: person, kind: .message, sheet: $sheet).presentationDetents([.medium, .large])
            case .call: ReachList(person: person, kind: .call, sheet: $sheet).presentationDetents([.medium, .large])
            case let .note(id): NoteEditor(person: person, note: id.flatMap { id in model.graph.notes[person.id]?.first { $0.id == id } })
            case .log: LogEditor(person: person)
            case .details: DetailsEditor(person: person)
            case .merge: PersonPicker(title: "Who is \(person.firstName) the same as?", excluding: person.id) { other in
                model.perform { try model.store.merge(other, into: person.id) }
            }
            case let .plan(nudge): PlanEditor(person: person, nudge: nudge, sheet: $sheet)
            #if os(iOS)
            case let .writeMessage(identity): MessageComposer(to: identity) { sent in finish(sent, .message) }.ignoresSafeArea()
            case let .writeEmail(identity): MailComposer(to: identity) { sent in finish(sent, .email) }.ignoresSafeArea()
            case let .event(date): EventEditor(person: person, date: date) { self.sheet = nil }.ignoresSafeArea()
            #endif
            }
        }
    }

    /// Apple's sheets say whether Send was pressed, so the nudge can clear.
    private func finish(_ sent: Bool, _ channel: Channel) {
        sheet = nil
        if sent { model.perform { try model.store.recordOutreach(to: person.id, by: channel) } }
    }
}

/// The places to write to someone or call them, last used first. Every one
/// opens empty: the app fills in who it goes to and nothing else.
struct ReachList: View {
    enum Kind { case message, call }
    let person: Person
    let kind: Kind
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var lastUsed: Channel?
    @State private var reason: String?

    private static let messageChannels: [Channel] = [.message, .email, .signal, .linkedin]
    private static let callChannels: [Channel] = [.phone, .facetime, .facetimeAudio]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(kind == .message ? "Message \(person.firstName)" : "Call \(person.firstName)")
                    .font(.system(size: AppModel.isMac ? 18 : 26, weight: .bold)).tracking(-0.5).foregroundStyle(Theme.ink)
                if let reason { Text(reason).foregroundStyle(Theme.muted).padding(.top, 2) }
                if options.isEmpty {
                    Text("Add a \(kind == .message ? "number or email" : "number") for \(person.firstName) in Contacts first.").foregroundStyle(Theme.muted).padding(.top, 14)
                } else {
                    Card { ForEach(options) { option in Button { open(option) } label: { row(option) }.buttonStyle(.plain) } }.padding(.top, 14)
                }
            }
            .padding(AppModel.isMac ? 14 : 20)
        }
        .background(Theme.page)
        .task {
            let store = model.store, channels = kind == .message ? Self.messageChannels : Self.callChannels, now = model.now, person = person
            (lastUsed, reason) = await Task.detached {
                (try? store.history.lastChannel(with: person.identities, among: channels), (try? store.nudges(person.id, now: now))?.current.first?.detail)
            }.value
        }
    }

    private var options: [Reaching.Option] {
        kind == .message ? Reaching.messageOptions(for: person, lastUsed: lastUsed) : Reaching.callOptions(for: person, lastUsed: lastUsed)
    }

    private func row(_ option: Reaching.Option) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol(option.channel)).font(.system(size: 17, weight: .medium))
                .foregroundStyle(option == options.first ? Theme.onColour : Theme.ink)
                .frame(width: 42, height: 42)
                .background(option == options.first ? Theme.colour(person.id) : Theme.quiet, in: .rect(cornerRadius: 12))
            TwoLines(title: option.channel.name, detail: detail(option))
            Spacer(minLength: 0)
            Image(systemName: staysHere(option) ? "pencil" : "arrow.up.right").foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .contentShape(.rect)
    }

    private func symbol(_ channel: Channel) -> String {
        switch channel {
        case .message: "bubble.left"
        case .email: "envelope"
        case .signal: "message.badge.waveform"
        case .linkedin: "person.crop.square"
        case .facetime: "video"
        case .facetimeAudio: "headphones"
        default: "phone"
        }
    }

    private func staysHere(_ option: Reaching.Option) -> Bool {
        #if os(iOS)
        option.channel == .message && MessageComposer.isAvailable || option.channel == .email && MailComposer.isAvailable
        #else
        false
        #endif
    }

    private func detail(_ option: Reaching.Option) -> String {
        let name = person.firstName
        return switch option.channel {
        case .message where staysHere(option), .email where staysHere(option): "Write it here." + (option.channel == lastUsed ? " Last used with \(name)" : "")
        case .message: "Opens a new message to \(name)"
        case .email: "Opens a new email to \(name)"
        case .signal: "Opens your chat in Signal"
        case .linkedin: AppModel.isMac ? "Opens \(name)’s profile in your browser" : "Opens \(name)’s profile"
        case .phone: AppModel.isMac ? "\(option.identity.formatted), through your iPhone" : "\(option.identity.formatted). iOS asks before it dials"
        case .facetime: "Video call"
        default: "Voice call"
        }
    }

    private func open(_ option: Reaching.Option) {
        #if os(iOS)
        if staysHere(option) {
            sheet = option.channel == .message ? .writeMessage(option.identity) : .writeEmail(option.identity)
            return
        }
        #endif
        let address = option.identity.value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        guard let url = option.url ?? URL(string: option.channel == .email ? "mailto:\(address)" : "sms:\(address)") else { return }
        sheet = nil
        let opened = AppModel.OpenedApp(person: person.id, channel: option.channel)
        let model = model
        // macOS answers on a background thread.
        openURL(url) { @Sendable accepted in
            Task { @MainActor in
                if accepted { model.opened = opened } else { model.problem = "\(option.channel.name) couldn’t be opened. Is the app installed?" }
            }
        }
    }
}

/// Shared frame for the small forms.
struct FormSheet<Content: View>: View {
    let title: String
    let action: String
    var isReady = true
    let save: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { content }
                .formStyle(.grouped)
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button(action) { save(); dismiss() }.disabled(!isReady) }
                }
        }
        #if os(macOS)
        .frame(width: 460, height: 420)
        #endif
    }
}

struct NoteEditor: View {
    let person: Person
    let note: Note?
    @Environment(AppModel.self) private var model
    @State private var text = ""

    var body: some View {
        FormSheet(title: note == nil ? "Note about \(person.firstName)" : "Edit note", action: "Save", isReady: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            model.perform {
                if let note { try model.store.setNote(note.id, text: text) } else { try model.store.addNote(text, about: person.id) }
            }
        } content: {
            TextField("What do you want to remember?", text: $text, axis: .vertical).lineLimit(5...20)
        }
        .onAppear { text = note?.text ?? "" }
    }
}

/// Records contact that no source sees.
struct LogEditor: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var date = Date()
    @State private var channel = Channel.inPerson

    var body: some View {
        FormSheet(title: "Log time with \(person.firstName)", action: "Save") {
            model.perform { try model.store.addNote(text, about: person.id, on: date, channel: channel) }
        } content: {
            Picker("How", selection: $channel) {
                Text("In person").tag(Channel.inPerson)
                Text("Phone").tag(Channel.phone)
                Text("Signal").tag(Channel.signal)
                Text("Email").tag(Channel.email)
            }
            DatePicker("When", selection: $date, in: ...Date())
            TextField("Coffee at the harbour", text: $text, axis: .vertical).lineLimit(3...12)
        }
    }
}

struct PlanEditor: View {
    let person: Person
    let nudge: Nudge
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
    @State private var date = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()

    var body: some View {
        FormSheet(title: nudge.title, action: "Remind me") { remind() } content: {
            Section {
                DatePicker("Day", selection: $date, in: Date()..., displayedComponents: .date).datePickerStyle(.graphical)
            } footer: { Text("\(nudge.detail). You get a reminder on the day you pick.") }
            Button("Add to calendar too", systemImage: "calendar.badge.plus") {
                remind()
                #if os(iOS)
                sheet = .event(date)
                #else
                CalendarFile.open(title: person.name, date: date)
                sheet = nil
                #endif
            }
        }
    }

    private func remind() {
        model.perform {
            let source = nudge.id.hasPrefix("plan:") ? String(nudge.id.dropFirst(5)) : nil
            try model.store.addReminder(nudge.title, about: person.id, on: Calendar.current.startOfDay(for: date), source: source)
        }
    }
}

struct DetailsEditor: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var organisation = ""
    @State private var jobTitle = ""
    @State private var address = ""
    @State private var howMet = ""
    @State private var metThrough: EntityID?
    @State private var hasBirthday = false
    @State private var birthday = Date()
    @State private var knowsYear = false

    var body: some View {
        FormSheet(title: "Edit details", action: "Save", isReady: !name.isEmpty, save: save) {
            Section {
                TextField("Name", text: $name)
                TextField("Company", text: $organisation)
                TextField("Job title", text: $jobTitle)
                TextField("Home address", text: $address, axis: .vertical)
            } footer: { Text("Changes stay in this app. Apple Contacts isn’t changed.") }
            Section {
                Toggle("Birthday", isOn: $hasBirthday)
                if hasBirthday {
                    DatePicker("Date", selection: $birthday, displayedComponents: .date)
                    Toggle("The year is right", isOn: $knowsYear)
                }
            }
            Section {
                TextField("How you met", text: $howMet, axis: .vertical)
                Picker("Met through", selection: $metThrough) {
                    Text("Nobody").tag(EntityID?.none)
                    ForEach(model.graph.people.values.filter { $0.id != person.id }.sorted { $0.name < $1.name }) { Text($0.name).tag(EntityID?.some($0.id)) }
                }
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        name = person.name
        organisation = person.organisation ?? ""
        jobTitle = person.jobTitle ?? ""
        address = person.address ?? ""
        howMet = person.howMet ?? ""
        metThrough = model.graph.resolve(person.metThrough)
        if let known = person.birthday {
            hasBirthday = true
            knowsYear = known.year != nil
            birthday = Calendar.current.date(from: DateComponents(year: known.year ?? 2000, month: known.month, day: known.day)) ?? birthday
        }
    }

    /// Writes only what changed, so other fields keep following Contacts.
    private func save() {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: birthday)
        let newBirthday = hasBirthday ? Birthday(year: knowsYear ? parts.year : nil, month: parts.month ?? 1, day: parts.day ?? 1) : nil
        model.perform {
            try model.store.edit(person.id) { draft in
                if name != person.name { try draft.set(Field.name, name) }
                if organisation != person.organisation ?? "" { try draft.set(Field.organisation, organisation) }
                if jobTitle != person.jobTitle ?? "" { try draft.set(Field.jobTitle, jobTitle) }
                if address != person.address ?? "" { try draft.set(Field.address, address) }
                if howMet != person.howMet ?? "" { try draft.set(Field.howMet, howMet) }
                if metThrough != model.graph.resolve(person.metThrough) { try draft.set(Field.metThrough, metThrough) }
                if newBirthday != person.birthday { try draft.set(Field.birthday, newBirthday?.text ?? "") }
            }
        }
    }
}

struct PersonPicker: View {
    let title: String
    var excluding: EntityID?
    let pick: (EntityID) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List(matches) { person in
                Button {
                    pick(person.id)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        Avatar(person, size: 36)
                        Text(person.name).foregroundStyle(Theme.ink)
                        Spacer()
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
            }
            .searchable(text: $query, prompt: "Search people")
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 420, height: 480)
        #endif
    }

    private var matches: [Person] {
        model.graph.people.values.filter { $0.id != excluding && (query.isEmpty || $0.name.localizedStandardContains(query)) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
