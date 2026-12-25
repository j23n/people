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

        /// Opens the other app, also where this one could show Apple's own sheet.
        public var link: URL? {
            if let url { return url }
            let address = identity.value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
            return URL(string: channel == .email ? "mailto:\(address)" : "sms:\(address)")
        }
    }

    /// One way to reach someone per app, always in the same order. Each goes to
    /// the address last used there. A number doesn't tell whether someone has
    /// Signal or FaceTime, so those are only here once you used them together.
    public static func ways(for person: Person, used: [Identity: [Channel: Date]]) -> [Option] {
        func latest(_ identity: Identity, _ channels: [Channel]) -> Date? { channels.compactMap { used[identity]?[$0] }.max() }
        func lastUsed(_ identities: [Identity], _ channels: Channel...) -> Identity? {
            identities.compactMap { identity in latest(identity, channels).map { (identity, $0) } }.max { $0.1 < $1.1 }?.0
        }
        guard !person.hasDied else { return [] }
        let phones = person.identities(.phone), emails = person.identities(.email)
        let mobile = phones.filter { $0.value.hasPrefix("+") }
        var options: [Option] = []
        if let address = lastUsed(mobile + emails, .message) ?? mobile.first { options.append(.init(channel: .message, identity: address, url: nil)) }
        if lastUsed(person.identities, .signal, .signalCall) != nil, let phone = lastUsed(mobile, .signal, .signalCall) ?? mobile.first, let url = signalURL(phone.value) {
            options.append(.init(channel: .signal, identity: phone, url: url))
        }
        if let phone = lastUsed(phones, .phone) ?? phones.first, let url = URL(string: "tel:\(phone.value)") {
            options.append(.init(channel: .phone, identity: phone, url: url))
        }
        if let address = lastUsed(mobile + emails, .facetime, .facetimeAudio), let url = URL(string: "facetime://\(address.value)") {
            options.append(.init(channel: .facetime, identity: address, url: url))
        }
        if let email = lastUsed(emails, .email) ?? emails.first { options.append(.init(channel: .email, identity: email, url: nil)) }
        if let profile = person.identities(.linkedin).first, let url = linkedInURL(profile) { options.append(.init(channel: .linkedin, identity: profile, url: url)) }
        return options
    }

    /// The apps that open one number, address or account.
    public static func options(for identity: Identity) -> [Option] {
        switch identity.kind {
        case .phone:
            let message = identity.value.hasPrefix("+") ? Option(channel: .message, identity: identity, url: nil) : nil
            let call = URL(string: "tel:\(identity.value)").map { Option(channel: .phone, identity: identity, url: $0) }
            return [message, call].compactMap { $0 }
        case .email: return [.init(channel: .email, identity: identity, url: nil)]
        case .linkedin: return linkedInURL(identity).map { [.init(channel: .linkedin, identity: identity, url: $0)] } ?? []
        default: return []
        }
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
        if let address = phones.first(where: { $0.value.hasPrefix("+") }) ?? person.identities(.email).first {
            if let url = URL(string: "facetime://\(address.value)") { options.append(.init(channel: .facetime, identity: address, url: url)) }
            if let url = URL(string: "facetime-audio://\(address.value)") { options.append(.init(channel: .facetimeAudio, identity: address, url: url)) }
        }
        return first(lastUsed, in: options)
    }

    private static func first(_ channel: Channel?, in options: [Option]) -> [Option] {
        options.filter { $0.channel == channel } + options.filter { $0.channel != channel }
    }

    /// Opens Signal itself. Its https link goes through the browser on a Mac.
    static func signalURL(_ number: String) -> URL? {
        guard number.hasPrefix("+"), number.dropFirst().allSatisfy(\.isNumber) else { return nil }
        return URL(string: "sgnl://signal.me/#p/\(number)")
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
