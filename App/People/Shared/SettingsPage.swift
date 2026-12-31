import PeopleImport
import PeopleKit
import SwiftUI

/// The Settings of the iPhone and iPad, and the General tab of the Mac's
/// Settings window, which has a tab for sync.
struct SettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var place = Place.overview

    private enum Place { case overview, missing, sync, acknowledgments }
    /// For the pages that lead back here.
    static var title: String { AppModel.isMac ? "General" : "Settings" }

    var body: some View {
        switch place {
        case .overview:
            overview
                #if DEBUG
                .onAppear {
                    if UserDefaults.standard.bool(forKey: "missing") { place = .missing }
                    if UserDefaults.standard.bool(forKey: "acknowledgments") { place = .acknowledgments }
                    if !AppModel.isMac, UserDefaults.standard.string(forKey: "tab") == "sync" { place = .sync }
                }
                #endif
        case .missing: MissingContactsPage { place = .overview }
        case .sync: SyncPage { place = .overview }
        case .acknowledgments: AcknowledgmentsPage { place = .overview }
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if os(iOS)
                HStack {
                    PageTitle(title: "Settings")
                    if !Theme.isDense { Button("Done") { model.showsSettings = false }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.accent).frame(minHeight: 44).contentShape(.rect) }
                }
                Card { SyncLinkRow { place = .sync } }.padding(.top, 14)
                #endif
                ContactsSection { place = .missing }
                PhotosSection()
                if model.canShareWithDays { DaysSection() }
                if model.canShareWithPellicola { PellicolaSection() }
                #if os(iOS)
                NotificationsSection()
                LockSection()
                #endif
                SectionTitle("About")
                Card { LinkRow(title: "Acknowledgments", value: "") { place = .acknowledgments } }
            }
            .frame(maxWidth: 640)
            #if os(macOS)
            .settingsPadding()
            #else
            .pagePadding()
            #endif
            .frame(maxWidth: .infinity)
        }
        #if DEBUG
        // For Scripts/screenshots.sh.
        .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "end") ? .bottom : nil)
        #endif
        .background(Theme.page)
        .denseText()
        .task { await model.contacts.refresh() }
    }
}

#if os(iOS)
/// How sync is, and the way to its page. On the Mac, the sidebar has it.
private struct SyncLinkRow: View {
    let action: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SyncStatusRow(model: model.syncModel).foregroundStyle(Theme.ink)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            }.padding(.horizontal, 16).padding(.vertical, Theme.row(12)).contentShape(.rect)
        }.buttonStyle(.plain)
    }
}
#endif

private struct ContactsSection: View {
    let showMissing: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var contacts = model.contacts
        SectionTitle("Apple Contacts")
        if contacts.permission == .denied { NoContactsAccess() } else {
            Card {
                HStack(spacing: 12) {
                    TwoLines(title: "Save to Contacts", detail: "When you add or change something")
                    Spacer(minLength: 0)
                    Picker("Save to Contacts", selection: $contacts.saving) {
                        ForEach(ContactsModel.Saving.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                }.padding(.horizontal, 16).padding(.vertical, Theme.row(10))
                if contacts.permission == .allowed {
                    LinkRow(title: "Not in Contacts", value: ContactChange.count(contacts.changes), action: showMissing)
                } else {
                    HStack(spacing: 8) {
                        Text("Not in Contacts").fontWeight(.semibold).foregroundStyle(Theme.ink)
                        Spacer(minLength: 0)
                        Button("Allow access") { Task { await contacts.allow() } }.buttonStyle(.pill(.quiet))
                    }.padding(.horizontal, 16).padding(.vertical, Theme.row(8))
                }
                if let copy = contacts.copy { CopyRow(copy: copy) }
            }
            Text("Adds people, numbers, emails, addresses, birthdays, death days, LinkedIn profiles and photos, and changes what you edit here. Always asks before it takes anything out.")
                .font(.system(size: Theme.small)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 10)
        }
    }
}

private struct PhotosSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SectionTitle("Photos")
        Card {
            Toggle(isOn: .init(get: { model.usesPhotos }, set: { model.usesPhotos = $0 })) {
                TwoLines(title: "Use photos", detail: "Yours, and those from Contacts, Signal and LinkedIn").frame(maxWidth: .infinity, alignment: .leading)
            }
            .tint(Theme.accent).padding(.horizontal, 16).padding(.vertical, Theme.row(10))
            #if os(macOS)
            .toggleStyle(.switch)
            #endif
        }
    }
}

