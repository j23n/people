import Foundation

/// Names one thing the person can edit. The part before the first colon is its
/// kind. Links and dismissals use a predictable name, so that two devices that
/// create the same one while offline end up editing the same record.
public struct EntityID: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public enum Kind: String, Sendable, CaseIterable {
        case person
        /// A phone number, email or account, and the person it belongs to.
        case link
        case note
        case reminder
        case relationship
        /// A nudge that was put off or dismissed.
        case dismissal
        /// Two people confirmed to be different, so they aren't suggested again.
        case distinct
        /// A number, email or group chat whose messages must not be kept.
        case exclusion
        /// A message sent, or a call made, from the app itself.
        case outreach
        /// Who is at a calendar event, or at every one in a series.
        case event
        /// Something all devices agree on, such as which Mac imports.
        case setting
    }

    static let importer = EntityID(.setting, "importer")

    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ kind: Kind, _ name: String) { rawValue = "\(kind.rawValue):\(name)" }
    public static func new(_ kind: Kind) -> EntityID { EntityID(kind, UUID().uuidString.lowercased()) }

    public var kind: Kind? { Kind(rawValue: String(rawValue.prefix { $0 != ":" })) }
    public var name: String { String(rawValue.drop { $0 != ":" }.dropFirst()) }
    public var description: String { rawValue }

    public static func < (lhs: EntityID, rhs: EntityID) -> Bool { lhs.rawValue < rhs.rawValue }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum FieldValue: Hashable, Sendable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)

    public var string: String? { if case let .string(value) = self { value } else { nil } }
    public var number: Double? { if case let .number(value) = self { value } else { nil } }
    public var bool: Bool? { if case let .bool(value) = self { value } else { nil } }
}

/// One of several values a field was given on devices that hadn't synced yet.
public struct FieldVersion: Hashable, Sendable, Codable {
    public let value: FieldValue
    public let device: String
    public let changedAt: Date

    public init(value: FieldValue, device: String, changedAt: Date) {
        self.value = value
        self.device = device
        self.changedAt = changedAt
    }
}

/// Something deleted on one device while another one was still editing it.
public struct DeletionDispute: Hashable, Sendable, Codable {
    public let deletedOn: String
    public let deletedAt: Date
    public let editedOn: String
    public let editedAt: Date
}

/// The current state of one entity, read out of its mergeable document.
public struct EntityRecord: Sendable, Codable, Equatable {
    public let id: EntityID
    public var fields: [String: FieldValue]
    /// Fields that hold more than one value, with the shown value first.
    public var conflicts: [String: [FieldVersion]]
    public var dispute: DeletionDispute?

    public subscript(string key: String) -> String? { fields[key]?.string.flatMap { $0.isEmpty ? nil : $0 } }
    public subscript(date key: String) -> Date? { fields[key]?.number.map(Date.init(timeIntervalSince1970:)) }
    public subscript(flag key: String) -> Bool { fields[key]?.bool ?? false }
    public subscript(int key: String) -> Int? { fields[key]?.number.map { Int($0) } }
    public subscript(entity key: String) -> EntityID? { self[string: key].map(EntityID.init(rawValue:)) }
}

/// Field names. They are part of the synced format, so never rename one.
public enum Field {
    public static let name = "name"
    public static let organisation = "organisation"
    public static let jobTitle = "jobTitle"
    public static let birthday = "birthday"
    /// The day someone died, written like a birthday.
    public static let deathday = "deathday"
    public static let address = "address"
    public static let howMet = "howMet"
    public static let metThrough = "metThrough"
    public static let intervalDays = "intervalDays"
    /// A ``SocialCircle``, or "none" once that was decided.
    public static let circle = "circle"
    /// Whether someone is there for work, once that was said.
    public static let isWork = "isWork"
    /// What to know about someone whatever happens next. Merges word by word.
    public static let goodToKnow = "goodToKnow"
    /// Counts for the death day too.
    public static let birthdayLeadDays = "birthdayLeadDays"
    public static let readsMessages = "readsMessages"
    public static let mergedInto = "mergedInto"
    /// Set for people, numbers and addresses that are or were in Apple Contacts.
    public static let fromContacts = "fromContacts"

    /// Set for people whose contact has, or had, a picture.
    static let hasPhoto = "hasPhoto"
    /// The picture that the app put on a contact (``SavedPhoto``).
    static let savedPhoto = "savedPhoto"
    /// The LinkedIn profile that the app put on a contact.
    static let savedProfile = "savedProfile"
    /// The picture that was chosen for someone here: what SyncKit calls its
    /// content. SyncKit sets it (`PeopleSync/attachNextPhoto()`), and an edit
    /// only takes it out or puts another device's in its place.
    public static let photo = blob + photoBlob
    /// SyncKit's fields start with this.
    static let blob = "blob."
    static let photoBlob = "photo"

    /// Set on the link of an old number or address, to the one that is used now.
    static let replacedBy = "replacedBy"

    public static let person = "person"
    public static let label = "label"
    public static let text = "text"
    public static let createdAt = "createdAt"
    public static let date = "date"
    public static let channel = "channel"
    public static let doneAt = "doneAt"
    public static let title = "title"
    public static let source = "source"
    public static let until = "until"
    /// Set on a dismissal that put off something which had come back from an
    /// earlier one: the day that one ended.
    static let cameBack = "cameBack"
    /// Set on a dismissal, to the reminder that was made with it.
    static let reminder = "reminder"
    public static let other = "other"
    public static let type = "type"
    public static let identity = "identity"
    /// Set once you said who is at an event, even if that is nobody.
    public static let settled = "settled"

    /// What Apple Contacts says, kept apart from what was typed in this app so
    /// the next import doesn't undo an edit.
    public static func contacts(_ field: String) -> String { "contacts." + field }
    /// What Apple Contacts said when it was changed here. Empty if that was
    /// nothing.
    static func replaced(_ field: String) -> String { contacts("replaced." + field) }
    /// What LinkedIn says, used where nothing else is known.
    public static func linkedIn(_ field: String) -> String { "linkedin." + field }
    public static func tag(_ name: String) -> String { "tag." + name }
    /// Whether someone is at an event. Each has their own field, so that two
    /// devices can add different people at the same time.
    static func guest(_ identity: Identity) -> String { "guest." + identity.key }
    /// Set on a note for someone else it is about. True if they were there too,
    /// and false if it only mentions them. Each has their own field, like a
    /// guest.
    static func also(_ person: EntityID) -> String { "also." + person.rawValue }
    static func person(ofAlso field: String) -> EntityID? { field.hasPrefix("also.") ? EntityID(rawValue: String(field.dropFirst(5))) : nil }
    static func identity(ofGuest field: String) -> Identity? { field.hasPrefix("guest.") ? Identity(key: String(field.dropFirst(6))) : nil }
    /// Set on a link for someone it was taken off, because it isn't theirs.
    static func isNot(_ person: EntityID) -> String { "not." + person.rawValue }
    static func person(ofIsNot field: String) -> EntityID? { field.hasPrefix("not.") ? EntityID(rawValue: String(field.dropFirst(4))) : nil }
    /// Set to when something was deleted, once you chose to keep it.
    static let keptAfter = "keptAfter"
    /// The text fields that merge word by word.
    static let mergesWords: Set<String> = [text, goodToKnow]
    /// The device whose imports the others get.
    static let importer = "importer"
    /// The entity's own name, where SyncKit has a hash of it.
    static let entity = "entity"
}
