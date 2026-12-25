import PeopleKit
import SwiftUI
import UserNotifications

@main
struct PeopleApp: App {
    @State private var launch = Launch()
    #if os(iOS)
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    #else
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    #endif

    var body: some Scene {
        #if os(iOS)
        WindowGroup {
            LaunchView(launch: launch) { model in
                PhoneRoot().modifier(AppLock()).environment(model).fontDesign(.rounded)
            }
        }
        #else
        Window("People", id: "main") {
            LaunchView(launch: launch) { model in
                MacRoot().environment(model).fontDesign(.rounded).tint(Theme.accent)
            }
            .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Note") { launch.model?.write() }.keyboardShortcut("n").disabled(launch.model?.canStartNote != true)
            }
            CommandGroup(after: .importExport) {
                Button("Import Now") { Task { await launch.model?.importNow() } }.keyboardShortcut("r")
                Divider()
                Button("Export People as vCard…") { if let model = launch.model { Exporting.save(.vCard, from: model) } }
                Button("Export All as JSON…") { if let model = launch.model { Exporting.save(.json, from: model) } }
            }
        }
        Settings { SettingsWindow(launch: launch) }
        #endif
    }
}

/// Opens the database, or explains why it can't be opened.
@Observable
final class Launch {
    private(set) var model: AppModel?
    private(set) var problem: String?
    /// Only what sync keeps on this device can't be read. The rest is there.
    private(set) var lacksSyncCopy = false

    init() { open() }

    func open(withoutSyncCopy: Bool = false) {
        do {
            model = try AppModel.make(withoutSyncCopy: withoutSyncCopy)
            (problem, lacksSyncCopy) = (nil, false)
            model?.begin()
        } catch {
            (problem, lacksSyncCopy) = ("\(error)", error as? SyncError == .unreadableCopy)
        }
    }
}

struct LaunchView<Content: View>: View {
    let launch: Launch
    @ViewBuilder let content: (AppModel) -> Content
    #if os(iOS)
    @Environment(\.scenePhase) private var phase
    #endif

    private static var icon: Image { Image("Icon") }

    var body: some View {
        page.syncColors(card: Theme.card, page: Theme.page, textOnTint: Theme.onInk)
    }

    @ViewBuilder private var page: some View {
        if let model = launch.model {
            #if DEBUG
            // For Scripts/screenshots.sh.
            if let picture = UserDefaults.standard.string(forKey: "picture").flatMap(SyncPicture.init) {
                picture.view(app: .people, icon: Self.icon, now: DemoData.now).background(Theme.page).tint(Theme.accent).fontDesign(.rounded)
            } else { open(model) }
            #else
            open(model)
            #endif
        } else if launch.lacksSyncCopy {
            ContentUnavailableView {
                Label("Sync can’t read its data", systemImage: "arrow.triangle.2.circlepath")
            } description: {
                Text("Your people, notes and chats are still on this \(AppModel.device). If it was syncing, add it to your other devices again in Settings, under Sync.")
            } actions: {
                Button("Open People") { launch.open(withoutSyncCopy: true) }
                Button("Try again") { launch.open() }
            }
        } else {
            ContentUnavailableView {
                Label("Couldn’t open People", systemImage: "lock.trianglebadge.exclamationmark")
            } description: {
                Text("The encryption key on this device is missing or locked.\n\n\(launch.problem ?? "")")
            } actions: {
                Button("Try again") { launch.open() }
            }
        }
    }

    @ViewBuilder private func open(_ model: AppModel) -> some View {
        Group {
            switch model.opening {
            case .deciding: Theme.page.ignoresSafeArea()
            case .welcome:
                SyncWelcomeView(model: model.syncModel, icon: Self.icon) { model.finishOpening() }
                    .background(Theme.page).tint(Theme.accent).fontDesign(.rounded)
            case .app: content(model)
            }
        }
        #if os(iOS)
        // Face ID's question makes it inactive for a moment.
        .onChange(of: phase, initial: true) { _, phase in model.setActive(phase != .background) }
        #endif
    }
}

/// Receives the silent notifications iCloud sends when another device wrote
/// something.
final class AppDelegate: NSObject {
    static var onRemoteChange: (() async -> Void)?
}

#if os(iOS)
extension AppDelegate: UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// What was tapped on a notification about a meeting.
    struct Answer: Sendable {
        let event: String
        /// Otherwise there is nothing to write.
        let writes: Bool
    }

    /// Called with an answer, also with one from before the app was ready.
    static var onAnswer: ((Answer) async -> Void)? {
        didSet {
            guard let onAnswer, let answer = waiting else { return }
            waiting = nil
            Task { await onAnswer(answer) }
        }
    }
    private static var waiting: Answer?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([DailyReminder.meetingCategory])
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let event = response.notification.request.content.userInfo[DailyReminder.eventKey] as? String, response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        await Self.receive(Answer(event: event, writes: response.actionIdentifier != DailyReminder.nothing))
    }

    private static func receive(_ answer: Answer) async { if let onAnswer { await onAnswer(answer) } else { waiting = answer } }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let change = Self.onRemoteChange else { return .noData }
        await change()
        return .newData
    }
}
#else
extension AppDelegate: NSApplicationDelegate {
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        Task { await Self.onRemoteChange?() }
    }

    #if DEBUG
    /// Pictures show the dark colors whatever the Mac is set to.
    func applicationWillFinishLaunching(_ notification: Notification) {
        if UserDefaults.standard.bool(forKey: "dark") { NSApplication.shared.appearance = NSAppearance(named: .darkAqua) }
    }
    #endif

    /// Importing and syncing go on while the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
#endif
