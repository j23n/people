import PeopleKit
import SwiftUI

enum PersonSheet: Identifiable, Hashable {
    case message, call
    case details, merge
    /// Asks before deleting the person.
    case delete
    /// The system's pictures, its files, and then which part of one shows.
    case pickPhoto, pickPhotoFile, framePhoto(ChosenPicture)
    /// Picks a day for a plan someone suggested.
    case plan(Nudge)
    /// Sets a reminder, or changes one.
    case remind, reminder(Reminder)
    #if os(iOS)
    case writeMessage(Identity), writeEmail(Identity), event(Date)
    #endif

    var id: Self { self }
    /// Shown as a popover on the Mac instead.
    var isPopover: Bool { AppModel.isMac && (self == .message || self == .call) }
    /// Whether something else than a sheet shows it.
    var isElsewhere: Bool { isPopover || [.delete, .pickPhoto, .pickPhotoFile].contains(self) }
}

/// Everything that can open on top of a person's page.
struct PersonSheets: ViewModifier {
    @Binding var sheet: PersonSheet?
    let person: Person
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    func body(content: Content) -> some View {
        content.sheet(item: .init(get: { sheet?.isElsewhere == true ? nil : sheet }, set: { sheet = $0 })) { sheet in
            switch sheet {
            case .message: ReachList(person: person, kind: .message, sheet: $sheet).presentationDetents([.medium, .large])
            case .call: ReachList(person: person, kind: .call, sheet: $sheet).presentationDetents([.medium, .large])
            case .details: DetailsEditor(person: person)
            case .merge: PersonPicker(title: "Merge with", excluding: person.id) { other in
                model.perform { try model.store.merge(other, into: person.id) }
            }
            case let .plan(nudge): PlanEditor(person: person, nudge: nudge, sheet: $sheet)
            case .remind: ReminderEditor(about: [person.id]) { model.remind($0, of: person.id) }
            case let .reminder(reminder):
                ReminderEditor(changing: NewReminder(title: reminder.title, date: model.graph.day(of: reminder)), about: [person.id]) { new in
                    model.perform { try model.store.setReminder(reminder, new.title, on: new.date) }
                } delete: { model.perform { try model.store.delete(reminder.id) } }
            #if os(iOS)
            case let .writeMessage(identity): MessageComposer(to: identity) { sent in finish(sent, .message) }.ignoresSafeArea()
            case let .writeEmail(identity): MailComposer(to: identity) { sent in finish(sent, .email) }.ignoresSafeArea()
            case let .event(date): EventEditor(person: person, date: date) { identifier in
                self.sheet = nil
                if let identifier { model.perform { try model.store.linkNewEvent(identifier, to: person.id) } }
            }.ignoresSafeArea()
            #endif
            case let .framePhoto(picture): PhotoFraming(person: person, picture: picture)
            case .delete, .pickPhoto, .pickPhotoFile: EmptyView()
            }
        }
        .modifier(PhotoPicking(sheet: $sheet))
        .alert("Delete \(person.name)?", isPresented: .init(get: { sheet == .delete }, set: { if !$0, sheet == .delete { sheet = nil } })) {
            Button("Delete", role: .destructive) {
                model.delete([person])
                navigator.leave()
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Deletes their notes, reminders and details in this app, on all your devices. Messages and calls stay in the log, and Contacts stays as it is.") }
    }

    /// Apple's sheets say whether Send was pressed, so the nudge can clear.
    private func finish(_ sent: Bool, _ channel: Channel) {
        sheet = nil
        if sent { model.perform { try model.store.recordOutreach(to: person.id, by: channel, at: model.now) } }
    }
}

extension View {
    /// On the Mac the choices open beside the button. The iPhone uses a sheet.
    func reachPopover(_ kind: ReachList.Kind, person: Person, sheet: Binding<PersonSheet?>) -> some View {
        let which: PersonSheet = kind == .call ? .call : .message
        return popover(isPresented: .init(get: { AppModel.isMac && sheet.wrappedValue == which }, set: { if !$0, sheet.wrappedValue == which { sheet.wrappedValue = nil } }), arrowEdge: .bottom) {
            ReachList(person: person, kind: kind, sheet: sheet).frame(width: 300).environment(\.isInColumn, false)
        }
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
                    .font(.system(size: AppModel.isMac ? 18 : 26, weight: .bold)).tracking(-0.2).foregroundStyle(Theme.ink)
                if let reason { Text(reason).foregroundStyle(Theme.muted).padding(.top, 2) }
                if options.isEmpty {
                    Text(kind == .message ? "No number or email" : "No number").foregroundStyle(Theme.muted).padding(.top, 14)
                } else {
                    Card { ForEach(options) { option in Button { open(option) } label: { row(option) }.buttonStyle(.plain) } }.padding(.top, 14)
                }
            }
            .padding(AppModel.isMac ? 14 : 20).frame(maxWidth: .infinity, alignment: .leading)
        }
        // A popover grows with what loads after it opened, so it needs no
        // scroll bar.
        .fixedSize(horizontal: false, vertical: AppModel.isMac).scrollIndicators(AppModel.isMac ? .never : .automatic)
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
            ChannelIcon(channel: option.channel, size: 17)
                .foregroundStyle((option == options.first ? Theme.hue(person.id) : .grey).ink)
                .frame(width: 42, height: 42)
                .background(option == options.first ? Theme.hue(person.id).mid : Hue.grey.tint, in: .rect(cornerRadius: 14))
            TwoLines(title: option.channel.name, detail: detail(option))
            Spacer(minLength: 0)
            Image(systemName: staysHere(option) ? "pencil" : "arrow.up.right").foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .contentShape(.rect)
    }

