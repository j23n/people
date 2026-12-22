import Crypto
import Foundation

public enum SyncError: Error, Equatable {
    case damaged(String)
    /// The signature is missing, wrong, or by a device that isn't trusted.
    case untrusted(String)
    /// Another device already set up encrypted sync in this account.
    case alreadySetUp
    case notSetUp
    /// This device was removed on another one.
    case removed
    case wrongCode
    case codeExpired
    /// The store offers older data than this device has already seen.
    case wentBackwards(String)
    /// The person deleted the sync data in iCloud's settings. Another device
    /// may have set sync up again since.
    case cleared
}

/// Encrypts each object with its own AES-256 key, which the vault key wraps.
struct Sealer: Sendable {
    private static let magic = Data("PPL1".utf8)
    let vault: String
    /// Vault keys by number. Removing a device adds a new one.
    var keys: [Int: SymmetricKey]
    var current: Int

    private func wrappingKey(_ epoch: Int) throws -> SymmetricKey {
        guard let key = keys[epoch] else { throw SyncError.damaged("missing vault key \(epoch)") }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: Data(vault.utf8), info: Data("people/object-key/1".utf8), outputByteCount: 32)
    }

    /// The name is part of what is authenticated, so an object moved to another
    /// name can't be opened.
    func seal(_ data: Data, name: String) throws -> Data {
        let key = SymmetricKey(size: .bits256)
        let header = try Self.magic + UInt32(current).bytes + AES.KeyWrap.wrap(key, using: wrappingKey(current))
        return try header + AES.GCM.seal(data, using: key, authenticating: header + Data(name.utf8)).combined!
    }

    func open(_ object: Data, name: String) throws -> Data {
        let object = Data(object)
        let headerSize = 4 + 4 + 40
        guard object.count > headerSize, object.prefix(4) == Self.magic else { throw SyncError.damaged(name) }
        let header = object.prefix(headerSize)
        let key = try AES.KeyWrap.unwrap(header.suffix(40), using: wrappingKey(Int(UInt32(bytes: header[4..<8]))))
        return try AES.GCM.open(AES.GCM.SealedBox(combined: object.dropFirst(headerSize)), using: key, authenticating: header + Data(name.utf8))
    }
}

/// Who may read the vault, and the vault key sealed to each of them. Every
/// version is signed by a device that the version before it trusted, so the
/// service that stores them can't add a device of its own.
struct Keyring: Sendable {
    static let recoveryID = "recovery"

    struct Device: Codable, Sendable, Equatable {
        var id: String
        var keys: PublicKeys
        var addedAt: Date
    }

    struct Removed: Codable, Sendable, Equatable {
        var id: String
        var keys: PublicKeys
        /// Anything this device wrote after this number is ignored.
        var lastLog: Int
    }

    struct Details: Codable, Sendable, Equatable {
        var name: String
        var isMac: Bool
    }

    private struct SealedVaultKey: Codable, Sendable { var recipient: String; var key: SealedKey }
    private struct EarlierKey: Codable, Sendable { var epoch: Int; var key: Data }

    private struct Payload: Codable, Sendable {
        var vault: String
        var version: Int
        var previous: Data
        var createdAt: Date
        var devices: [Device]
        var removed: [Removed]
        var recovery: PublicKeys
        var importer: String?
        var epoch: Int
        var vaultKeys: [SealedVaultKey]
        /// Older vault keys, encrypted with the current one.
        var earlier: [EarlierKey]
        /// Device names, encrypted because the service has no need for them.
        var details: Data
    }

    private struct Signed: Codable, Sendable {
        var payload: Data
        var signer: String
        var signatures: Signatures
        /// Only on the first version, so that a recovery code can tell the real
        /// vault from one the service made up.
        var recovery: Signatures?
    }

    private var payload: Payload
    private(set) var object: Data
    private(set) var sealer: Sealer
    private(set) var details: [String: Details]

    var vault: String { payload.vault }
    var version: Int { payload.version }
    var name: String { Self.name(version) }
    var hash: Data { Self.hash(object) }
    var devices: [Device] { payload.devices }
    var removed: [Removed] { payload.removed }
    var importer: String? { payload.importer }
    var createdAt: Date { payload.createdAt }

    static func name(_ version: Int) -> String { "keys/\(version)" }
    /// The hash of the version before `object`.
    static func previous(of object: Data) throws -> Data { try Wire.decode(Payload.self, from: decode(object).payload).previous }
    static func hash(_ object: Data) -> Data { Data(SHA256.hash(data: object)) }
    private static let hpkeInfo = Data("people/vault-key/1".utf8)
    private static func message(_ payload: Data) -> Data { Data("people/keyring/1\0".utf8) + payload }
    private static func context(_ vault: String, _ recipient: String, _ epoch: Int) -> Data { Data("\(vault)|\(recipient)|\(epoch)".utf8) }

