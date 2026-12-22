import Foundation

/// Ways to reach someone. The app opens the right place and fills in who it
/// goes to. There is deliberately no way to pass any message text.
public enum Reaching {
    public struct Option: Identifiable, Sendable, Hashable {
        public let channel: Channel
        public let identity: Identity
        /// Opens another app. Nil where the app shows Apple's own sheet.
        public let url: URL?
        public var id: String { "\(channel.rawValue) \(identity.key)" }
    }

    /// Where a message can be written, with the one last used first.
    public static func messageOptions(for person: Person, lastUsed: Channel?) -> [Option] {
        var options: [Option] = []
        let phones = person.identities(.phone).filter { $0.value.hasPrefix("+") }, emails = person.identities(.email)
        if let address = phones.first ?? emails.first { options.append(.init(channel: .message, identity: address, url: nil)) }
        if let email = emails.first { options.append(.init(channel: .email, identity: email, url: nil)) }
        // Signal's link needs a number. Its accounts without one can't be opened.
        if let phone = phones.first, let url = signalURL(phone.value) { options.append(.init(channel: .signal, identity: phone, url: url)) }
        if let profile = person.identities(.linkedin).first, let url = linkedInURL(profile) {
            options.append(.init(channel: .linkedin, identity: profile, url: url))
        }
        return first(lastUsed, in: options)
    }

    public static func callOptions(for person: Person, lastUsed: Channel?) -> [Option] {
        var options: [Option] = []
        let phones = person.identities(.phone)
        options += phones.compactMap { phone in URL(string: "tel:\(phone.value)").map { .init(channel: .phone, identity: phone, url: $0) } }
        if let address = phones.first { $0.value.hasPrefix("+") } ?? person.identities(.email).first {
            if let url = URL(string: "facetime://\(address.value)") { options.append(.init(channel: .facetime, identity: address, url: url)) }
            if let url = URL(string: "facetime-audio://\(address.value)") { options.append(.init(channel: .facetimeAudio, identity: address, url: url)) }
        }
        return first(lastUsed, in: options)
    }

    private static func first(_ channel: Channel?, in options: [Option]) -> [Option] {
        options.filter { $0.channel == channel } + options.filter { $0.channel != channel }
    }

    static func signalURL(_ number: String) -> URL? {
        guard number.hasPrefix("+"), number.dropFirst().allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://signal.me/#p/\(number)")
    }

    public static func linkedInURL(_ profile: Identity) -> URL? { URL(string: "https://www.linkedin.com/in/\(profile.value)/") }

    /// The name in a LinkedIn profile address, such as "owen-achebe". Letters
    /// that links can't hold are always escaped, however the address has them.
    public static func linkedInProfile(_ link: String) -> String? {
        guard let range = link.range(of: #"linkedin\.com/in/[^/?#\s]+"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        guard let name = link[range].split(separator: "/").last.map(String.init) else { return nil }
        // LinkedIn's own identifiers are the exception where capitals matter.
        if name.hasPrefix("ACoAA") { return name }
        let plain = (name.removingPercentEncoding ?? name).lowercased()
        return plain.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?.lowercased() ?? plain
    }
}
