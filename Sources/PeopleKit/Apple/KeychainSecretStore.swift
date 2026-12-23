#if canImport(Security)
import Foundation
import Security
import SyncKit

public struct KeychainError: Error, CustomStringConvertible {
    public let status: OSStatus
    public var description: String { SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)" }
}

/// Keeps secrets in the Keychain, readable only on this device. They are left
/// out of iCloud Keychain, and can't be restored from a backup elsewhere.
public struct KeychainSecretStore: SyncKit.SecretStore {
    let service: String

    public init(service: String) { self.service = service }

    /// The current Keychain first. A Mac app built without a developer team may
    /// not use that one, and gets the older login keychain instead.
    private var places: [Bool] {
        #if os(macOS)
        [true, false]
        #else
        [true]
        #endif
    }

    private func query(_ name: String, modern: Bool) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name, kSecUseDataProtectionKeychain: modern, kSecAttrSynchronizable: false]
    }

    public func read(_ name: String) throws -> Data? {
        for modern in places {
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query(name, modern: modern).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &item)
            switch status {
            case errSecSuccess: return item as? Data
            case errSecItemNotFound, errSecMissingEntitlement: continue
            default: throw KeychainError(status: status)
            }
        }
        return nil
    }

    public func write(_ name: String, _ data: Data) throws {
        for modern in places {
            let base = query(name, modern: modern)
            var status = SecItemUpdate(base as CFDictionary, [kSecValueData: data] as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(base.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
            }
            if status == errSecSuccess { return }
            guard status == errSecMissingEntitlement, modern != places.last else { throw KeychainError(status: status) }
        }
    }

    public func remove(_ name: String) throws {
        for modern in places {
            let status = SecItemDelete(query(name, modern: modern) as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(status) else { throw KeychainError(status: status) }
        }
    }

    /// The key for the local database, made on first use.
    public func databaseKey() throws -> Data {
        if let key = try read("database-key") { return key }
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        try write("database-key", Data(bytes))
        return Data(bytes)
    }
}
#endif
