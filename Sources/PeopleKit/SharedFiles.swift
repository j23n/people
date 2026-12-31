import Crypto
import Foundation
#if canImport(Security)
import Security
#endif

/// A file that one app leaves for another, sealed with AES-GCM. Most hold JSON.
/// The file's name goes into the seal.
enum SealedFile {
    private struct Version: Decodable { var version: Int }

    static func seal(_ content: some Encodable, as name: String, with key: Data) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        guard let box = try AES.GCM.seal(encoder.encode(content), using: SymmetricKey(data: key), authenticating: Data(name.utf8)).combined else { throw CocoaError(.fileWriteUnknown) }
        return box
    }

    /// Nil when it has another version than `version`. Throws when it's damaged,
    /// or sealed with another key.
    static func open<Content: Decodable>(_ sealed: Data, as name: String, with key: Data, version: Int) throws -> Content? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let json = try open(sealed, as: name, with: key)
        guard try decoder.decode(Version.self, from: json).version == version else { return nil }
        return try decoder.decode(Content.self, from: json)
    }

    static func open(_ sealed: Data, as name: String, with key: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key), authenticating: Data(name.utf8))
    }
}

/// A folder in an App Group that this app is in with one other app. The keys for
/// the files are in a Keychain access group that only these two are in.
struct SharedFolder: Sendable {
    #if canImport(Security)
    struct Failure: Error, CustomStringConvertible {
        let status: OSStatus
        var description: String { SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)" }
    }

    private let folder: URL
    private let keychain: String

    /// Takes the names of the Info.plist's settings that hold the groups. Nil
    /// when this build isn't in them.
    init?(group: String, keychain: String) {
        func setting(_ name: String) -> String? { (Bundle.main.object(forInfoDictionaryKey: name) as? String).flatMap { $0.isEmpty ? nil : $0 } }
        // Without a team, the access group starts with the dot after it.
        guard let group = setting(group), let keychain = setting(keychain), !keychain.hasPrefix("."),
              let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        self.folder = folder.appending(path: "Shared", directoryHint: .isDirectory)
        self.keychain = keychain
    }

    /// `key` is the Keychain's service for the file's key, which is made the
    /// first time.
    func write(_ name: String, key service: String, _ seal: (Data) throws -> Data) throws {
        var file = folder.appending(path: name)
        let sealed = try seal(key(service))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        // Sync also changes people while the device is locked.
        try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try sealed.write(to: file, options: .atomic)
        #endif
        // A backup doesn't have the key.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    func remove(_ name: String) throws {
        let file = folder.appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    /// Nil when there is no such file. Throws when it can't be read.
    func read(_ name: String) throws -> Data? {
        do { return try Data(contentsOf: folder.appending(path: name)) } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    /// Nil when there is no such file.
    func changedAt(_ name: String) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: folder.appending(path: name).path)[.modificationDate] as? Date
    }

    private func item(_ service: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "key", kSecAttrAccessGroup: keychain, kSecUseDataProtectionKeychain: true]
    }

    func existingKey(_ service: String) throws -> Data? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item(service).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let key = found as? Data else { throw Failure(status: status) }
        return key
    }

    private func key(_ service: String) throws -> Data {
        if let key = try existingKey(service) { return key }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let added = SecItemAdd(item(service).merging([kSecValueData: key, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
        return key
    }
    #else
    init?(group: String, keychain: String) { nil }
    func write(_ name: String, key service: String, _ seal: (Data) throws -> Data) throws {}
    func remove(_ name: String) throws {}
    func read(_ name: String) throws -> Data? { nil }
    func changedAt(_ name: String) -> Date? { nil }
    func existingKey(_ service: String) throws -> Data? { nil }
    #endif
}
