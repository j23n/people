#if os(iOS)
import PeopleKit
import SwiftUI

/// The app on the iPhone and the iPad.
struct PhoneRoot: View {
    @Environment(AppModel.self) private var model
    @State private var tab = Tabs.today
    @State private var putsOffJoining = false
    @State private var isJoining = false

    enum Tabs: String { case today, people, log, settings }

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            Tab("Today", systemImage: "calendar", value: Tabs.today) { Pages { TodayPage() } }
            Tab("People", systemImage: "person.2", value: Tabs.people) { Pages(showsBeside: true) { PeoplePage() } }
            Tab("Log", systemImage: "list.bullet", value: Tabs.log) { Pages { LogPage() } }
            Tab("Settings", systemImage: "slider.horizontal.3", value: Tabs.settings) { SettingsPage() }.badge(model.syncDecisions)
        }
        // Lets the iPad show the tabs in a sidebar as well.
        .tabViewStyle(.sidebarAdaptable)
        .tint(Theme.accent)
        .problemAlert($model.problem)
        .fullScreenCover(isPresented: $isJoining) {
            JoinFlow {
                isJoining = false
                tab = .today
            }
            .problemAlert($model.problem)
            .overlay(alignment: .topTrailing) {
                if model.syncStatus == .found { Button("Not now") { isJoining = false }.fontWeight(.semibold).foregroundStyle(Hue.plum.ink).padding(20) }
            }
        }
        .onChange(of: model.syncStatus, initial: true) { _, status in
            // Offer it once, and leave it on the Sync page after that.
            if status == .found, !putsOffJoining { (isJoining, putsOffJoining) = (true, true) }
        }
        #if DEBUG
        .onAppear {
            let name = UserDefaults.standard.string(forKey: "tab") ?? ""
            // Settings then opens Sync.
            if let start = name == "sync" ? .settings : Tabs(rawValue: name) { tab = start }
        }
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
    @ViewBuilder let content: Content
    @State private var navigator = Navigator()
    @State private var width: CGFloat = 0

    var body: some View {
        @Bindable var navigator = navigator
        NavigationStack(path: $navigator.path) {
            HStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let selected = navigator.selected { page(selected, columnWidth: PersonPage.width(beside: width)).id(selected) }
            }
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case let .subject(subject): page(subject).toolbarBackgroundVisibility(.hidden, for: .navigationBar)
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
        .sheet(item: $navigator.event) { EventSheet(id: $0.id) }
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

    @ViewBuilder private func page(_ subject: PersonSummary.Subject, columnWidth: CGFloat? = nil) -> some View {
        switch subject {
        case let .person(id): PersonPage(id: id, columnWidth: columnWidth)
        case let .unnamed(identity): UnnamedPage(identity: identity).frame(maxWidth: columnWidth ?? .infinity)
        }
    }
}
#endif