private struct DaysSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SectionTitle("Days")
        Card {
            SwitchRow("Share people with Days", "So your calendar shows who your guests are", $model.sharesWithDays)
            if model.sharesWithDays {
                Divider().padding(.horizontal, 16)
                SwitchRow("Include notes", "The latest one about each person", $model.sharesNotesWithDays)
            }
            Divider().padding(.horizontal, 16)
            TwoLines(title: "Events from Days", detail: events).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, Theme.row(10))
        }
        Text(model.daysProblem ?? "Days gets names, photos, emails, birthdays, circles, a group or company, when you were last in touch and who is due. It’s encrypted, and only Days on this \(AppModel.device) can read it.")
            .font(.system(size: Theme.small)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 10)
    }

    private var events: String {
        if let problem = model.daysEventsProblem { return problem }
        return switch model.daysEvents {
        case nil: "Off. Turn them on in Days’ settings, under People"
        case 1: "1 event"
        case let count?: "\(count.formatted()) events"
        }
    }
}

private struct PellicolaSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SectionTitle("Pellicola")
        Card {
            SwitchRow("Share people with Pellicola", "So it can say who is on your photos", $model.sharesWithPellicola)
            if model.sharesWithPellicola {
                Divider().padding(.horizontal, 16)
                TwoLines(title: "Photos in Pellicola", detail: photos).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, Theme.row(10))
                if model.usesPhotos {
                    Divider().padding(.horizontal, 16)
                    SwitchRow("Use photos from Pellicola", "The picture it shows for each linked person", $model.usesPellicolaPhotos)
                }
            }
        }
        Text(model.pellicolaProblem ?? about)
            .font(.system(size: Theme.small)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 10)
    }

    private var about: String {
        let names = "Pellicola gets only names, also those in Contacts. They’re encrypted, and only Pellicola on this \(AppModel.device) can read them. Pellicola has no lock of its own."
        guard model.sharesWithPellicola, model.usesPhotos else { return names }
        return names + "\n\nA picture that you chose in Pellicola goes before the photo from Contacts. One that Pellicola picked shows only for people without a photo. They stay on this \(AppModel.device), and never go to Contacts.\(model.sharesWithDays ? " Days gets them too." : "")"
    }

    private var photos: String {
        if let problem = model.pellicolaPhotosProblem { return problem }
        return switch model.pellicolaPhotos?.count {
        case nil: "None yet. Turn on People in Pellicola’s settings too"
        case 0: "None yet. Say in Pellicola who someone is"
        case 1: "Of 1 person"
        case let count?: "Of \(count.formatted()) people"
        }
    }
}

private struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String, _ isOn: Binding<Bool>) { (self.title, self.detail, _isOn) = (title, detail, isOn) }

    var body: some View {
        Toggle(isOn: $isOn) { TwoLines(title: title, detail: detail).frame(maxWidth: .infinity, alignment: .leading) }
            .tint(Theme.accent).padding(.horizontal, 16).padding(.vertical, Theme.row(10))
            #if os(macOS)
            .toggleStyle(.switch)
            #endif
    }
}

#if os(iOS)
private struct NotificationsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SectionTitle("Notifications")
        Card {
            ForEach(Notice.Kind.allCases, id: \.self) { kind in
                Toggle(isOn: .init(get: { model.noticeKinds.contains(kind) }, set: { model.show(kind, $0) })) {
                    TwoLines(title: kind.title, detail: kind.detail).frame(maxWidth: .infinity, alignment: .leading)
                }.tint(Theme.accent).padding(.horizontal, 16).padding(.vertical, Theme.row(10))
            }
        }
    }
}

private struct LockSection: View {
    @Environment(AppModel.self) private var model
    /// Moves the switch right away, and back if the owner doesn't confirm.
    @State private var isTurningOff = false

    var body: some View {
        SectionTitle("Privacy")
        Card {
            Toggle(isOn: .init(get: { model.usesLock && !isTurningOff }, set: set)) {
                TwoLines(title: "Lock People", detail: "Opens with \(DeviceOwner.method)").frame(maxWidth: .infinity, alignment: .leading)
            }.tint(Theme.accent).padding(.horizontal, 16).padding(.vertical, Theme.row(10))
        }
    }

    private func set(_ isOn: Bool) {
        isTurningOff = !isOn
        Task {
            await model.setUsesLock(isOn)
            isTurningOff = false
        }
    }
}

