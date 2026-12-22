import SyncKit

// What the app uses of SyncKit. It imports only PeopleKit, because both have an
// `EntityID`.

public typealias SecretStore = SyncKit.SecretStore
public typealias RecoveryCode = SyncKit.RecoveryCode
public typealias PairingCode = SyncKit.PairingCode
public typealias JoinRequest = SyncKit.JoinRequest
public typealias SyncDevice = SyncKit.SyncDevice
public typealias SyncReport = SyncKit.SyncReport
public typealias SyncError = SyncKit.SyncError
public typealias ObjectStoreError = SyncKit.ObjectStoreError
