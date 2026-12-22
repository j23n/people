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
    /// "Today", "Yesterday", "Tuesday 1 December", with the year when it isn't this one.
    public func day(_ date: Date) -> String {
        let days = days(from: date, to: now)
        if (0...1).contains(days) { return ago(date) }
        return full(date) + (calendar.isDate(date, equalTo: now, toGranularity: .year) || days < 0 ? "" : " \(calendar.component(.year, from: date))")
    }
    /// "Today", "Tomorrow", "Thursday", "14 February"
    public func ahead(_ date: Date) -> String {
        switch days(from: now, to: date) {
        case ..<1: "Today"
        case 1: "Tomorrow"
        case ..<7: format(.dateTime.weekday(.wide), date)
        default: long(date)
        }
    }
    /// "Tue"
    public func weekday(_ date: Date) -> String { format(.dateTime.weekday(.abbreviated), date) }
    /// "Wednesday"
    func weekdayName(_ date: Date) -> String { format(.dateTime.weekday(.wide), date) }
    /// "December 2026"
    public func month(_ date: Date) -> String { format(.dateTime.month(.wide).year(), date) }
    /// "10:02"
    public func time(_ date: Date) -> String { format(.dateTime.hour().minute(), date) }

    /// "today at 10:02", "on 5 December at 09:15"
    public func moment(_ date: Date) -> String {
        switch days(from: date, to: now) {
        case 0: "today at \(time(date))"
        case 1: "yesterday at \(time(date))"
        default: "on \(long(date)) at \(time(date))"
        }
    }

    /// "45 min", "2 h", "1 h 30 min"
    public func shortDuration(_ seconds: TimeInterval) -> String {
        let minutes = max(Int((seconds / 60).rounded()), 1)
        return [minutes >= 60 ? "\(minutes / 60) h" : nil, minutes % 60 > 0 ? "\(minutes % 60) min" : nil].compactMap { $0 }.joined(separator: " ")
    }

    /// "Called 4 days ago"
    public func contact(_ last: LastContact) -> String {
        let verb = switch last.channel {
        case .phone, .facetime, .facetimeAudio, .signalCall: "Called"
        case .meeting, .inPerson: "Met"
        case .email: "Emailed"
        case .message, .signal, .linkedin: "Wrote"
        }
        return "\(verb) \(ago(last.date).lowercased())"
    }

    /// The main line for an item, such as its text, its subject or "Phone call".
    public func headline(_ item: HistoryItem) -> String {
        switch item.channel {
        case .message, .signal, .linkedin: item.text ?? item.title ?? "Message"
        case .email: item.title ?? "Email"
        case .phone: item.missed ? "Missed call" : "Phone call"
        case .facetime, .facetimeAudio: item.missed ? "Missed FaceTime" : "FaceTime call"
        case .signalCall: item.missed ? "Missed Signal call" : "Signal call"
        case .meeting: item.title ?? "Event"
        case .inPerson: item.title ?? "In person"
        }
    }
}

extension Channel {
    public var name: String {
        switch self {
        case .message: "Messages"
        case .email: "Email"
        case .signal, .signalCall: "Signal"
        case .linkedin: "LinkedIn"
        case .phone: "Phone"
        case .facetime: "FaceTime"
        case .facetimeAudio: "FaceTime Audio"
        case .meeting: "Meeting"
        case .inPerson: "In person"
        }
    }
}
