import LocalAuthentication
import SwiftUI

/// Checks that it's really the owner at the device, with Face ID, Touch ID or
/// the password.
enum DeviceOwner {
    static func confirm(_ reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // Without a passcode there is nothing to check against.
            return (error as? LAError)?.code == .passcodeNotSet
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

#if os(iOS)
/// Hides everything until the owner unlocks it, and covers the app in the
/// app switcher.
struct AppLock: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var isUnlocked = false
    @State private var isAsking = false
    @State private var leftAt: Date?

    /// Long enough to look something up in another app and come back.
    static let graceSeconds: TimeInterval = 60

    func body(content: Content) -> some View {
        content
            .overlay {
                if !isUnlocked && !model.isDemo {
                    cover { Button("Unlock") { Task { await unlock() } }.buttonStyle(.pill()) }
                } else if phase == .inactive && !isAsking {
                    cover { EmptyView() }
                }
            }
            .onChange(of: phase, initial: true) { _, phase in
                switch phase {
                case .background: leftAt = Date()
                case .active:
                    if let leftAt, Date().timeIntervalSince(leftAt) > Self.graceSeconds { isUnlocked = false }
                    leftAt = nil
                    if !isUnlocked { Task { await unlock() } }
                default: break
                }
            }
    }

    private func cover(@ViewBuilder _ button: () -> some View) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "lock").font(.system(size: 34, weight: .medium)).foregroundStyle(Theme.ink)
            button()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
    }

    private func unlock() async {
        guard !isAsking, !model.isDemo else { return }
        isAsking = true
        isUnlocked = await DeviceOwner.confirm("See your people")
        isAsking = false
    }
}
#endif
