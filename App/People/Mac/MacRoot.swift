#if os(macOS)
import PeopleImport
import PeopleKit
import SwiftUI

struct MacRoot: View {
    @Environment(AppModel.self) private var model
    @State private var navigator = Navigator()
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var isColoured = false
    /// How wide a list and the person beside it are together.
    @State private var pageWidth: CGFloat = 0

    var body: some View {
        @Bindable var model = model
        @Bindable var navigator = navigator
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $navigator.place) {
                Section {
                    SidebarLabel(title: "Today", symbol: "calendar", isSelected: navigator.place == .today).tag(Navigator.Place.today)
                    SidebarLabel(title: "People", symbol: "person.2", isSelected: navigator.place == .people).tag(Navigator.Place.people)
                    SidebarLabel(title: "Log", symbol: "list.bullet", isSelected: navigator.place == .log).tag(Navigator.Place.log)
                }
                Section {
                    SidebarLabel(title: "To review", symbol: "exclamationmark.circle", isSelected: navigator.place == .review).badge(model.toReview).tag(Navigator.Place.review)
                    SidebarLabel(title: "Accounts", symbol: "envelope", isSelected: navigator.place == .accounts).badge(model.accountsNeedingYou).tag(Navigator.Place.accounts)
                    SidebarLabel(title: "Sync", symbol: "arrow.triangle.2.circlepath", isSelected: navigator.place == .sync).badge(model.syncDecisions).tag(Navigator.Place.sync)
                    SidebarLabel(title: "Settings", symbol: "slider.horizontal.3", isSelected: navigator.place == .settings).tag(Navigator.Place.settings)
                }
            }
            .tint(Theme.selection)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            Group {
                switch navigator.place {
                case .today, nil: TodayPage()
                case .people: beside { PeoplePage() }
                case .log: LogPage()
                case .review: beside { ReviewPage() }
                case .accounts: AccountsPage()
                case .sync: SyncPage()
                case .settings: SettingsPage()
                }
            }
            // The toolbar is empty beside the sidebar, so the page starts at
            // the window's top. Without the sidebar, the window's buttons are
            // there.
            .ignoresSafeArea(edges: columns == .detailOnly ? [] : .top)
            // There, it also needs its background, or a scrolled page would run
            // under the buttons. On a coloured page it would be a white strip.
            .toolbarBackgroundVisibility(columns == .detailOnly && !isColoured ? .automatic : .hidden, for: .windowToolbar)
            // Beside a person, it would be white.
            .toolbarBackground(Theme.page, for: .windowToolbar)
            .onPreferenceChange(IsColouredPage.self) { [$isColoured] in $isColoured.wrappedValue = $0 }
        }
        .sheet(item: $navigator.event) { EventSheet(id: $0.id) }
        .environment(navigator)
        .navigationTitle("People")
        .toolbar(removing: .title)
        .problemAlert($model.problem)
        #if DEBUG
        .onAppear(perform: showScreen)
        #endif
    }

    /// The list, or everything with one person, and who is selected on the right.
    private func beside<List: View>(@ViewBuilder _ list: () -> List) -> some View {
        HStack(spacing: 0) {
            Group {
                if let subject = navigator.history { HistoryPage(subject: subject).id(subject) } else { list() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            switch navigator.selected {
            case let .person(id) where navigator.place == .people: PersonPage(id: id, isBeside: true).id(id).frame(width: PersonPage.width(beside: pageWidth))
            case let .unnamed(identity) where navigator.place == .review: UnnamedPage(identity: identity).id(identity).frame(width: 340)
            default: EmptyView()
            }
        }.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
    }

    #if DEBUG
    /// For Scripts/screenshots.sh.
    private func showScreen() {
        switch UserDefaults.standard.string(forKey: "tab") {
        case "people": navigator.place = .people
        case "log": navigator.place = .log
        case "review": navigator.place = .review
        case "accounts": navigator.place = .accounts
        case "sync": navigator.place = .sync
        case "settings": navigator.place = .settings
        default: break
        }
        navigator.event = UserDefaults.standard.string(forKey: "event").map(OpenedEvent.init)
        if let name = UserDefaults.standard.string(forKey: "person") {
            let person = PersonSummary.Subject.person(EntityID(.person, name))
            navigator.open(.subject(person))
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
