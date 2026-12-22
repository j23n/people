import Foundation

/// One line that `signal-cli receive` prints, with only what the app uses.
struct SignalReceived: Decodable {
    var envelope: SignalEnvelope?
}

struct SignalEnvelope: Decodable {
    struct Content: Decodable {
        struct Group: Decodable {
            var groupId: String
            var groupName: String?
        }
        struct Mention: Decodable {
            var number: String?
            var uuid: String?
            var start: Int
            var length: Int
        }
        struct Attachment: Decodable { var isVoiceNote: Bool? }
        struct Poll: Decodable { var question: String? }
        struct Deletion: Decodable { var targetTimestamp: Int }
        struct AdminDeletion: Decodable {
            var targetAuthorUuid: String?
            var targetTimestamp: Int
        }
        struct Present: Decodable {}

        var timestamp: Int?
        var message: String?
        var expiresInSeconds: Int?
        var viewOnce: Bool?
        var mentions: [Mention]?
        var attachments: [Attachment]?
        var sticker: Present?
        var contacts: [Present]?
        var payment: Present?
        var pollCreate: Poll?
        var remoteDelete: Deletion?
        var adminDelete: AdminDeletion?
        var groupInfo: Group?
        var storyContext: Present?

        /// Whether the sender chose for it not to last.
        var isFleeting: Bool { expiresInSeconds ?? 0 > 0 || viewOnce == true }
    }

    struct Edit: Decodable {
        var targetSentTimestamp: Int
        var dataMessage: Content
    }

    /// Something you wrote on another device.
    struct Sent: Decodable {
        var destinationNumber: String?
        var destinationUuid: String?
        var editMessage: Edit?
        var content: Content

        private enum CodingKeys: CodingKey { case destinationNumber, destinationUuid, editMessage }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            destinationNumber = try values.decodeIfPresent(String.self, forKey: .destinationNumber)
            destinationUuid = try values.decodeIfPresent(String.self, forKey: .destinationUuid)
            editMessage = try values.decodeIfPresent(Edit.self, forKey: .editMessage)
            // The message's own fields sit next to these.
            content = try Content(from: decoder)
        }
    }

    struct Sync: Decodable {
        var sentMessage: Sent?
        var callEvent: CallEvent?
    }

    /// What your phone says about a call. Only the signal-cli that
    /// `Scripts/signal-cli/install.sh` builds prints it.
    struct CallEvent: Decodable {
        var id: SignalCallID?
        var timestamp: Int
        /// "INCOMING" or "OUTGOING".
        var direction: String?
        /// "ACCEPTED", "NOT_ACCEPTED", or something that isn't about answering.
        var event: String?
        /// Missing for group calls.
        var recipientNumber: String?
        var recipientUuid: String?
    }

    /// What the phones of a call say to each other. Whoever calls you says it
    /// to all your devices.
    struct Call: Decodable {
        struct Offer: Decodable { var id: SignalCallID }
        struct Hangup: Decodable {
            var id: SignalCallID
            /// "ACCEPTED" once you picked up on another device.
            var type: String?
        }
        var offerMessage: Offer?
        var hangupMessage: Hangup?
    }

    /// When it was sent.
    var timestamp: Int?

    var sourceNumber: String?
    var sourceUuid: String?
    var sourceName: String?
    var dataMessage: Content?
    var editMessage: Edit?
    var syncMessage: Sync?
    var callMessage: Call?
}

/// An entry of `signal-cli listContacts`.
struct SignalContact: Decodable {
    struct Profile: Decodable { var givenName, familyName: String? }
    var number, uuid, name, nickName: String?
    var profile: Profile?

    /// The name you gave them, before the one they chose.
    var displayName: String? {
        let own = [profile?.givenName, profile?.familyName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return [nickName, name, own].compactMap { $0 }.first { !$0.isEmpty }
    }
}

/// An entry of `signal-cli listGroups`.
struct SignalGroup: Decodable {
    struct Member: Decodable { var uuid: String? }
    var id: String
    var name: String?
    var members: [Member]?
}

/// The Signal account this Mac is linked to.
public struct SignalAccount: Codable, Sendable, Equatable {
    /// Nil for accounts without a phone number.
    public var number: String?
    public var aci: String?
    public init(number: String?, aci: String?) { (self.number, self.aci) = (number, aci) }
}

/// What the app has from Signal.
public struct SignalSummary: Sendable, Equatable {
    /// How many messages.
    public var count = 0
    public var calls = 0
    public var oldest: Date?
    public var linkedAt: Date?
    public var updatedAt: Date?
    /// Set once Signal no longer lets this Mac read.
    public var unlinkedAt: Date?

    public init(count: Int = 0, calls: Int = 0, oldest: Date? = nil, linkedAt: Date? = nil, updatedAt: Date? = nil, unlinkedAt: Date? = nil) {
        (self.count, self.calls, self.oldest, self.linkedAt, self.updatedAt, self.unlinkedAt) = (count, calls, oldest, linkedAt, updatedAt, unlinkedAt)
    }
}
