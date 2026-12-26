import SyncKit
import SyncKitUI

// What the app uses of SyncKit. It imports only PeopleKit, because both have an
// `EntityID`.

public typealias SecretStore = SyncKit.SecretStore
public typealias RecoveryCode = SyncKit.RecoveryCode
public typealias PairingCode = SyncKit.PairingCode
public typealias SyncDevice = SyncKit.SyncDevice
public typealias SyncReport = SyncKit.SyncReport
public typealias SyncError = SyncKit.SyncError
public typealias ObjectStoreError = SyncKit.ObjectStoreError
public typealias SyncPhase = SyncKit.SyncEngine.Phase
public typealias JoinProgress = SyncKit.JoinProgress
public typealias ObjectStore = SyncKit.ObjectStore
public typealias FolderObjectStore = SyncKit.FolderObjectStore
public typealias CloudKitObjectStore = SyncKit.CloudKitObjectStore
public typealias SyncModel = SyncKitUI.SyncModel
public typealias SyncText = SyncKitUI.SyncText
public typealias SyncAppInfo = SyncKitUI.SyncAppInfo
public typealias SyncSummary = SyncKitUI.SyncSummary

#if canImport(Security)
public typealias KeychainSecretStore = SyncKit.KeychainSecretStore
#endif

#if canImport(SwiftUI)
import SwiftUI

extension View {
    /// Gives SyncKit's screens the app's colors.
    ///
    /// - Parameters:
    ///   - card: on a Mac, only for the cards that aren't in a form.
    ///   - page: behind the steps in the sheets.
    ///   - textOnTint: on the prominent buttons.
    public func syncColors(card: Color, page: Color, textOnTint: Color) -> some View {
        environment(\.syncCardColor, card).environment(\.syncPageColor, page).environment(\.syncTextOnTint, textOnTint)
    }
}

public typealias SyncView = SyncKitUI.SyncView
public typealias SyncWelcomeView = SyncKitUI.SyncWelcomeView
public typealias SyncOfferView = SyncKitUI.SyncOfferView
public typealias SyncProgressView = SyncKitUI.SyncProgressView
public typealias SyncStatusRow = SyncKitUI.SyncStatusRow
public typealias SyncOpeningFailureView = SyncKitUI.SyncOpeningFailureView
#if DEBUG
public typealias SyncPicture = SyncKitUI.SyncPicture
#endif
#endif
