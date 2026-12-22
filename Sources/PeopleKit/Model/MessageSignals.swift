import Foundation

/// What a message seems to ask for. Only ever used to decide whom to remind
/// you about. Nothing here writes, completes or rephrases a message.
public struct MessageSignal: Sendable, Codable, Equatable {
    public struct Plan: Sendable, Codable, Equatable {
        /// What was suggested, such as "lunch".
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
    /// Judges the last of these messages. The ones before it are context.
    /// Nil when it couldn't be judged now, and should be tried again later.
    func read(_ messages: [ConversationMessage], with name: String) async -> MessageSignal?
}