private extension Notice.Kind {
    var title: String {
        switch self {
        case .getInTouch: "Get in touch"
        case .birthdays: "Birthdays"
        case .reminders: "Reminders"
        case .meetings: "Ask after meetings"
        }
    }

    var detail: String {
        switch self {
        case .getInTouch: "Who is up today, all in one"
        case .birthdays: "One for each, and for death days"
        case .reminders: "One for each, on its day"
        case .meetings: "To write a note about whoever was there"
        }
    }
}
#endif

/// The copy of all contacts from before the first save.
private struct CopyRow: View {
    let copy: URL

    var body: some View {
        HStack(spacing: 12) {
            TwoLines(title: "Copy of your contacts", detail: "From before the first save")
            Spacer(minLength: 0)
            #if os(macOS)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copy]) }.buttonStyle(.pill(.quiet))
            #else
            ShareLink("Share", item: copy).buttonStyle(.pill(.quiet))
            #endif
        }.padding(.horizontal, 16).padding(.vertical, Theme.row(10))
    }
}

struct NoContactsAccess: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("No access to Contacts").font(.system(size: 18, weight: .bold))
                Text("Allow full access to save people there. New names and numbers stay in this app until then.").font(.system(size: Theme.text))
            }
            Button("Open Settings") { if let url = Self.settings { openURL(url) } }.buttonStyle(.pill(.filled(.yellow)))
        }.colourCard(.yellow, padding: 16)
    }

    private static var settings: URL? {
        #if os(macOS)
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts")
        #else
        URL(string: UIApplication.openSettingsURLString)
        #endif
    }
}

extension ContactChange {
    var isNew: Bool { target == .new }

    /// "4 new people, 5 updates"
    static func count(_ changes: [ContactChange]) -> String {
        let new = changes.count(where: \.isNew), updates = changes.count - new
        let parts = [new == 0 ? nil : new == 1 ? "1 new person" : "\(new) new people", updates == 0 ? nil : updates == 1 ? "1 update" : "\(updates) updates"].compactMap { $0 }
        return parts.isEmpty ? "Nothing missing" : parts.joined(separator: ", ")
    }
}

/// Everything the app knows that Contacts doesn't, to save at once.
struct MissingContactsPage: View {
    let back: () -> Void
    @Environment(AppModel.self) private var model
    @State private var isLeftOut: Set<EntityID> = []
    @State private var picked: [EntityID: Pick] = [:]

    /// The answer to which contact someone is.
    private enum Pick: Hashable { case contact(String), new }

    private var contacts: ContactsModel { model.contacts }
    private var chosen: [ContactSaver.Item] { contacts.changes.compactMap(item) }

