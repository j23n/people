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

    func format(_ template: Date.FormatStyle, _ date: Date) -> String {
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

    /// "12 January", with the year when it isn't this year or a close one.
    public func longDated(_ date: Date) -> String { abs(days(from: date, to: now)) < 300 ? long(date) : format(.dateTime.day().month(.wide).year(), date) }
    /// "12 January"
    public func long(_ date: Date) -> String { format(.dateTime.day().month(.wide), date) }
    /// "30 January"
    public func birthday(_ birthday: Birthday) -> String {
        // A leap year, so 29 February exists.
        calendar.date(from: DateComponents(year: 2000, month: birthday.month, day: birthday.day)).map(long) ?? birthday.text
    }
    /// "Tuesday 22 December"
    public func full(_ date: Date) -> String { format(.dateTime.weekday(.wide).day().month(.wide), date).replacingOccurrences(of: ",", with: "") }
    /// "Today", "Yesterday", "Tuesday 1 December", with the year when it isn't this one.
    public func day(_ date: Date) -> String {
        dated(full(date), date)
    }
    /// "Today", "Yesterday", "Tue 1 Dec", with the year when it isn't this one.
    public func shortDay(_ date: Date) -> String {
        dated(format(.dateTime.weekday(.abbreviated).day().month(.abbreviated), date).replacingOccurrences(of: ",", with: ""), date)
    }
    private func dated(_ name: String, _ date: Date) -> String {
        let days = days(from: date, to: now)
        if (0...1).contains(days) { return ago(date) }
        return name + (calendar.isDate(date, equalTo: now, toGranularity: .year) || days < 0 ? "" : " \(calendar.component(.year, from: date))")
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
    public func weekdayName(_ date: Date) -> String { format(.dateTime.weekday(.wide), date) }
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

    /// "Email priya@example.com, birthday 30 January". `isPlain` leaves out what
    /// numbers and addresses are, for a new contact.
    public func details(_ details: ContactDetails, isPlain: Bool = false) -> String {
        // An edit names the new one too.
        let added = details.identities.filter { new in !details.edits.contains { if case .identity(_, new) = $0 { true } else { false } } }
        let parts = details.edits.map(describe) + added.map { identity in
            identity.kind == .linkedin ? "LinkedIn profile" : isPlain ? identity.formatted : named(identity)
        } + [details.address.map { "address \($0)" }, details.birthday.map { "birthday \(birthday($0))" }, details.deathday.map { "died \(date($0))" }, details.photo.map { _ in "photo" }].compactMap { $0 }
        let text = parts.joined(separator: ", ")
        // An email address keeps its case.
        return isPlain && details.edits.isEmpty && added.first.map { $0.kind != .linkedin } == true ? text : text.prefix(1).uppercased() + text.dropFirst()
    }

    private func named(_ identity: Identity) -> String { (identity.kind == .email ? "email " : "phone ") + identity.formatted }

    /// "phone +1 202-555-0142 instead of +1 202-555-0116"
    private func describe(_ edit: ContactEdit) -> String {
        switch edit {
        case let .identity(old, new): return new.map { "\(named($0)) instead of \(old.formatted)" } ?? "no \(named(old))"
        case let .detail(detail, old, new):
            func read(_ value: String) -> String {
                switch detail { case .birthday: Birthday(value).map(birthday) ?? value; case .deathday: Birthday(value).map(date) ?? value; default: value }
            }
            let name = switch detail { case .name: "name"; case .organisation: "company"; case .jobTitle: "job title"; case .address: "address"; case .birthday: "birthday"; case .deathday: "death day" }
            guard let new else { return "no \(name)" }
            return "\(name) \(read(new))" + (old.map { " instead of \(read($0))" } ?? "")
        }
    }

    /// What tells a contact from another one with the same name.
    public func summary(_ entry: AddressBookEntry) -> String {
        let identities = entry.contact.identities.map(\.identity).filter { [.phone, .email].contains($0.kind) }
        if !identities.isEmpty { return identities.prefix(2).map(\.formatted).joined(separator: ", ") }
        return entry.contact.organisation ?? entry.contact.address ?? "No number or email"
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
