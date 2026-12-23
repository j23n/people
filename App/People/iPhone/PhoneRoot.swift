#if os(iOS)
import PeopleKit
import SwiftUI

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
            Tab("People", systemImage: "person.2", value: Tabs.people) { Pages { PeoplePage() } }
            Tab("Log", systemImage: "list.bullet", value: Tabs.log) { Pages { LogPage() } }
            Tab("Settings", systemImage: "slider.horizontal.3", value: Tabs.settings) { SettingsPage() }.badge(model.syncDecisions)
        }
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

/// A tab whose pages can lead to anyone.
private struct Pages<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var navigator = Navigator()

    var body: some View {
        @Bindable var navigator = navigator
        NavigationStack(path: $navigator.path) {
            content
                .toolbarVisibility(.hidden, for: .navigationBar)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case let .subject(.person(id)): PersonPage(id: id).toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                    case let .subject(.unnamed(identity)): UnnamedPage(identity: identity).toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                    case let .history(subject): HistoryPage(subject: subject)
                    case .review: ReviewPage()
                    }
                }
        }
        .sheet(item: $navigator.event) { EventSheet(id: $0.id) }
        .environment(navigator)
        #if DEBUG
        .onAppear {
            navigator.event = UserDefaults.standard.string(forKey: "event").map(OpenedEvent.init)
            guard navigator.path.isEmpty, let name = UserDefaults.standard.string(forKey: "person") else { return }
            let person = PersonSummary.Subject.person(EntityID(.person, name))
            navigator.path = [.subject(person)] + (UserDefaults.standard.bool(forKey: "history") ? [.history(person)] : [])
        }
        #endif
    }
}
#endif
