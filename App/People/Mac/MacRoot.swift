#if os(macOS)
import PeopleImport
import PeopleKit
import SwiftUI

struct MacRoot: View {
    @Environment(AppModel.self) private var model
    @State private var navigator = Navigator()
    @State private var columns = NavigationSplitViewVisibility.automatic
    /// How wide a list and the person beside it are together.
    @State private var pageWidth: CGFloat = 0
    #if DEBUG
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        @Bindable var model = model
        @Bindable var navigator = navigator
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $navigator.place) {
                Section {
                    label("Today", "sun.max", .today)
                    label("People", "person.2", .people, badge: model.people.count)
                    label("Notes", "note.text", .notes)
                }
                if !model.graph.groups.isEmpty {
                    Section("Groups") {
                        ForEach(model.graph.groups, id: \.self) { group in
                            Label {
                                Text(PeopleGraph.title(ofGroup: group))
                            } icon: {
                                Circle().fill(Theme.hue(ofGroup: group, in: model.graph.groups).ink).frame(width: 9, height: 9)
                            }.badge(model.graph.members(ofGroup: group).count).tag(Navigator.Place.group(group))
                        }
                    }
                }
                Section {
                    label("To review", "exclamationmark.circle", .review, badge: model.toReview)
                    settings("Accounts", "at", .accounts, badge: model.accountsNeedingYou)
                    SettingsButton(tab: .sync) { SyncStatusRow(model: model.syncModel) }.buttonStyle(.plain)
                }
            }
            .tint(Theme.selection)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            Group {
                switch navigator.path.last {
                case let .page(id): page { PersonPage(id: id).id(id) }
                case let .history(subject): HistoryPage(subject: subject).id(subject)
                default: place
                }
            }
            // The toolbar is empty beside the sidebar, so the page starts at
            // the window's top. Without the sidebar, the window's buttons are
            // there.
            .ignoresSafeArea(edges: columns == .detailOnly ? [] : .top)
            // There, it also needs its background, or a scrolled page would run
            // under the buttons.
            .toolbarBackgroundVisibility(columns == .detailOnly ? .automatic : .hidden, for: .windowToolbar)
            // Beside a person, it would be white.
            .toolbarBackground(Theme.page, for: .windowToolbar)
        }
        .sheet(item: $navigator.event) { EventSheet(id: $0.id) }
        .sheet(item: $model.writing) { NoteWriter(draft: $0) }
        .sheet(isPresented: $model.isPlacing) { PlacingPage() }
        .environment(navigator)
        .navigationTitle("People")
        .toolbar(removing: .title)
        .problemAlert($model.problem, isHere: !model.problemIsInSettings)
        .onChange(of: model.revision) {
            // Its last member may have left.
            if case let .group(group) = navigator.place, !model.graph.groups.contains(group) { navigator.place = .people }
        }
        .onChange(of: model.linked, initial: true) { _, person in
            guard let person else { return }
            model.linked = nil
            navigator.event = nil
            navigator.open(.person(person))
        }
        #if DEBUG
        .onAppear(perform: showScreen)
        .task { await model.showDemoNote() }
        #endif
    }

    /// The tag has to come last, or the row can't be selected.
    private func label(_ title: String, _ symbol: String, _ place: Navigator.Place, badge: Int = 0) -> some View {
        SidebarLabel(title: title, symbol: symbol, isSelected: navigator.place == place).badge(badge).tag(place)
    }

    /// Leads to a tab of the Settings window, only while something there needs
    /// the person.
    @ViewBuilder private func settings(_ title: String, _ symbol: String, _ tab: SettingsTab, badge: Int) -> some View {
        if badge > 0 {
            SettingsButton(tab: tab) { SidebarLabel(title: title, symbol: symbol, isSelected: false).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                .buttonStyle(.plain).badge(badge)
        }
    }

    @ViewBuilder private var place: some View {
        switch navigator.place {
        case .today, nil: TodayPage()
        case .people: beside { PeoplePage() }
        case let .group(group): beside { PeoplePage(fixedGroup: group).id(group) }
        case .notes: NotesPage()
        case .review: beside { ReviewPage() }
        }
    }

    /// A page on top of the place, with a way back.
    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            BackButton("Back") { navigator.back() }.keyboardShortcut("[").padding(.horizontal, Theme.margin).padding(.vertical, 6)
                // The page reaches up to the window's edge when it's scrolled.
                .background(Theme.page).zIndex(1)
            content()
        }.background(Theme.page)
    }

    /// A list, and who is selected on the right.
    private func beside<List: View>(@ViewBuilder _ list: () -> List) -> some View {
        HStack(spacing: 0) {
            list().frame(maxWidth: .infinity, maxHeight: .infinity)
            switch navigator.selected {
            case let .person(id) where navigator.place?.isPeople == true: PersonPanel(id: id, width: PersonPanel.width(beside: pageWidth)).id(id)
            case let .unnamed(identity) where navigator.place == .review: UnnamedPage(identity: identity).id(identity).frame(width: 340)
            default: EmptyView()
            }
        }.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
    }

    #if DEBUG
    private func showSettings(_ tab: SettingsTab) {
        model.settingsTab = tab
        openSettings()
    }

    /// For Scripts/screenshots.sh.
    private func showScreen() {
        switch UserDefaults.standard.string(forKey: "tab") {
        case "people": navigator.place = .people
        case "notes": navigator.place = .notes
        case "review": navigator.place = .review
        case "accounts": showSettings(.accounts)
        case "sync": showSettings(.sync)
        case "settings": showSettings(.general)
        default: break
        }
        navigator.event = UserDefaults.standard.string(forKey: "event").map(OpenedEvent.init)
        if let name = UserDefaults.standard.string(forKey: "person") {
            let person = PersonSummary.Subject.person(EntityID(.person, name))
            navigator.open(.subject(person))
            if UserDefaults.standard.bool(forKey: "page") { navigator.open(.page(EntityID(.person, name))) }
            if UserDefaults.standard.bool(forKey: "history") { navigator.open(.history(person)) }
        }
    }
    #endif
}