    private func staysHere(_ option: Reaching.Option) -> Bool {
        #if os(iOS)
        option.channel == .message && MessageComposer.isAvailable || option.channel == .email && MailComposer.isAvailable
        #else
        false
        #endif
    }

    private func detail(_ option: Reaching.Option) -> String {
        (option.identity.kind == .linkedin ? "Profile" : option.identity.formatted) + (option.channel == lastUsed ? ", last used" : "")
    }

    private func open(_ option: Reaching.Option) {
        #if os(iOS)
        if staysHere(option) {
            sheet = option.channel == .message ? .writeMessage(option.identity) : .writeEmail(option.identity)
            return
        }
        #endif
        sheet = nil
        model.open(option, with: openURL)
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
            } footer: { Text(nudge.detail) }
            Button("Add to calendar", systemImage: "calendar.badge.plus") {
                remind()
                #if os(iOS)
                sheet = .event(date)
                #else
                let identifier = CalendarFile.open(title: person.name, date: date)
                model.perform { try model.store.linkNewEvent(identifier, to: person.id) }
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
    /// A phone number or an email address to add.
    @State private var added = ""
    @State private var organisation = ""
    @State private var jobTitle = ""
    @State private var address = ""
    @State private var howMet = ""
    @State private var metThrough: EntityID?
    @State private var hasBirthday = false
    @State private var birthday = Date()
    @State private var knowsYear = false
    @State private var hasDied = false
    @State private var deathday = Date()
    @State private var knowsDeathYear = true

    var body: some View {
        FormSheet(title: "Edit details", action: "Save", isReady: !trimmedName.isEmpty && (typed.isEmpty || (identity != nil && owner == nil)), save: save) {
            Section {
                TextField("Name", text: $name)
                TextField("Company", text: $organisation)
                TextField("Job title", text: $jobTitle)
                TextField("Home address", text: $address, axis: .vertical)
            } footer: { if model.contacts.isOff { Text("Apple Contacts stays as it is") } }
            Section {
                TextField("Add a number or email", text: $added).autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
            } footer: {
                if let owner { Text(owner.id == person.id ? "Already here" : "Belongs to \(owner.name)") }
                else if !typed.isEmpty, identity == nil { Text("Not a whole number or address yet") }
            }
            Section {
                Toggle("Birthday", isOn: $hasBirthday)
                if hasBirthday {
                    DatePicker("Date", selection: $birthday, displayedComponents: .date)
                    Toggle("Include year", isOn: $knowsYear)
                }
            }
            Section {
                Toggle("Died", isOn: $hasDied)
                if hasDied {
                    DatePicker("Date", selection: $deathday, in: ...model.now, displayedComponents: .date)
                    Toggle("Include year", isOn: $knowsDeathYear)
                }
            } footer: { if hasDied { Text("You get a reminder on this day and on their birthday, and none to be in touch") } }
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

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var typed: String { added.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var identity: Identity? { Identity(typed: typed, region: Locale.current.region?.identifier ?? "DE") }
    /// Who has what was typed.
    private var owner: Person? { identity.flatMap { model.graph.person(model.graph.owner(of: $0)) } }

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
            birthday = Self.date(known) ?? birthday
        }
        deathday = person.deathday.flatMap(Self.date) ?? model.now
        hasDied = person.hasDied
        knowsDeathYear = person.deathday.map { $0.year != nil } ?? true
    }

    /// Without a year, one that has a 29 February.
    private static func date(_ day: Birthday) -> Date? { Calendar.current.date(from: DateComponents(year: day.year ?? 2000, month: day.month, day: day.day)) }

    private static func day(_ date: Date, hasYear: Bool) -> Birthday {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return Birthday(year: hasYear ? parts.year : nil, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// Writes only what changed, so other fields keep following Contacts.
    private func save() {
        let newBirthday = hasBirthday ? Self.day(birthday, hasYear: knowsYear) : nil, newDeathday = hasDied ? Self.day(deathday, hasYear: knowsDeathYear) : nil
        var values: [ContactEdit.Detail: String] = [:], edits: [ContactEdit] = []
        if trimmedName != person.name { values[.name] = trimmedName }
        if organisation != person.organisation ?? "" { values[.organisation] = organisation }
        if jobTitle != person.jobTitle ?? "" { values[.jobTitle] = jobTitle }
        if address != person.address ?? "" { values[.address] = address }
        if newBirthday != person.birthday { values[.birthday] = newBirthday?.text ?? "" }
        if newDeathday != person.deathday { values[.deathday] = newDeathday?.text ?? "" }
        model.perform {
            edits = try model.store.setDetails(values, of: person.id)
            try model.store.edit(person.id) { draft in
                if howMet != person.howMet ?? "" { draft.set(Field.howMet, howMet) }
                if metThrough != model.graph.resolve(person.metThrough) { draft.set(Field.metThrough, metThrough) }
            }
        }
        // What was there before is among the edits.
        func added(_ detail: ContactEdit.Detail) -> String? { edits.contains { if case .detail(detail, _, _) = $0 { true } else { false } } ? nil : values[detail].flatMap { $0.isEmpty ? nil : $0 } }
        let details = ContactDetails(birthday: added(.birthday).flatMap(Birthday.init), deathday: added(.deathday).flatMap(Birthday.init), address: added(.address), edits: edits)
        if !details.isEmpty { model.decide(nil, person.name, adding: .init(person: person.id, details: details)) {} }
        if let identity, owner == nil {
            model.link(identity, "\(identity.formatted) is \(trimmedName)", adding: .init(person: person.id, details: identity.contactDetails(in: model.graph)))
        }
    }
}

/// Asks for the number or address that someone uses now.
struct IdentityEditor: View {
    let person: Person
    let old: Identity
    @Environment(AppModel.self) private var model
    @State private var text = ""

    var body: some View {
        FormSheet(title: old.kind == .email ? "Change email" : "Change number", action: "Save", isReady: new != nil && problem == nil) {
            if let new { model.replace(old, with: new, of: person) }
        } content: {
            Section {
                TextField(old.kind == .email ? "Email" : "Number", text: $text).autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never).keyboardType(old.kind == .email ? .emailAddress : .phonePad)
                    #endif
            } footer: { Text(problem ?? "The old one stays here, with its messages") }
        }
        .onAppear { text = old.formatted }
    }

    private var new: Identity? { Identity(typed: text.trimmingCharacters(in: .whitespacesAndNewlines), region: Locale.current.region?.identifier ?? "DE").flatMap { $0.kind == old.kind && $0 != old ? $0 : nil } }

    private var problem: String? {
        guard let new else { return text == old.formatted ? nil : old.kind == .email ? "Not a whole address yet" : "Not a whole number yet" }
        guard let owner = model.graph.person(model.graph.owner(of: new)) else { return nil }
        // One they used before can come back.
        if owner.id == person.id { return person.replaced[new] == nil ? "Already here" : nil }
        return "Belongs to \(owner.name)"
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
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 26, weight: .bold)).tracking(-0.2).accessibilityAddTraits(.isHeader)
            SearchField(prompt: "Search people", text: $query)
            ScrollView {
                LazyVStack(spacing: 0) { ForEach(matches) { row($0) } }.padding(.vertical, 6).onCard(hasShadow: false)
            }
            Button("Cancel") { dismiss() }.buttonStyle(.pill(.plain, fills: true)).keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .foregroundStyle(Theme.ink)
        .background(Theme.page)
        #if os(macOS)
        .frame(width: 440, height: 560)
        #endif
    }

    private func row(_ person: Person) -> some View {
        Button {
            pick(person.id)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Avatar(person, size: 36)
                Text(person.name)
                Spacer()
            }.padding(.horizontal, 14).padding(.vertical, 7).contentShape(.rect)
        }.buttonStyle(.plain)
    }

    private var matches: [Person] {
        model.graph.people.values.filter { $0.id != excluding && (query.isEmpty || $0.name.localizedStandardContains(query)) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
