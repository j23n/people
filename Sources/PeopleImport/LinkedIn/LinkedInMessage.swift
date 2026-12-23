import Foundation
import PeopleKit

/// A row of the inbox, which has every message there is. It names people by
/// their profile, and has no identifier for the message.
struct LinkedInRow {
    var conversation: String
    var title: String?
    var sender: String?
    var senderName: String?
    var recipients: [String]
    /// In seconds.
    var sentAt: Int
    var subject: String?
    var text: String?
    var hasAttachment: Bool

    /// Nil for drafts, spam and advertisements.
    init?(_ row: LinkedInValue, dates: DateFormatter) {
        guard let conversation = row["CONVERSATION ID"]?.text, let date = row["DATE"]?.text.flatMap(dates.date(from:)),
              row["FOLDER"]?.text?.uppercased() != "SPAM",
              !["IS MESSAGE DRAFT", "IS CONVERSATION DRAFT"].contains(where: { row[$0]?.text?.lowercased() == "yes" }) else { return nil }
        text = row["CONTENT"]?.text
        // Sponsored messages are written as a web page with this in it.
        if text?.contains("class=\"spinmail") == true { return nil }
        self.conversation = conversation
        title = row["CONVERSATION TITLE"]?.text
        sender = row["SENDER PROFILE URL"]?.text.flatMap(Reaching.linkedInProfile)
        senderName = row["FROM"]?.text
        recipients = (row["RECIPIENT PROFILE URLS"]?.text ?? "").split(separator: ",").compactMap { Reaching.linkedInProfile(String($0)) }
        sentAt = Int(date.timeIntervalSince1970)
        subject = row["SUBJECT"]?.text
        hasAttachment = row["ATTACHMENTS"]?.text != nil
    }

    static func dates() -> DateFormatter {
        let result = DateFormatter()
        result.locale = Locale(identifier: "en_US_POSIX")
        result.timeZone = TimeZone(secondsFromGMT: 0)
        result.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
        return result
    }

    /// Finds out which profile is yours, because LinkedIn doesn't say. You are
    /// in every conversation, and not one of your own connections.
    static func own(in rows: [LinkedInRow], name: String?, connections: Set<String>) -> String? {
        var counts: [String: Int] = [:], named: Set<String> = [], senders: Set<String> = []
        for row in rows {
            for profile in Set(row.recipients + [row.sender].compactMap { $0 }) { counts[profile, default: 0] += 1 }
            guard let sender = row.sender else { continue }
            senders.insert(sender)
            if let name, row.senderName == name { named.insert(sender) }
        }
        return counts.keys.filter { !connections.contains($0) }.max { a, b in
            func rank(_ profile: String) -> (Int, Int, Int) { (named.contains(profile) ? 1 : 0, counts[profile] ?? 0, senders.contains(profile) ? 0 : 1) }
            return rank(a) == rank(b) ? a > b : rank(a) < rank(b)
        }
    }
}

/// Something that happened to a message, from the list of changes. People have
/// an identifier here, and usually their profile next to it.
struct LinkedInChange {
    enum Kind { case created, edited, deleted }
    struct Member: Equatable {
        var profile: String, name: String?
        var photo: Picture?
    }
    struct Picture: Equatable {
        /// LinkedIn's name for it, which stays the same while the address changes.
        var id: String
        var url: URL
    }

    var kind: Kind
    var message: String
    var conversation: String?
    var isOutgoing: Bool
    var author: Member?
    /// Everyone else in the conversation. Nil if any of them is unknown.
    var others: [Member]?
    /// In seconds.
    var sentAt: Int?
    var text: String?
    var hasAttachment: Bool

    /// Nil for everything that isn't about a message.
    init?(_ change: LinkedInValue) {
        guard change["resourceName"]?.text == "messages", let message = change["resourceId"]?.text, change["activityStatus"]?.text != "FAILURE" else { return nil }
        switch change["method"]?.text {
        case "CREATE": kind = .created
        case "UPDATE", "PARTIAL_UPDATE": kind = .edited
        case "DELETE": kind = .deleted
        default: return nil
        }
        self.message = message
        let body = [change["processedActivity"], change["activity"]].compactMap { $0 }.first { $0["thread"]?.text != nil }
        conversation = body?["thread"]?.text.map { $0.replacingOccurrences(of: "urn:li:messagingThread:", with: "") }
        let me = change["owner"]?.text, writer = body?["author"]?.text
        isOutgoing = me != nil && me == writer
        let author = Self.member(body?["author~"])
        self.author = author
        let members = body?["thread~"]?["membership"]?.list ?? []
        let found = members.filter { $0["identity"]?.text != me && $0["identity~"]?["member"]?.text != me }.map { member in Self.member(member["identity~"]) ?? (member["identity"]?.text == writer ? author : nil) }
        others = me == nil || found.isEmpty || found.contains(nil) ? nil : found.compactMap { $0 }
        sentAt = body?["createdAt"]?.number.map { Int($0 / 1000) }
        let content = body?["content"]
        text = content?["content"]?["string"]?.text ?? content?["fallback"]?.text
        hasAttachment = [body?["attachments"], content?["attachments"], body?["contentUrns"]].contains { $0?.list.isEmpty == false }
    }

    private static func member(_ found: LinkedInValue?) -> Member? {
        guard let person = found?["member~"] ?? found, let name = person["vanityName"]?.text, let profile = Reaching.linkedInProfile("linkedin.com/in/\(name)") else { return nil }
        let parts = [person["localizedFirstName"]?.text, person["localizedLastName"]?.text].compactMap { $0 }
        return Member(profile: profile, name: parts.isEmpty ? nil : parts.joined(separator: " "), photo: picture(person["profilePicture"]))
    }

    /// The smallest one that is large enough, or else the largest.
    private static func picture(_ found: LinkedInValue?) -> Picture? {
        let sizes = (found?["displayImage~"]?["elements"]?.list ?? []).compactMap { element -> (width: Double, url: URL)? in
            guard let file = element["identifiers"]?.list.first?["identifier"]?.text, let url = URL(string: file), url.scheme == "https",
                  let host = url.host, host == "licdn.com" || host.hasSuffix(".licdn.com") else { return nil }
            let width = element["data"]?["com.linkedin.digitalmedia.mediaartifact.StillImage"]?["storageSize"]?["width"]?.number ?? 0
            return (width, url)
        }.sorted { $0.width < $1.width }
        guard let best = sizes.first(where: { $0.width >= 200 }) ?? sizes.last else { return nil }
        return Picture(id: found?["displayImage"]?.text ?? best.url.path, url: best.url)
    }
}