/// Colors the icon itself, because the list's tint is the selection's color,
/// which is too dark for icons in dark mode. On the selected row, macOS picks a
/// color that stands out.
private struct SidebarLabel: View {
    let title: String
    let symbol: String
    let isSelected: Bool

    var body: some View {
        Label {
            Text(title)
        } icon: {
            if isSelected { Image(systemName: symbol) } else { Image(systemName: symbol).foregroundStyle(Theme.accent) }
        }
    }
}

/// What couldn't be read, and where to allow it.
struct ImportProblems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let problems = model.importReport?.problems ?? [:]
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if problems[.messages] == .notAllowed || problems[.calls] == .notAllowed {
                    line("Messages and calls need Full Disk Access", "Turn it on, then reopen the app.", pane: "Privacy_AllFiles")
                }
                if problems[.contacts] == .notAllowed { line("No access to Contacts", nil, pane: "Privacy_Contacts") }
                if problems[.calendar] == .notAllowed { line("No access to Calendar", nil, pane: "Privacy_Calendars") }
                let broken = ImportSource.allCases.filter { if case .unreadable = problems[$0] { true } else { false } }
                if !broken.isEmpty {
                    Text("Couldn’t read \(broken.map(\.rawValue).formatted()) on this version of macOS")
                }
            }.colourCard(.yellow, padding: 16).padding(.top, 14)
        }
    }

    private func line(_ title: String, _ detail: String?, pane: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.bold)
                if let detail { Text(detail).font(.system(size: 13)) }
            }
            Spacer()
            Button("Open Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
            }.buttonStyle(.pill(.filled(.yellow)))
        }
    }
}
#endif
