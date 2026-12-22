import Foundation

/// Numbers that don't fit JavaScript's are written as text in the export.
struct SignalNumber: Decodable, Hashable {
    let value: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) {
            value = number
        } else if let number = Int(try container.decode(String.self)) {
            value = number
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a number")
        }
    }
}

/// The number that every device of both people knows a call by. It uses all 64
/// bits, which is too large for an `Int`.
struct SignalCallID: Decodable, Hashable {
    let value: UInt64

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(UInt64.self) {
            value = number
        } else if let number = UInt64(try container.decode(String.self)) {
            value = number
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a number")
        }
    }
}

/// One line of the `main.jsonl` that Signal Desktop's "Export chat history"
/// writes, with only what the app uses. The format is Signal's backup format:
/// https://github.com/signalapp/Signal-Desktop/blob/main/protos/Backups.proto
struct SignalFrame: Decodable {
    struct Present: Decodable {}

    struct Name: Decodable {
        var given, family: String?
        var joined: String? { SignalFrame.join(given, family) }
    }

    struct Contact: Decodable {
        var aci: String?
        var e164: SignalNumber?
        var nickname: Name?
        var systemGivenName, systemFamilyName, profileGivenName, profileFamilyName: String?

        /// The name you gave them, before the one they chose.
        var displayName: String? {
            nickname?.joined ?? SignalFrame.join(systemGivenName, systemFamilyName) ?? SignalFrame.join(profileGivenName, profileFamilyName)
        }
    }

    struct Group: Decodable {
        struct Title: Decodable { var title: String? }
        struct Member: Decodable { var userId: String? }
        struct Snapshot: Decodable {
            var title: Title?
            var members: [Member]?
        }
        var snapshot: Snapshot?
    }

    struct Recipient: Decodable {
        var id: SignalNumber
        var contact: Contact?
        var group: Group?
    }

    struct Chat: Decodable {
        var id: SignalNumber
        var recipientId: SignalNumber
    }

    struct Text: Decodable {
        struct Range: Decodable {
            var start, length: Int?
            var mentionAci: String?
        }
        var body: String?
        var bodyRanges: [Range]?
    }

    struct Attachment: Decodable { var flag: String? }

    struct Standard: Decodable {
        var text: Text?
        var attachments: [Attachment]?
    }

    struct StoryReply: Decodable {
        struct TextReply: Decodable { var text: Text? }
        var textReply: TextReply?
        var emoji: String?
    }

    struct Poll: Decodable { var question: String? }
    struct Revision: Decodable { var dateSent: SignalNumber? }

    /// A call with one person.
    struct Call: Decodable {
        /// Missing for some old calls.
        var callId: SignalCallID?
        var direction, state: String?
        var startedCallTimestamp: SignalNumber?
    }

    struct Update: Decodable { var individualCall: Call? }

    struct Item: Decodable {
        var chatId: SignalNumber
        var authorId: SignalNumber?
        var dateSent: SignalNumber?
        var expiresInMs: SignalNumber?
        /// Earlier versions of an edited message, oldest first.
        var revisions: [Revision]?
        var sms: Bool?
        var incoming, outgoing: Present?
        var standardMessage: Standard?
        var contactMessage, stickerMessage, remoteDeletedMessage, adminDeletedMessage, paymentNotification: Present?
        var directStoryReplyMessage: StoryReply?
        var poll: Poll?
        var updateMessage: Update?
    }

    /// Only on the first line.
    var version: SignalNumber?
    var recipient: Recipient?
    var chat: Chat?
    var chatItem: Item?

    private static func join(_ given: String?, _ family: String?) -> String? {
        let parts = [given, family].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Accounts are written as 16 bytes here, and as "7f8c568d-…" elsewhere.
    static func account(_ base64: String?) -> String? {
        guard let base64, let bytes = Data(base64Encoded: base64), bytes.count == 16 else { return nil }
        return NSUUID(uuidBytes: [UInt8](bytes)).uuidString.lowercased()
    }
}

/// The folder Signal Desktop makes. Nothing in it is encrypted.
public struct SignalExportFolder: Sendable {
    public let folder: URL
    var messages: URL { folder.appendingPathComponent("main.jsonl") }

    /// Also accepts the folder it was saved in, if there is only one export.
    public init(_ chosen: URL) throws {
        let files = FileManager.default
        func isExport(_ folder: URL) -> Bool { files.fileExists(atPath: folder.appendingPathComponent("main.jsonl").path) }
        if isExport(chosen) { folder = chosen; return }
        let inside = (try? files.contentsOfDirectory(at: chosen, includingPropertiesForKeys: nil)) ?? []
        let exports = inside.filter { $0.lastPathComponent.hasPrefix("signal-export-") && isExport($0) }
        guard exports.count == 1 else { throw SignalError.notAnExport }
        folder = exports[0]
    }

    /// Deletes what Signal wrote, and the folder if nothing else is in it.
    public func delete() throws {
        let files = FileManager.default
        for name in ["main.jsonl", "metadata.json", "files", ".DS_Store"] {
            let item = folder.appendingPathComponent(name)
            if files.fileExists(atPath: item.path) { try files.removeItem(at: item) }
        }
        if try files.contentsOfDirectory(atPath: folder.path).isEmpty { try files.removeItem(at: folder) }
    }
}

/// Splits what arrives in pieces into lines.
struct LineSplitter {
    private var rest = Data()

    mutating func add(_ data: Data, _ body: (Data) throws -> Void) rethrows {
        rest.append(data)
        var start = rest.startIndex
        while let end = rest[start...].firstIndex(of: 0x0A) {
            let line = rest[start..<end]
            start = end + 1
            if !line.isEmpty { try body(Data(line)) }
        }
        rest = Data(rest[start...])
    }

    mutating func finish(_ body: (Data) throws -> Void) rethrows {
        defer { rest = Data() }
        if !rest.isEmpty { try body(rest) }
    }
}
