import Foundation
import PhoneNumberKit

/// A phone number, email address or account in one standard form, so the same
/// one written two ways compares equal.
public struct Identity: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        case phone, email
        /// A sender without a number, such as a delivery company's name.
        case sender
        case signal, linkedin
        /// Someone at an event of Days who is only a name. It never belongs to
        /// a person, because it can be anyone.
        case name
    }

    public let key: String

    public init(key: String) { self.key = key }
    public init(_ kind: Kind, _ value: String) { key = "\(kind.rawValue):\(value)" }

    /// Reads whatever a contact, a message or a call record holds.
    /// `region` is used for numbers without a country code, such as "DE".
    public init?(_ raw: String, region: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["tel:", "mailto:", "sms:", "e:", "p:"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        guard !text.isEmpty else { return nil }
        if text.contains("@") {
            self.init(.email, text.lowercased())
        } else if let number = PhoneNumbers.standard(text, region: region) {
            self.init(.phone, number)
        } else if text.contains(where: \.isLetter) {
            self.init(.sender, text.lowercased())
        } else {
            // Short codes and numbers the library doesn't know keep their digits.
            let digits = text.filter { $0.isASCII && ($0.isNumber || $0 == "+") }
            guard !digits.isEmpty else { return nil }
            self.init(.phone, digits)
        }
    }

    /// Reads a phone number or an email address that someone types. Nil until
    /// it is a whole one.
    public init?(typed text: String, region: String) {
        guard let identity = Identity(text, region: region) else { return nil }
        switch identity.kind {
        case .phone: guard PhoneNumbers.standard(identity.value, region: region) != nil else { return nil }
        case .email:
            let parts = identity.value.split(separator: "@", omittingEmptySubsequences: false), domain = parts.last?.split(separator: ".", omittingEmptySubsequences: false) ?? []
            guard parts.count == 2, parts.first?.isEmpty == false, domain.count > 1, domain.allSatisfy({ !$0.isEmpty }), !identity.value.contains(where: \.isWhitespace) else { return nil }
        default: return nil
        }
        self = identity
    }

    public var kind: Kind? { Kind(rawValue: String(key.prefix { $0 != ":" })) }
    public var value: String { String(key.drop { $0 != ":" }.dropFirst()) }
    public var description: String { key }
    public var linkID: EntityID { EntityID(.link, key) }

    /// How it is shown to the person.
    public var formatted: String {
        switch kind {
        case .phone: PhoneNumbers.display(value)
        // The value is a long identifier that Signal itself never shows.
        case .signal: "Signal contact"
        // Profiles are kept the way they are written in links.
        case .linkedin: value.removingPercentEncoding ?? value
        default: value
        }
    }

    public static func < (lhs: Identity, rhs: Identity) -> Bool { lhs.key < rhs.key }
    public init(from decoder: Decoder) throws { key = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(key)
    }
}

enum PhoneNumbers {
    private struct Cache {
        let utility = PhoneNumberUtility()
        var standard: [String: String?] = [:]
        var display: [String: String] = [:]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache = Cache()

    static func standard(_ text: String, region: String) -> String? {
        lock.withLock {
            let key = region + text
            if let known = cache.standard[key] { return known }
            let number = try? cache.utility.parse(text, withRegion: region, ignoreType: true)
            let result = number.map { cache.utility.format($0, toType: .e164) }
            cache.standard[key] = .some(result)
            return result
        }
    }

    static func display(_ standard: String) -> String {
        lock.withLock {
            if let known = cache.display[standard] { return known }
            let number = try? cache.utility.parse(standard, ignoreType: true)
            let result = number.map { cache.utility.format($0, toType: .international) } ?? standard
            cache.display[standard] = result
            return result
        }
    }
}