    func keys(of device: String) -> PublicKeys? {
        devices.first { $0.id == device }?.keys ?? removed.first { $0.id == device }?.keys
    }

    /// Whether what the device writes now counts.
    func isCurrent(_ device: String) -> Bool { devices.contains { $0.id == device } }

    /// The last log that counts, of each removed device.
    var limits: [String: Int] { Dictionary(removed.map { ($0.id, $0.lastLog) }) { $1 } }

    /// How far someone read each device's logs, without logs that don't count.
    func counted(_ read: [String: Int]) -> [String: Int] {
        let limits = limits
        return Dictionary(uniqueKeysWithValues: read.map { ($0.key, min($0.value, limits[$0.key] ?? .max)) })
    }

    // MARK: Creating versions

    static func create(device: String, keys: PrivateKeys, details: Details, importer: Bool, recovery: PrivateKeys, now: Date) throws -> Keyring {
        let vault = UUID().uuidString.lowercased()
        let sealer = Sealer(vault: vault, keys: [1: SymmetricKey(size: .bits256)], current: 1)
        let payload = Payload(vault: vault, version: 1, previous: Data(), createdAt: now, devices: [Device(id: device, keys: keys.publicKeys, addedAt: now)],
                              removed: [], recovery: recovery.publicKeys, importer: importer ? device : nil, epoch: 1, vaultKeys: [], earlier: [], details: Data())
        return try make(payload, sealer: sealer, details: [device: details], reseal: true, signer: device, keys: keys, recovery: recovery)
    }

    /// The next version, signed by this device or with the recovery code.
    private func next(signer: String, keys: PrivateKeys, now: Date, newKey: Bool = false, _ change: (inout Payload, inout [String: Details]) -> Void) throws -> Keyring {
        var payload = payload, details = details, sealer = sealer
        payload.version += 1
        payload.previous = hash
        payload.createdAt = now
        change(&payload, &details)
        if newKey {
            payload.epoch += 1
            sealer.current = payload.epoch
            sealer.keys[payload.epoch] = SymmetricKey(size: .bits256)
        }
        return try Self.make(payload, sealer: sealer, details: details, reseal: newKey, signer: signer, keys: keys, recovery: nil)
    }

    private static func make(_ base: Payload, sealer: Sealer, details: [String: Details], reseal: Bool, signer: String, keys: PrivateKeys, recovery: PrivateKeys?) throws -> Keyring {
        var payload = base
        let recipients = payload.devices.map { ($0.id, $0.keys) } + [(recoveryID, payload.recovery)]
        let vaultKey = sealer.keys[sealer.current]!
        let kept = reseal ? [] : payload.vaultKeys.filter { entry in recipients.contains { $0.0 == entry.recipient } }
        payload.vaultKeys = try kept + recipients.filter { recipient in !kept.contains { $0.recipient == recipient.0 } }.map { id, publicKeys in
            SealedVaultKey(recipient: id, key: try SealedKey.seal(vaultKey, to: publicKeys, info: hpkeInfo, authenticating: context(payload.vault, id, payload.epoch)))
        }
        if reseal {
            payload.earlier = try sealer.keys.filter { $0.key != sealer.current }.sorted { $0.key < $1.key }.map {
                EarlierKey(epoch: $0.key, key: try sealer.seal($0.value.withUnsafeBytes { Data($0) }, name: "earlier/\($0.key)"))
            }
        }
        payload.details = try sealer.seal(Wire.encode(details), name: "details/\(payload.version)")
        let bytes = try Wire.encode(payload)
        let signed = Signed(payload: bytes, signer: signer, signatures: try keys.sign(message(bytes)), recovery: try recovery?.sign(message(bytes)))
        return Keyring(payload: payload, object: try Wire.encode(signed), sealer: sealer, details: details)
    }

    func adding(_ device: Device, details new: Details, signer: String, keys: PrivateKeys, now: Date) throws -> Keyring {
        try next(signer: signer, keys: keys, now: now) { payload, details in
            payload.devices.removeAll { $0.id == device.id }
            payload.devices.append(device)
            details[device.id] = new
        }
    }

    /// Everything written afterwards uses a new vault key the device never gets.
    func removing(_ id: String, lastLog: Int, signer: String, keys: PrivateKeys, now: Date) throws -> Keyring {
        try next(signer: signer, keys: keys, now: now, newKey: true) { payload, details in
            guard let device = payload.devices.first(where: { $0.id == id }) else { return }
            payload.devices.removeAll { $0.id == id }
            payload.removed.append(Removed(id: id, keys: device.keys, lastLog: lastLog))
            if payload.importer == id { payload.importer = nil }
        }
    }

