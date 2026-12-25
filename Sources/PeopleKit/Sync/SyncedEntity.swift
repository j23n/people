import Automerge
import Crypto
import Foundation
import SyncKit

/// An entity as SyncKit has it.
struct SyncedEntity: Sendable {
    struct Content: Sendable {
        var record: EntityRecord
        /// Which edits it has.
        var heads: Data
        /// The device that made the latest one.
        var lastEditor: String?
    }

    let id: SyncKit.EntityID
    /// Nil once it was deleted.
    var content: Content?
}

extension EntityID {
    /// The entity's name in SyncKit, which allows few characters and only so
    /// many. One with a random name keeps it. Any other, such as the link of a
    /// phone number, gets a hash, and its document holds the real one
    /// (``Field/entity``).
    var synced: SyncKit.EntityID {
        if let same = SyncKit.EntityID(rawValue), same.isRandom { return same }
        let kind = kind?.rawValue ?? "other"
        let hash = Data(SHA256.hash(data: Data(rawValue.utf8)).prefix(16)).hex
        guard let id = SyncKit.EntityID(kind: kind, name: "k/" + hash) else { preconditionFailure("every kind is a plain word") }
        return id
    }
}

/// Turns documents into records and edits into changes.
enum EntityDocument {
    /// Makes an edit in the document. Making it a second time changes nothing.
    static func apply(_ steps: [EntityEdit.Step], to document: Document, of id: EntityID) throws {
        if !id.synced.isRandom, try value(of: Field.entity, in: document)?.string != id.rawValue {
            try document.put(obj: .ROOT, key: Field.entity, value: .String(id.rawValue))
        }
        for step in steps {
            switch step {
            case let .set(key, value):
                let current = try document.getAll(obj: .ROOT, key: key)
                guard let value else {
                    if !current.isEmpty { try document.delete(obj: .ROOT, key: key) }
                    continue
                }
                if current.count == 1, let only = current.first, fieldValue(only, in: document) == value { continue }
                switch value {
                case let .string(string): try document.put(obj: .ROOT, key: key, value: .String(string))
                case let .number(number): try document.put(obj: .ROOT, key: key, value: .F64(number))
                case let .bool(bool): try document.put(obj: .ROOT, key: key, value: .Boolean(bool))
                }
            case let .text(key, was, now):
                guard case let .Object(object, .Text) = try document.get(obj: .ROOT, key: key) else {
                    let object = try document.putObject(obj: .ROOT, key: key, ty: .Text)
                    try document.spliceText(obj: object, start: 0, delete: 0, value: now)
                    continue
                }
                let current = try document.text(obj: object)
                if current == was { try document.updateText(obj: object, value: now) }
                // Another device's edit came in between.
                else if current != now { try document.updateText(obj: object, value: merge(now, into: current, from: was)) }
            }
        }
    }

    /// Makes the change from `was` to `now` in `current`: takes out the words it
    /// took out, and puts in the ones it put in, where that is now.
    static func merge(_ now: String, into current: String, from was: String) -> String {
        let old = words(was), new = words(now)
        var text = words(current), start = 0, end = 0
        let shorter = min(old.count, new.count)
        while start < shorter, old[start] == new[start] { start += 1 }
        while end < shorter - start, old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
        let removed = old[start..<(old.count - end)], added = new[start..<(new.count - end)]
        // Counted from the start and from the end, one of which the other
        // edit may have moved.
        let fromStart = start, fromEnd = text.count - old.count + start
        func distance(_ place: Int) -> Int { min(abs(place - fromStart), abs(place - fromEnd)) }
        if removed.isEmpty {
            let isSameBefore = text.starts(with: old[..<start])
            text.insert(contentsOf: added, at: isSameBefore ? start : max(0, min(text.count, fromEnd)))
            return text.joined()
        }
        let places = text.count < removed.count ? [] : (0...(text.count - removed.count)).filter { text[$0...].starts(with: removed) }
        guard let place = places.min(by: { distance($0) < distance($1) }) else { return current + added.joined() }
        text.replaceSubrange(place..<(place + removed.count), with: added)
        return text.joined()
    }

