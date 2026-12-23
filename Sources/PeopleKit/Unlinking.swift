import Foundation

/// What unlinking an account changed, so that it can be undone.
public struct Unlinked: Sendable {
    public let identity: Identity
    /// The fields it changed, as they were before.
    fileprivate var before: [EntityID: [String: FieldValue?]] = [:]
    /// Whether nobody was to be asked whose it is.
    fileprivate var wasIgnored = false
}

extension PeopleStore {
    /// Takes a number, an address or an account off the person it was linked to
    /// by mistake, and gives it to `other` if that is known. History belongs to
    /// the account, so it goes along and nothing is deleted. Without `other`,
    /// the review list asks whose it is.
    ///
    /// The link's record stays and says who it isn't. No import links it again
    /// then, and no name suggests the same person.
    @discardableResult
    public func unlink(_ identity: Identity, movingTo other: EntityID? = nil) throws -> Unlinked {
        let graph = try graph()
        var result = Unlinked(identity: identity)
        guard let person = graph.person(graph.owner(of: identity)), graph.resolve(other) != person.id else { return result }
        let new = graph.person(other)
        try change {
            func set(_ fields: [String: FieldValue?], on id: EntityID) throws {
                let known = try entities.record(id)?.fields ?? [:]
                result.before[id, default: [:]].merge(fields.keys.map { ($0, known[$0]) }) { first, _ in first }
                try entities.edit(id) { draft in for (field, value) in fields.sorted(by: { $0.key < $1.key }) { draft.set(field, to: value) } }
            }
            var link: [String: FieldValue?] = [Field.person: .string(new?.id.rawValue ?? "")]
            for member in person.members { link[Field.isNot(member)] = .some(.bool(true)) }
            for member in new?.members ?? [] { link[Field.isNot(member)] = .some(nil) }
            try set(link, on: identity.linkID)

            let ignored = EntityID(.dismissal, Self.ignored(identity))
            if new == nil, try entities.record(ignored) != nil {
                result.wasIgnored = true
                try entities.delete(ignored)
            }

            // LinkedIn said where they work. With two profiles it may have been
            // the other one, and then the next import says it again.
            guard identity.kind == .linkedin else { return }
            let fields = [Field.organisation, Field.jobTitle].map(Field.linkedIn)
            var job: [String: FieldValue?] = [:]
            for member in person.members {
                guard let record = try entities.record(member), fields.contains(where: { record.fields[$0] != nil }) else { continue }
                if job.isEmpty { for field in fields { job[field] = .some(record.fields[field]) } }
                try set(Dictionary(uniqueKeysWithValues: fields.map { ($0, nil) }), on: member)
            }
            if let new, !job.isEmpty, try !new.members.contains(where: { member in try fields.contains { try entities.record(member)?.fields[$0] != nil } }) {
                try set(job, on: new.id)
            }
        }
        return result
    }

    public func undo(_ unlinked: Unlinked) throws {
        try change {
            for (id, fields) in unlinked.before.sorted(by: { $0.key < $1.key }) where try entities.record(id) != nil {
                try entities.edit(id) { draft in for (field, value) in fields.sorted(by: { $0.key < $1.key }) { draft.set(field, to: value) } }
            }
            if unlinked.wasIgnored { try ignore(unlinked.identity) }
        }
    }
}
