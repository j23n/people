import Foundation

/// Something on a contact that was changed or taken out in this app.
public enum ContactEdit: Sendable, Hashable {
    /// Nothing in `from` means that the contact had none.
    case detail(Detail, from: String?, to: String?)
    case identity(Identity, to: Identity?)

    /// What a contact has one of. The names are those of the fields.
    public enum Detail: String, Sendable, CaseIterable { case name, organisation, jobTitle, address, birthday, deathday

        /// Where a contact has none, one of these is only added, which needs no
        /// note of what it replaces.
        static let additions: Set<Detail> = [.address, .birthday, .deathday]
    }

    /// Whether it leaves nothing in the old value's place.
    public var takesOut: Bool {
        switch self { case let .detail(_, _, new): new == nil; case let .identity(_, new): new == nil }
    }

    /// Whether a contact still has the old value. Nobody agreed to change any
    /// other one.
    public func applies(to contact: ImportedContact) -> Bool {
        switch self {
        case let .detail(detail, old, _): return detail.isSame(contact[detail], old)
        case let .identity(old, new):
            let there = contact.identities.map(\.identity)
            return there.contains(old) && !(new.map(there.contains) ?? false)
        }
    }

    /// Whether both end with the same value.
    func hasSameResult(as other: ContactEdit) -> Bool {
        switch (self, other) {
        case let (.detail(detail, _, new), .detail(other, _, otherNew)): detail == other && detail.isSame(new, otherNew)
        case let (.identity(_, new), .identity(_, otherNew)): new == otherNew
        default: false
        }
    }
}

extension ContactEdit.Detail {
    /// Two devices can write an address a little differently.
    public func isSame(_ a: String?, _ b: String?) -> Bool {
        switch self {
        case .name: Matching.isSame(a ?? "", b ?? "")
        case .address: Self.words(a) == Self.words(b)
        default: a ?? "" == b ?? ""
        }
    }

    private static func words(_ address: String?) -> [String] { (address ?? "").split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() } }
}

extension ImportedContact {
    public subscript(_ detail: ContactEdit.Detail) -> String? {
        get {
            switch detail {
            case .name: name.isEmpty ? nil : name
            case .organisation: organisation
            case .jobTitle: jobTitle
            case .address: address
            case .birthday: birthday?.text
            case .deathday: deathday?.text
            }
        }
        set {
            switch detail {
            case .name: name = newValue ?? ""
            case .organisation: organisation = newValue
            case .jobTitle: jobTitle = newValue
            case .address: address = newValue
            case .birthday: birthday = newValue.flatMap(Birthday.init)
            case .deathday: deathday = newValue.flatMap(Birthday.init)
            }
        }
    }
}

extension PeopleStore {
    /// Sets details that a contact has too, and notes what they replace there.
    /// An empty text takes one out. Returns what that changes on the contact.
    @discardableResult
    public func setDetails(_ values: [ContactEdit.Detail: String], of person: EntityID) throws -> [ContactEdit] {
        try change {
            let members = try (graph().person(person)?.members ?? [person]).compactMap(entities.record)
            var made: [ContactEdit] = []
            try entities.edit(person) { draft in
                for (detail, value) in values.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                    let field = detail.rawValue, new = value.isEmpty ? nil : value
                    let old = members.lazy.compactMap { $0[string: Field.contacts(field)] }.first
                    draft.set(field, value)
                    let isEdit = !detail.isSame(old, new) && !(old == nil && ContactEdit.Detail.additions.contains(detail))
                    draft.set(Field.replaced(field), isEdit ? old ?? "" : nil)
                    if isEdit { made.append(.detail(detail, from: old, to: new)) }
                }
            }
            return made
        }
    }
}
