import Foundation
import PeopleKit

struct MailAddress: Equatable, Sendable {
    var name: String?
    var identity: Identity
}

/// What the app knows about an email, apart from its text.
struct MailHeader: Equatable, Sendable {
    var number: Int
    var date: Date
    var id: String?
    var subject: String?
    var from: MailAddress?
    var recipients: [MailAddress]
    var isDraft: Bool
    /// Gmail's own word that it was sent from this mailbox.
    var isSent: Bool
    /// Newsletters, mailing lists, receipts from machines.
    var isAutomatic: Bool
}

extension MailHeader {
    /// Reads the names and values the server lists for one email.
    init?(_ fields: [IMAPValue]) {
        var values: [String: IMAPValue] = [:]
        for index in stride(from: 0, to: fields.count - 1, by: 2) {
            guard let name = fields[index].word?.uppercased() else { return nil }
            values[name.hasPrefix("BODY[") ? "HEADERS" : name] = fields[index + 1]
        }
        guard let number = values["UID"]?.word.flatMap(Int.init), let envelope = values["ENVELOPE"]?.list, envelope.count >= 10 else { return nil }
        let received = values["INTERNALDATE"]?.string.flatMap(MailText.date), written = envelope[0].string.flatMap(MailText.date)
        // A sender's clock can be wrong, but an email can't arrive before it
        // was written. When it was received can be the day a mailbox moved.
        guard let date = [written, received].compactMap({ $0 }).min() else { return nil }
        func words(_ name: String) -> Set<String> { Set((values[name]?.list ?? []).compactMap { $0.string?.lowercased() }) }

        self.number = number
        self.date = date
        id = envelope[9].string.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        subject = envelope[1].string.map(MailText.decode).flatMap { $0.isEmpty ? nil : $0 }
        from = Self.addresses(envelope[2]).first
        recipients = [5, 6, 7].flatMap { Self.addresses(envelope[$0]) }
        isDraft = words("FLAGS").contains("\\draft")
        isSent = words("X-GM-LABELS").contains("\\sent")
        isAutomatic = Self.isAutomatic(headers: values["HEADERS"]?.string ?? "", sender: from?.identity.value ?? "")
    }

    private static func addresses(_ value: IMAPValue) -> [MailAddress] {
        (value.list ?? []).compactMap { entry in
            // Without a host it is the name of a group, not an address.
            guard let parts = entry.list, parts.count >= 4, let box = parts[2].string, let host = parts[3].string,
                  !box.isEmpty, !host.isEmpty, !(box + host).contains(where: \.isWhitespace) else { return nil }
            var name = parts[0].string.map(MailText.decode)
            // Some programs put quotes around the whole name.
            if let quoted = name, quoted.count > 2, let mark = quoted.first, "'\"".contains(mark), quoted.last == mark { name = String(quoted.dropFirst().dropLast()) }
            return MailAddress(name: name.flatMap { $0.isEmpty ? nil : $0 }, identity: Identity(.email, "\(box)@\(host)".lowercased()))
        }
    }

    static func isAutomatic(headers: String, sender: String) -> Bool {
        for line in headers.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            // The value can be on the next line. Having one at all is enough.
            case "list-id", "list-post", "list-unsubscribe": return true
            case "precedence": if ["bulk", "list", "junk"].contains(parts[1]) { return true }
            case "auto-submitted": if !parts[1].isEmpty, !parts[1].hasPrefix("no") { return true }
            default: break
            }
        }
        let box = sender.prefix { $0 != "@" }.filter { $0.isLetter || $0.isNumber }
        return ["noreply", "donotreply", "nichtantworten", "mailerdaemon"].contains { box.contains($0) }
            || ["postmaster", "newsletter", "notification", "notifications", "bounce", "bounces"].contains(String(box))
    }

    // MARK: Becoming history

    /// The same on every Mac and in every folder.
    var itemID: String {
        StableID.make("email", id ?? "\(Int(date.timeIntervalSince1970)) \(from?.identity.value ?? "") \(subject ?? "")")
    }

    /// Nil when nobody else was involved. More recipients than a meeting may
    /// have make it an announcement, not contact with each of them.
    func item(isOutgoing: Bool, own: Set<Identity>) -> HistoryItem? {
        var others: [Identity] = []
        for address in recipients where !own.contains(address.identity) && !others.contains(address.identity) { others.append(address.identity) }
        let people = isOutgoing ? others : from.map { [$0.identity] } ?? []
        guard !people.isEmpty else { return nil }
        return HistoryItem(id: itemID, channel: .email, direction: isOutgoing ? .outgoing : .incoming, date: date, participants: people,
                           group: others.count > MailImporter.largeEmail ? "email:\(itemID)" : nil, title: subject)
    }
}
