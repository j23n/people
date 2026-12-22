import Foundation

/// What a network such as LinkedIn says about someone.
public struct ImportedProfile: Sendable, Equatable {
    public var identity: Identity
    public var email: Identity?
    public var organisation: String?
    public var jobTitle: String?

    public init(identity: Identity, email: Identity? = nil, organisation: String? = nil, jobTitle: String? = nil) {
        (self.identity, self.email, self.organisation, self.jobTitle) = (identity, email, organisation, jobTitle)
    }
}

extension PeopleStore {
    /// Adds where people work, for everyone whose profile is known. A profile
    /// belongs to whoever has its email address. It never adds a person.
    public func importProfiles(_ profiles: [ImportedProfile]) throws {
        let graph = try graph()
        var links: [(Identity, EntityID)] = [], jobs: [(EntityID, ImportedProfile)] = []
        var hasJob: Set<EntityID> = []
        for profile in profiles {
            var owner = graph.owner(of: profile.identity)
            // Once it was linked, or unlinked by hand, leave it.
            if owner == nil, let person = profile.email.flatMap(graph.owner), try entities.record(profile.identity.linkID) == nil {
                links.append((profile.identity, person))
                owner = person
            }
            guard let owner, profile.organisation != nil || profile.jobTitle != nil, hasJob.insert(owner).inserted, let record = try entities.record(owner),
                  record[string: Field.linkedIn(Field.organisation)] != profile.organisation || record[string: Field.linkedIn(Field.jobTitle)] != profile.jobTitle else { continue }
            jobs.append((owner, profile))
        }
        guard !links.isEmpty || !jobs.isEmpty else { return }
        try change {
            for (identity, person) in links { try entities.edit(identity.linkID) { try $0.set(Field.person, person) } }
            for (person, profile) in jobs { try setJob(of: person, profile.organisation, profile.jobTitle) }
        }
    }

    /// Takes back what `importProfiles` said about where people work.
    public func forgetProfiles() throws {
        try change {
            for person in try entities.records(.person) where [Field.organisation, Field.jobTitle].contains(where: { person.fields[Field.linkedIn($0)] != nil }) {
                try setJob(of: person.id, nil, nil)
            }
        }
    }

    private func setJob(of person: EntityID, _ organisation: String?, _ jobTitle: String?) throws {
        try entities.edit(person) {
            try $0.set(Field.linkedIn(Field.organisation), organisation)
            try $0.set(Field.linkedIn(Field.jobTitle), jobTitle)
        }
    }
}