    /// Gives a device whose database went back a new ID and keys. `lastLog` is
    /// the last of its logs that still counts.
    func replacing(_ id: String, lastLog: Int, with new: Device, signer: String, keys: PrivateKeys, now: Date) throws -> Keyring {
        try next(signer: signer, keys: keys, now: now, newKey: true) { payload, details in
            guard let old = payload.devices.first(where: { $0.id == id }) else { return }
            payload.devices.removeAll { $0.id == id }
            payload.removed.append(Removed(id: id, keys: old.keys, lastLog: lastLog))
            payload.devices.append(new)
            details[new.id] = details[id]
            if payload.importer == id { payload.importer = new.id }
        }
    }

    func settingImporter(_ id: String, signer: String, keys: PrivateKeys, now: Date) throws -> Keyring {
        try next(signer: signer, keys: keys, now: now) { payload, _ in payload.importer = id }
    }

    // MARK: Reading versions

    /// Checks that `object` is the rightful successor of this version. Doesn't
    /// need to be able to open it, so a new device can follow the chain.
    private struct Checked { var payload: Payload; var object: Data }

    private static func check(_ object: Data, after earlier: Checked) throws -> Checked {
        let signed = try decode(object)
        let payload = try Wire.decode(Payload.self, from: signed.payload)
        let signer = signed.signer == recoveryID ? earlier.payload.recovery : earlier.payload.devices.first { $0.id == signed.signer }?.keys
        guard let signer, signer.verify(signed.signatures, over: message(signed.payload)) else { throw SyncError.untrusted(name(earlier.payload.version + 1)) }
        guard payload.vault == earlier.payload.vault, payload.version == earlier.payload.version + 1, payload.previous == hash(earlier.object),
              payload.recovery == earlier.payload.recovery, payload.epoch >= earlier.payload.epoch else { throw SyncError.untrusted(name(payload.version)) }
        return Checked(payload: payload, object: object)
    }

    private static func decode(_ object: Data) throws -> Signed {
        do { return try Wire.decode(Signed.self, from: object) } catch { throw SyncError.damaged("keys") }
    }

    private init(payload: Payload, object: Data, sealer: Sealer, details: [String: Details]) {
        self.payload = payload
        self.object = object
        self.sealer = sealer
        self.details = details
    }

    private init(_ checked: Checked, reader: String, keys: PrivateKeys) throws {
        let payload = checked.payload
        guard let entry = payload.vaultKeys.first(where: { $0.recipient == reader }) else { throw SyncError.removed }
        let current = try keys.open(entry.key, info: Self.hpkeInfo, authenticating: Self.context(payload.vault, reader, payload.epoch))
        var sealer = Sealer(vault: payload.vault, keys: [payload.epoch: current], current: payload.epoch)
        for earlier in payload.earlier {
            sealer.keys[earlier.epoch] = SymmetricKey(data: try sealer.open(earlier.key, name: "earlier/\(earlier.epoch)"))
        }
        let details = try Wire.decode([String: Details].self, from: sealer.open(payload.details, name: "details/\(payload.version)"))
        self.init(payload: payload, object: checked.object, sealer: sealer, details: details)
    }

    /// Moves on to the next version after checking it.
    func advanced(with object: Data, device: String, keys: PrivateKeys) throws -> Keyring {
        let checked = try Self.check(object, after: Checked(payload: payload, object: self.object))
        return try Keyring(checked, reader: device, keys: keys)
    }

    /// Opens a version that is already known to be genuine: one this device
    /// checked earlier, or one another device vouched for while pairing.
    static func open(trusted object: Data, device: String, keys: PrivateKeys) throws -> Keyring {
        let payload = try Wire.decode(Payload.self, from: decode(object).payload)
        return try Keyring(Checked(payload: payload, object: object), reader: device, keys: keys)
    }

    /// Opens the vault with the recovery code, from the first version onwards.
    static func recover(_ objects: [Data], with keys: PrivateKeys) throws -> Keyring {
        guard let first = objects.first else { throw SyncError.notSetUp }
        let signed = try decode(first)
        let payload = try Wire.decode(Payload.self, from: signed.payload)
        guard payload.recovery == keys.publicKeys else { throw SyncError.wrongCode }
        guard payload.version == 1, let proof = signed.recovery, keys.publicKeys.verify(proof, over: message(signed.payload)) else { throw SyncError.untrusted("keys/1") }
        let last = try objects.dropFirst().reduce(Checked(payload: payload, object: first)) { try check($1, after: $0) }
        return try Keyring(last, reader: recoveryID, keys: keys)
    }
}
