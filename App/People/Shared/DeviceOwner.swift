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
extension DeviceOwner {
    /// "Face ID or the passcode"
    static var method: String {
        let context = LAContext()
        // The type is only known after this, whatever it returns.
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch context.biometryType {
        case .faceID: "Face ID or the passcode"
        case .touchID: "Touch ID or the passcode"
        default: "the passcode"
        }
    }
}

/// Hides everything until the owner unlocks it, unless the lock is off, and
/// covers the app in the app switcher.
struct AppLock: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var leftAt: Date?

    /// Long enough to look something up in another app and come back.
    static let graceSeconds: TimeInterval = 60

    func body(content: Content) -> some View {
        content
            // iOS takes the app switcher's picture in the background.
            .overlay { if model.isLocked || phase == .background || phase == .inactive && !model.isAskingOwner { LockCover() } }
            .onAppear { model.lock() }
            .onChange(of: phase, initial: true) { _, phase in
                switch phase {
                case .background: leftAt = Date()
                case .active:
                    if let leftAt, Date().timeIntervalSince(leftAt) > Self.graceSeconds { model.lock() }
                    leftAt = nil
                    if model.isLocked { Task { await model.unlock() } }
                default: break
                }
            }
    }
}

/// What is over the app while it's locked, and in the app switcher. iOS keeps
/// a picture of it on the disk, so it's there without the lock too.
private struct LockCover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            if model.usesLock {
                Image(systemName: "lock").font(.system(size: 34, weight: .medium)).foregroundStyle(Theme.ink)
            } else {
                Image("Icon").resizable().scaledToFit().frame(width: 72, height: 72).clipShape(.rect(cornerRadius: 16)).accessibilityHidden(true)
            }
            if model.isLocked { Button("Unlock") { Task { await model.unlock() } }.buttonStyle(.pill()) }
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
        content.overlay { if model.isLocked || phase == .background { LockCover().ignoresSafeArea() } }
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