    /// Words, and what is between them.
    private static func words(_ text: String) -> [Substring] {
        var result: [Substring] = [], rest = text[...]
        while let first = rest.first {
            let isWord = first.isLetter || first.isNumber
            let word = isWord ? rest.prefix { $0.isLetter || $0.isNumber } : rest.prefix(1)
            result.append(word)
            rest = rest.dropFirst(word.count)
        }
        return result
    }

    static func content(of id: SyncKit.EntityID, in document: Document, revival: Revival?) throws -> SyncedEntity.Content? {
        let name = id.isRandom ? id.description : try value(of: Field.entity, in: document)?.string
        guard let name, EntityID(rawValue: name).synced == id else { return nil }
        var record = EntityRecord(id: EntityID(rawValue: name), fields: [:], conflicts: [:], dispute: nil)
        for key in document.keys(obj: .ROOT) where key != Field.entity {
            guard let shown = try value(of: key, in: document) else { continue }
            record.fields[key] = shown
            let others = try Set(document.getAll(obj: .ROOT, key: key).compactMap { fieldValue($0, in: document) })
            guard others.count > 1 else { continue }
            record.conflicts[key] = try others.map { try version(of: key, value: $0, in: document) }.sorted {
                ($0.value == shown ? 0 : 1, $1.changedAt, $0.device) < ($1.value == shown ? 0 : 1, $0.changedAt, $1.device)
            }
        }
        if id.isRandom, let revival, record[date: Field.keptAfter].map({ $0 < revival.deletedAt }) ?? true {
            record.dispute = DeletionDispute(deletedOn: revival.deletedOn, deletedAt: revival.deletedAt, editedOn: revival.editedOn, editedAt: revival.editedAt)
        }
        let last = document.heads().compactMap { document.change(hash: $0) }.max { ($0.timestamp, $0.actorId.description) < ($1.timestamp, $1.actorId.description) }
        return .init(record: record, heads: document.heads().raw(), lastEditor: last.flatMap { SyncKit.SyncEngine.writer(of: $0.actorId) })
    }

    /// Finds which device gave a field this value, and when. If several did,
    /// it's the last one. The history has them in another order on every device.
    private static func version(of key: String, value: FieldValue, in document: Document) throws -> FieldVersion {
        var last: (at: Date, actor: String, device: String)?
        for hash in document.getHistory() {
            guard let change = document.change(hash: hash),
                  try fieldValue(document.getAt(obj: .ROOT, key: key, heads: [hash]), in: document) == value else { continue }
            let isEarlier = try change.deps.contains {
                try document.getAllAt(obj: .ROOT, key: key, heads: [$0]).contains { fieldValue($0, in: document) == value }
            }
            let actor = change.actorId.description
            if isEarlier || last.map({ (change.timestamp, actor) <= ($0.at, $0.actor) }) ?? false { continue }
            last = (change.timestamp, actor, SyncKit.SyncEngine.writer(of: change.actorId) ?? "")
        }
        return FieldVersion(value: value, device: last?.device ?? "", changedAt: last?.at ?? .distantPast)
    }

    private static func value(of key: String, in document: Document) throws -> FieldValue? {
        try document.get(obj: .ROOT, key: key).flatMap { fieldValue($0, in: document) }
    }

    private static func fieldValue(_ value: Value?, in document: Document) -> FieldValue? {
        switch value {
        case let .Scalar(.String(string)): .string(string)
        case let .Scalar(.F64(number)): .number(number)
        case let .Scalar(.Boolean(bool)): .bool(bool)
        case let .Object(object, .Text): (try? document.text(obj: object)).map(FieldValue.string)
        default: nil
        }
    }
}
