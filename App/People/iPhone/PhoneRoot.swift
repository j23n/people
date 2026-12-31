#if os(iOS)
import PeopleKit
import SwiftUI

/// The app on the iPhone and the iPad.
struct PhoneRoot: View {
    @Environment(AppModel.self) private var model
    @State private var tab = Tabs.today

    enum Tabs: String {
        case today, people, notes, settings
        /// Not a page: it opens a note.
        case write
    }

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            Tab("Today", systemImage: "sun.max", value: Tabs.today) { Pages { TodayPage() } }
            Tab("People", systemImage: "person.2", value: Tabs.people) { Pages(showsBeside: true, opensLinks: true) { PeoplePage() } }
            Tab("Notes", systemImage: "note.text", value: Tabs.notes) { Pages { NotesPage() } }
            if Theme.isDense {
                Tab("Settings", systemImage: "slider.horizontal.3", value: Tabs.settings) { SettingsPage() }.badge(model.syncDecisions)
            } else {
                // iOS shows the tab for searching apart from the others, where
                // the thumb is.
                Tab("Write", systemImage: "pencil", value: Tabs.write, role: .search) { Theme.page.ignoresSafeArea() }
            }
        }
        // Lets the iPad show the tabs in a sidebar as well.
        .tabViewStyle(.sidebarAdaptable)
        .tint(Theme.accent)
        .onChange(of: tab) { before, now in
            guard now == .write else { return }
            tab = before
            model.write()
        }
        // The tab itself opens the person.
        .onChange(of: model.linked, initial: true) { _, person in
            guard person != nil else { return }
            model.showsSettings = false
            tab = .people
        }
        .sheet(isPresented: $model.showsSettings) { SettingsPage().background(Theme.page).coveredWhileLocked() }
        .sheet(item: $model.writing, onDismiss: model.openNextNote) { NoteWriter(draft: $0).coveredWhileLocked() }
        .fullScreenCover(isPresented: $model.isPlacing) { PlacingPage().coveredWhileLocked() }
        .problemAlert($model.problem)
        #if DEBUG
        .onAppear {
            let name = UserDefaults.standard.string(forKey: "tab") ?? ""
            // Settings then opens Sync.
            let start = name == "sync" ? .settings : Tabs(rawValue: name)
            if start == .settings, !Theme.isDense { model.showsSettings = true } else if let start { tab = start }
        }
        .task { await model.showDemoNote() }
        #endif
    }
}

extension View {
    /// A sheet with a form: up to a detent on the iPhone, and tall enough for all of it on the iPad.
    func formSheet(_ detent: PresentationDetent) -> some View {
        // A detent would make the iPad's sheet lower as well.
        presentationDetents(AppModel.device == "iPad" ? [.large] : [detent, .large]).presentationSizing(FormSizing())
    }
}

private struct FormSizing: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize { ProposedViewSize(width: 580, height: 700) }
}

/// A tab whose pages can lead to anyone.
private struct Pages<Content: View>: View {
    /// Whether a wide window shows someone beside the content, not on top of it.
    var showsBeside = false
    /// Whether it opens the people that links from other apps name. Only one
    /// tab does, or each would.
    var opensLinks = false
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var model
    @State private var navigator = Navigator()
    @State private var width: CGFloat = 0

    var body: some View {
        @Bindable var navigator = navigator
        NavigationStack(path: $navigator.path) {
            HStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let selected = navigator.selected { beside(selected).id(selected) }
            }
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case let .subject(.person(id)), let .page(id): PersonPage(id: id).toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                case let .subject(.unnamed(identity)): UnnamedPage(identity: identity).toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                case let .history(subject): HistoryPage(subject: subject)
                case .review: ReviewPage()
                }
            }
        }
        // On the stack, because the list isn't measured while a page covers it.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            width = $0
            navigator.hasRoomBeside = showsBeside && $0 >= 800
        }
        .sheet(item: $navigator.event) { EventSheet(id: $0.id).coveredWhileLocked() }
        .onChange(of: model.linked, initial: true) { _, person in
            guard let person else { return }
            // A meeting that any tab shows would cover the person.
            navigator.event = nil
            guard opensLinks else { return }
            model.linked = nil
            navigator.path = []
            navigator.open(.person(person))
        }
        .denseText()
        .environment(navigator)
        #if DEBUG
        .onAppear {
            navigator.event = UserDefaults.standard.string(forKey: "event").map(OpenedEvent.init)
            if navigator.path.isEmpty, UserDefaults.standard.bool(forKey: "review") { navigator.open(.review) }
            guard navigator.path.isEmpty, let name = UserDefaults.standard.string(forKey: "person") else { return }
            let person = PersonSummary.Subject.person(EntityID(.person, name))
            navigator.open(.subject(person))
            if UserDefaults.standard.bool(forKey: "history") { navigator.open(.history(person)) }
        }
        #endif
    }

    @ViewBuilder private func beside(_ subject: PersonSummary.Subject) -> some View {
        switch subject {
        case let .person(id): PersonPanel(id: id, width: PersonPanel.width(beside: width))
        case let .unnamed(identity): UnnamedPage(identity: identity).frame(width: 360)
        }
    }
}
#endif
