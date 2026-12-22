import Crypto
import Foundation

/// Letters and digits that are hard to mistake for one another.
enum CodeAlphabet {
    static let characters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    static func random(_ count: Int) -> [Character] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in characters.randomElement(using: &generator)! }
    }

    /// Drops spaces and dashes. Nil when something else doesn't belong.
    static func normalise(_ text: String) -> [Character]? {
        let kept = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        return kept.allSatisfy(characters.contains) ? Array(kept) : nil
    }

    static func groups(_ characters: [Character]) -> [String] {
        stride(from: 0, to: characters.count, by: 4).map { String(characters[$0..<min($0 + 4, characters.count)]) }
    }
}

/// The way back in when every device is lost: eight groups of four characters.
/// Thirty are random, which is 150 bits. The last two catch typing mistakes.
public struct RecoveryCode: Sendable, Equatable {
    public let groups: [String]
    private let characters: [Character]

    public init() {
        let secret = CodeAlphabet.random(30)
        characters = secret + Self.checksum(secret)
        groups = CodeAlphabet.groups(characters)
    }

    /// Nil when a character is wrong or missing.
    public init?(_ text: String) {
        guard let characters = CodeAlphabet.normalise(text), characters.count == 32,
              Self.checksum(Array(characters.prefix(30))) == Array(characters.suffix(2)) else { return nil }
        self.characters = characters
        groups = CodeAlphabet.groups(characters)
    }

    public var text: String { groups.joined(separator: " ") }

    func keys() throws -> PrivateKeys { try .derive(from: SymmetricKey(data: Data(String(characters).utf8))) }

    private static func checksum(_ secret: [Character]) -> [Character] {
        let digest = Array(SHA256.hash(data: Data(("people/recovery-check/1/" + String(secret)).utf8)))
        return digest.prefix(2).map { CodeAlphabet.characters[Int($0) % 32] }
    }
}

/// The one-time secret a new device scans or types. It never goes through the
/// object store. Both sides use it to prove that their messages are genuine.
public struct PairingCode: Sendable, Equatable {
    public static let lifetime: TimeInterval = 10 * 60
    static let scheme = "people-pair:"

    public let groups: [String]
    private let characters: [Character]

    public init() {
        characters = CodeAlphabet.random(12)
        groups = CodeAlphabet.groups(characters)
    }

    /// Reads typed characters or the contents of the QR code.
    public init?(_ text: String) {
        let text = text.hasPrefix(Self.scheme) ? String(text.dropFirst(Self.scheme.count)) : text
        guard let characters = CodeAlphabet.normalise(text), characters.count == 12 else { return nil }
        self.characters = characters
        groups = CodeAlphabet.groups(characters)
    }

    public var text: String { groups.joined(separator: " ") }
    public var qrContent: String { Self.scheme + String(characters) }

    /// Where the two devices leave their messages.
    var place: String { "pair/" + key("place").withUnsafeBytes { Data($0.prefix(16)).hex } }

    func key(_ purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(String(characters).utf8)), info: Data("people/pair/\(purpose)/1".utf8), outputByteCount: 32)
    }

    /// The code is too short to hide anything for long, but nothing secret is
    /// ever sent under it: only public keys and a device name.
    func protect(_ message: Data, as purpose: String) throws -> Data {
        try AES.GCM.seal(message, using: key(purpose)).combined!
    }

    func open(_ data: Data, as purpose: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key(purpose))
    }
}
