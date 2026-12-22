import Foundation

/// A mailbox to read. The password is kept apart, in the Keychain.
public struct MailAccount: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var address: String
    public var server: String
    public var port: Int
    public var username: String
    /// Nil finds out which one the server wants.
    public var encryption: MailEncryption?
    /// Set for a server on this computer, which is recognised by it.
    public var certificate: String?

    public init(id: String = UUID().uuidString, address: String, server: String, port: Int = 993, username: String, encryption: MailEncryption? = nil, certificate: String? = nil) {
        (self.id, self.address, self.server, self.port, self.username) = (id, address, server, port, username)
        (self.encryption, self.certificate) = (encryption, certificate)
    }
}

/// What the app has from a mailbox.
public struct MailSummary: Sendable, Equatable {
    public var count = 0
    public var oldest: Date?
    public var updatedAt: Date?
    public var needsSignIn = false

    public init(count: Int = 0, oldest: Date? = nil, updatedAt: Date? = nil, needsSignIn: Bool = false) {
        (self.count, self.oldest, self.updatedAt, self.needsSignIn) = (count, oldest, updatedAt, needsSignIn)
    }
}

/// What is known about the servers of common providers.
public struct MailProvider: Sendable, Equatable {
    public enum Password: Sendable, Equatable {
        case normal
        /// A separate password for this app, made on the given page.
        case appPassword(URL?)
        /// Only the provider's own sign-in page works.
        case unsupported
    }

    public var name: String
    public var server: String
    public var password: Password

    private static let google = MailProvider(name: "Gmail", server: "imap.gmail.com", password: .appPassword(URL(string: "https://myaccount.google.com/apppasswords")))
    private static let apple = MailProvider(name: "iCloud", server: "imap.mail.me.com", password: .appPassword(URL(string: "https://account.apple.com")))
    private static let microsoft = MailProvider(name: "Outlook", server: "outlook.office365.com", password: .unsupported)
    private static let yahoo = MailProvider(name: "Yahoo", server: "imap.mail.yahoo.com", password: .appPassword(URL(string: "https://login.yahoo.com/account/security")))
    private static let known: [String: MailProvider] = [
        "gmail.com": google, "googlemail.com": google,
        "icloud.com": apple, "me.com": apple, "mac.com": apple,
        "outlook.com": microsoft, "outlook.de": microsoft, "hotmail.com": microsoft, "hotmail.de": microsoft, "live.com": microsoft, "live.de": microsoft, "msn.com": microsoft,
        "yahoo.com": yahoo, "yahoo.de": yahoo,
        "fastmail.com": MailProvider(name: "Fastmail", server: "imap.fastmail.com", password: .appPassword(URL(string: "https://app.fastmail.com/settings/security"))),
        "gmx.de": MailProvider(name: "GMX", server: "imap.gmx.net", password: .normal),
        "gmx.net": MailProvider(name: "GMX", server: "imap.gmx.net", password: .normal),
        "web.de": MailProvider(name: "WEB.DE", server: "imap.web.de", password: .normal),
        "t-online.de": MailProvider(name: "Telekom", server: "secureimap.t-online.de", password: .normal),
        "posteo.de": MailProvider(name: "Posteo", server: "posteo.de", password: .normal),
        "mailbox.org": MailProvider(name: "mailbox.org", server: "imap.mailbox.org", password: .normal),
    ]

    private static func domain(of address: String) -> String? {
        guard let at = address.lastIndex(of: "@") else { return nil }
        let domain = address[address.index(after: at)...].trimmingCharacters(in: .whitespaces).lowercased()
        return domain.contains(".") && !domain.hasSuffix(".") ? domain : nil
    }

    /// Goes by the server first, because many run mail for other domains too.
    public static func find(address: String, server: String) -> MailProvider? {
        known.values.first { $0.server == server.lowercased() } ?? domain(of: address).flatMap { known[$0] }
    }

    /// The server to suggest for an address.
    public static func server(for address: String) -> String? {
        domain(of: address).map { known[$0]?.server ?? "imap.\($0)" }
    }

    /// What to sign in as, when only the address is known. Apple wants the
    /// part before the @, and the whole address if that fails.
    static func usernames(for address: String, server: String) -> [String] {
        server.lowercased() == apple.server ? [String(address.prefix { $0 != "@" }), address] : [address]
    }
}
