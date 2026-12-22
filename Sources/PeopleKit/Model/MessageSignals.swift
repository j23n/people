import Foundation

/// What a message seems to ask for. Only ever used to decide whom to remind
/// you about. Nothing here writes, completes or rephrases a message.
public struct MessageSignal: Sendable, Codable, Equatable {
    public struct Plan: Sendable, Codable, Equatable {
        /// What was suggested, as a word taken from the message, such as "lunch".
        public var activity: String
        /// When, as written in the message, such as "January". May be missing.
        public var time: String?
        public init(activity: String, time: String? = nil) {
            self.activity = activity
            self.time = time
        }
    }

    public var asksForAnswer: Bool
    public var plan: Plan?

    public init(asksForAnswer: Bool = false, plan: Plan? = nil) {
        self.asksForAnswer = asksForAnswer
        self.plan = plan
    }
}

public protocol SignalReader: Sendable {
    func read(_ text: String) async -> MessageSignal
}

/// Finds questions and plans by looking for words, in English and German. Used
/// wherever the on-device model isn't available.
public struct WordSignalReader: SignalReader {
    public init() {}

    static let activities: [String: [String]] = [
        "lunch": ["lunch", "mittagessen", "mittag"], "dinner": ["dinner", "abendessen"], "breakfast": ["breakfast", "brunch", "frühstück"],
        "coffee": ["coffee", "kaffee"], "drinks": ["drinks", "beer", "bier"], "a call": ["call", "telefonieren"],
        "a visit": ["visit", "besuch", "besuchen"], "a walk": ["walk", "hike", "spaziergang", "wandern"], "a meeting": ["meet", "treffen"],
    ]

    static let times = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "januar", "februar", "märz", "mai", "juni", "juli", "oktober", "dezember",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "tomorrow", "tonight", "weekend",
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag", "morgen", "wochenende",
        "next week", "next month", "nächste woche", "nächsten monat",
    ]

    /// Words that make a time point forward instead of back.
    static let past = ["was", "were", "had", "yesterday", "last", "thanks", "thank", "war", "waren", "hatte", "gestern", "letzte", "letzten", "danke"]

    public func read(_ text: String) async -> MessageSignal { scan(text) }

    public func scan(_ text: String) -> MessageSignal {
        let lower = text.lowercased()
        let words = lower.split { !$0.isLetter }.map(String.init)
        let padded = " " + words.joined(separator: " ") + " "
        func has(_ phrase: String) -> Bool { padded.contains(" \(phrase) ") }

        let withoutLinks = lower.split(separator: " ").filter { !$0.contains("://") }.joined(separator: " ")
        let asks = withoutLinks.contains("?")
        let activity = Self.activities.filter { $0.value.contains(where: has) }.keys.min { position($0, in: padded) < position($1, in: padded) }
        guard let activity, !Self.past.contains(where: has) else { return MessageSignal(asksForAnswer: asks) }
        let time = Self.times.filter(has).max { $0.count < $1.count }
        // "Lunch" alone is just a topic. It takes a question or a time.
        guard asks || time != nil else { return MessageSignal(asksForAnswer: asks) }
        let shown = time.flatMap { found in text.range(of: found, options: .caseInsensitive).map { String(text[$0]) } }
        return MessageSignal(asksForAnswer: asks, plan: .init(activity: activity, time: shown))
    }

    private func position(_ activity: String, in text: String) -> Int {
        Self.activities[activity]!.compactMap { text.range(of: " \($0) ").map { text.distance(from: text.startIndex, to: $0.lowerBound) } }.min() ?? .max
    }
}
