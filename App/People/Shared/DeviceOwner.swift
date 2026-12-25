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
    @State private var isAsking = false
    @State private var leftAt: Date?

    /// Long enough to look something up in another app and come back.
    static let graceSeconds: TimeInterval = 60

    func body(content: Content) -> some View {
        content
            .overlay {
                if model.isLocked { LockCover { Button("Unlock") { Task { await unlock() } }.buttonStyle(.pill()) } } else if phase == .inactive && !isAsking { LockCover { EmptyView() } }
            }
            .onAppear {
                if !model.isDemo { model.isLocked = true }
                model.unlock = unlock
            }
            .onChange(of: phase, initial: true) { _, phase in
                switch phase {
                case .background: leftAt = Date()
                case .active:
                    if let leftAt, Date().timeIntervalSince(leftAt) > Self.graceSeconds { model.isLocked = !model.isDemo }
                    leftAt = nil
                    if model.isLocked { Task { await unlock() } }
                default: break
                }
            }
    }

    private func unlock() async {
        guard !isAsking, !model.isDemo else { return }
        isAsking = true
        if await DeviceOwner.confirm("Unlock People") { model.isLocked = false }
        isAsking = false
    }
}

private struct LockCover<Content: View>: View {
    @ViewBuilder let button: Content

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock").font(.system(size: 34, weight: .medium)).foregroundStyle(Theme.ink)
            button
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
    }
}

/// Covers a sheet as well, which would be on top of the app's own cover.
private struct SheetLock: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.overlay {
            if model.isLocked { LockCover { Button("Unlock") { Task { await model.unlock?() } }.buttonStyle(.pill()) }.ignoresSafeArea() } else if phase == .background { LockCover { EmptyView() }.ignoresSafeArea() }
        }
    }
}
#endif

extension View {
    /// Hides what is in a sheet while the app is locked.
    @ViewBuilder func coveredWhileLocked() -> some View {
        #if os(iOS)
        modifier(SheetLock())
        #else
        self
        #endif
    }
}