    var body: some View {
        let chosen = chosen
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BackButton(SettingsPage.title, action: back)
                HStack(alignment: .top, spacing: 8) {
                    PageTitle(title: "Not in Contacts", subtitle: ContactChange.count(contacts.changes)).lineLimit(1).minimumScaleFactor(0.8)
                    if !contacts.changes.isEmpty { selectAll(chosen.isEmpty) }
                    if AppModel.isMac { save(chosen) }
                }
                if contacts.permission == .denied { NoContactsAccess().padding(.top, 14) }
                saved
                section("New people", contacts.changes.filter(\.isNew))
                section("Updates to existing contacts", contacts.changes.filter { if case .existing = $0.target { true } else { false } })
                section("Which contact?", contacts.changes.filter { if case .unclear = $0.target { true } else { false } })
            }
            .frame(maxWidth: 640)
            .backPagePadding()
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !AppModel.isMac, !contacts.changes.isEmpty {
                save(chosen).padding(.horizontal, 16).padding(.top, 24).padding(.bottom, 12)
                    // The list fades out behind the button.
                    .background { LinearGradient(colors: [Theme.page.opacity(0), Theme.page], startPoint: .top, endPoint: .center).ignoresSafeArea() }
            }
        }
        .background(Theme.page)
        .denseText()
        .task { await contacts.refresh() }
    }

    // MARK: Choosing

    private func item(_ change: ContactChange) -> ContactSaver.Item? {
        guard !isLeftOut.contains(change.person) else { return nil }
        switch change.target {
        case .new: return .init(change, to: nil)
        case let .existing(contact): return .init(change, to: contact.id)
        case let .unclear(contacts):
            switch picked[change.person] {
            case .new: return .init(change, to: nil)
            // It may have been deleted since.
            case let .contact(id) where contacts.contains { $0.id == id }: return .init(change, to: id)
            default: return nil
            }
        }
    }

    private func selectAll(_ isEmpty: Bool) -> some View {
        Button(isEmpty ? "Select all" : "Select none") { isLeftOut = isEmpty ? [] : Set(contacts.changes.map(\.person)) }.buttonStyle(.pill(.quiet)).fixedSize()
    }

    private func save(_ chosen: [ContactSaver.Item]) -> some View {
        Button(contacts.isSaving ? "Saving…" : chosen.isEmpty ? "Save to Contacts" : "Save \(chosen.count) to Contacts") {
            Task {
                do {
                    try await contacts.saveFromList(chosen)
                    // Trying again would fail the same way.
                    isLeftOut.formUnion(contacts.problems.keys)
                } catch { model.problem = ContactsModel.explain(error) }
            }
        }
        .buttonStyle(.pill(fills: !AppModel.isMac)).fixedSize(horizontal: AppModel.isMac, vertical: true)
        .disabled(chosen.isEmpty || contacts.isSaving)
    }

    // MARK: Rows

    @ViewBuilder private var saved: some View {
        let count = contacts.lastSaved.count
        if count > 0 {
            HStack(spacing: 12) {
                Image(systemName: "checkmark").fontWeight(.semibold).accessibilityHidden(true)
                Text(count == 1 ? "1 person saved to Contacts" : "\(count) people saved to Contacts").fontWeight(.semibold)
                Spacer(minLength: 0)
                Button("Undo") { Task { await contacts.undoList() } }.buttonStyle(.pill(.raised(.plum))).disabled(contacts.isSaving)
            }.colourCard(.plum, padding: 14).padding(.top, 14)
            // These couldn't be undone, and are no longer in the lists below.
            ForEach(contacts.lastSaved.sorted { $0.value.name < $1.value.name }, id: \.key) { person, contact in
                if let problem = contacts.problems[person] {
                    Text("\(contact.name): \(ContactsModel.explain(problem))").font(.system(size: Theme.small)).foregroundStyle(Theme.danger).padding(.horizontal, 4).padding(.top, 8)
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ changes: [ContactChange]) -> some View {
        if !changes.isEmpty {
            SectionTitle(title)
            LazyVStack(spacing: 0) { ForEach(changes, content: row) }.padding(.vertical, 6).onCard(hasShadow: false)
        }
    }

    private func row(_ change: ContactChange) -> some View {
        let isOn = item(change) != nil
        return VStack(alignment: .leading, spacing: 8) {
            Button { toggle(change, isOn) } label: {
                HStack(spacing: 12) {
                    if let person = model.graph.person(change.person) {
                        // The photo that Contacts would get, which may not be the one shown elsewhere.
                        Avatar(initials: person.initials, hue: Theme.hue(person.id), photo: change.details.photo ?? person.photo)
                    }
                    TwoLines(title: change.name, detail: detail(change))
                    Spacer(minLength: 0)
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.system(size: 24)).foregroundStyle(isOn ? Theme.accent : Theme.muted).accessibilityHidden(true)
                }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
            if case let .unclear(contacts) = change.target { picker(change, contacts) }
            if let problem = contacts.problems[change.person] { Text(ContactsModel.explain(problem)).font(.system(size: Theme.small)).foregroundStyle(Theme.danger) }
        }.padding(.horizontal, 16).padding(.vertical, Theme.row(9))
    }

    private func toggle(_ change: ContactChange, _ isOn: Bool) {
        // Without an answer to which contact it is, there is nothing to turn on.
        if isOn { isLeftOut.insert(change.person) } else { isLeftOut.remove(change.person) }
    }

    private func picker(_ change: ContactChange, _ contacts: [AddressBookEntry]) -> some View {
        Picker("Which contact?", selection: $picked[change.person]) {
            Text(contacts.count == 1 ? "A contact has this name" : "\(contacts.count) contacts match").tag(Pick?.none)
            ForEach(contacts) { Text("\($0.name), \(model.phrases.summary($0))").tag(Pick?.some(.contact($0.id))) }
            if change.details.reachesSomeone { Text("New contact").tag(Pick?.some(.new)) }
        }
        .labelsHidden()
        .onChange(of: picked[change.person]) { isLeftOut.remove(change.person) }
    }

    private func detail(_ change: ContactChange) -> String {
        let text = model.phrases.details(change.details, isPlain: change.isNew)
        // A nickname here can be a full name there.
        guard case let .existing(contact) = change.target, !Matching.isSame(contact.name, change.name) else { return text }
        return "\(text), for \(contact.name)"
    }
}
