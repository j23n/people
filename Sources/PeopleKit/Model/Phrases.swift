import Foundation

/// How dates and history are worded across both apps.
public struct Phrases: Sendable {
    public var calendar: Calendar
    public var locale: Locale
    public var now: Date

    public init(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) {
        self.now = now
        self.calendar = calendar
        self.locale = locale
    }

    private func format(_ template: Date.FormatStyle, _ date: Date) -> String {
        var style = template
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style.locale(locale))
    }

    public func days(from: Date, to: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: to)).day ?? 0
    }

    /// "Today", "Yesterday", "4 days ago", "3 weeks ago", "7 months ago"
    public func ago(_ date: Date) -> String {
        switch days(from: date, to: now) {
        case ..<1: "Today"
        case 1: "Yesterday"
        case let days: "\(span(days: days)) ago"
        }
    }

    /// "4 days", "3 weeks", "7 months", "2 years"
    public func span(days: Int) -> String {
        func count(_ number: Int, _ unit: String) -> String { "\(number) \(unit)\(number == 1 ? "" : "s")" }
        return switch days {
        case ..<14: count(days, "day")
        case ..<63: count(days / 7, "week")
        case ..<730: count(days / 30, "month")
        default: count(days / 365, "year")
        }
    }

    /// "1 Dec", with the year when it isn't this year or a close one.
    public func short(_ date: Date) -> String {
        abs(days(from: date, to: now)) < 300 ? format(.dateTime.day().month(.abbreviated), date) : format(.dateTime.day().month(.abbreviated).year(), date)
    }

    /// "12 January"
    public func long(_ date: Date) -> String { format(.dateTime.day().month(.wide), date) }
    /// "Tuesday 22 December"
    public func full(_ date: Date) -> String { format(.dateTime.weekday(.wide).day().month(.wide), date).replacingOccurrences(of: ",", with: "") }
    /// "10:02"
    public func time(_ date: Date) -> String { format(.dateTime.hour().minute(), date) }
    public func month(_ date: Date) -> String { format(.dateTime.month(.wide).year(), date) }

    /// "today at 10:02", "on 5 December at 09:15"
    public func moment(_ date: Date) -> String {
        switch days(from: date, to: now) {
        case 0: "today at \(time(date))"
        case 1: "yesterday at \(time(date))"
        default: "on \(long(date)) at \(time(date))"
        }
    }

    public func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "less than a minute" }
        if minutes < 60 { return "\(minutes) minute\(minutes == 1 ? "" : "s")" }
        let hours = minutes / 60, rest = minutes % 60
        return "\(hours) hour\(hours == 1 ? "" : "s")" + (rest == 0 ? "" : " \(rest) min")
    }

    /// The main line for an item, such as its text, its subject or "Phone call".
    public func headline(_ item: HistoryItem) -> String {
        switch item.channel {
        case .message, .signal, .linkedin: item.text ?? item.title ?? "Message"
        case .email: item.title ?? "Email"
        case .phone: item.missed ? "Missed call" : "Phone call"
        case .facetime, .facetimeAudio: item.missed ? "Missed FaceTime" : "FaceTime call"
        case .meeting: item.title ?? "Meeting"
        case .inPerson: item.title ?? "In person"
        }
    }

    /// The smaller line under it, such as "Text from Owen".
    public func detail(_ item: HistoryItem, with name: String, groupTitle: String? = nil) -> String {
        let base: String
        switch item.channel {
        case .message, .signal, .linkedin:
            let kind = switch item.channel { case .signal: "Signal message"; case .linkedin: "LinkedIn message"; default: "Text" }
            base = item.direction == .outgoing ? "\(kind) from you" : "\(kind) from \(name)"
        case .email: return item.direction == .outgoing ? "Email from you" : "Email from \(name)"
        case .phone, .facetime, .facetimeAudio:
            let who = item.direction == .outgoing ? "You" : name
            if item.missed { return item.direction == .outgoing ? "You called, no answer" : "\(name) called" }
            base = "\(who) called" + (item.duration.map { ", \(duration($0))" } ?? "")
        case .meeting: base = item.duration.map { "Meeting, \(duration($0))" } ?? "Meeting"
        case .inPerson: base = "In person"
        }
        guard item.group != nil, item.channel != .meeting else { return base }
        return base + (item.title.map { ", in \($0)" } ?? ", in a group")
    }
}

extension Channel {
    public var name: String {
        switch self {
        case .message: "Messages"
        case .email: "Email"
        case .signal: "Signal"
        case .linkedin: "LinkedIn"
        case .phone: "Phone"
        case .facetime: "FaceTime"
        case .facetimeAudio: "FaceTime Audio"
        case .meeting: "Meeting"
        case .inPerson: "In person"
        }
    }
}
