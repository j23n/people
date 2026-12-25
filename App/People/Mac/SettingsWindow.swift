#if os(macOS)
import PeopleKit
import SwiftUI

/// The tabs of the Settings window.
enum SettingsTab: String { case general, accounts, sync }

/// What ⌘, opens, in a window of its own.
struct SettingsWindow: View {
    let launch: Launch

    var body: some View {
        Group {
            if let model = launch.model, model.opening == .app {
                SettingsTabs().environment(model)
            } else {
                ContentUnavailableView("People isn’t open yet", systemImage: "gearshape").frame(width: SettingsTabs.width, height: 240)
            }
        }
        .background(Theme.page)
        .syncColors(card: Theme.card, page: Theme.page, textOnTint: Theme.onInk)
        .fontDesign(.rounded).tint(Theme.accent)
    }
}

private struct SettingsTabs: View {
    @Environment(AppModel.self) private var model
    @Environment(\.appearsActive) private var isActive

    static let width: CGFloat = 560

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) { SettingsPage().frame(width: Self.width, height: 440) }
            Tab("Accounts", systemImage: "at", value: SettingsTab.accounts) { AccountsPage().frame(width: Self.width, height: 620) }
            Tab("Sync", systemImage: "arrow.triangle.2.circlepath", value: SettingsTab.sync) { SyncPage().frame(width: Self.width, height: 620) }
        }
        // Otherwise the top turns white after a switch to another tab.
        .toolbarBackground(Theme.page, for: .windowToolbar).toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .problemAlert($model.problem, isHere: model.problemIsInSettings)
        .onChange(of: isActive, initial: true) { model.isInSettings = isActive }
        .onDisappear { model.isInSettings = false }
    }
}

/// Opens the Settings window at one of its tabs.
struct SettingsButton<Label: View>: View {
    let tab: SettingsTab
    @ViewBuilder let label: Label
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            model.settingsTab = tab
            openSettings()
        } label: { label }
    }
}
#endif
