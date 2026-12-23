#if canImport(Contacts)
import Contacts
import Foundation
import PeopleKit

/// Adds to the real Apple Contacts. This is the only code that changes them.
public struct AppleContactsAccess: ContactsAccess {
    public enum Permission: Sendable { case notAsked, allowed, denied }

    let region: String

    public init(region: String = Locale.current.region?.identifier ?? "DE") { self.region = region }

    /// Seeing only some contacts isn't enough: the others would look missing.
    public static var permission: Permission {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    /// Shows the system's own question the first time.
    public static func askForPermission() async { _ = try? await CNContactStore().requestAccess(for: .contacts) }

    /// Yields whenever something in Contacts changes, here or on another device.
    public static var changes: AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observer = Observer(NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: nil) { _ in continuation.yield() })
            continuation.onTermination = { _ in NotificationCenter.default.removeObserver(observer.token) }
        }
    }

    private struct Observer: @unchecked Sendable {
        let token: any NSObjectProtocol
        init(_ token: any NSObjectProtocol) { self.token = token }
    }

    public func entries() throws -> [AddressBookEntry] { try AppleContacts.entries(region: region) }

    public func copy() throws -> Data {
        try check()
        var contacts: [CNContact] = []
        try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: [CNContactVCardSerialization.descriptorForRequiredKeys()])) { contact, _ in contacts.append(contact) }
        return try CNContactVCardSerialization.data(with: contacts)
    }

    public func add(_ details: ContactDetails, photo: Data?, name: String, to contact: String?) throws -> SavedContact {
        try check()
        guard let contact else {
            let new = CNMutableContact()
            Self.setName(name, of: new)
            Self.add(details, photo, to: new)
            try save { $0.add(new, toContainerWithIdentifier: nil) }
            return SavedContact(contact: new.identifier, isNew: true, name: name, added: details)
        }
        // Contacts may have changed since the person looked at the list.
        let current = try mutable(contact)
        let missing = details.missing(from: [AppleContacts.convert(current, region: region)])
        if !missing.isEmpty {
            Self.add(missing, photo, to: current)
            try save { $0.update(current) }
        }
        return SavedContact(contact: contact, isNew: false, name: name, added: missing)
    }

    public func remove(_ saved: SavedContact) throws {
        try check()
        let current = try mutable(saved.contact), read = AppleContacts.convert(current, region: region)
        let address = saved.added.address.map(Self.oneLine)
        if saved.isNew {
            // Someone may have added to it, or Contacts may have linked it with
            // another one. Deleting it would take all of that along.
            guard Self.hasNothingElse(current, besides: saved.added), Matching.isSame(read.name, saved.name), Set(read.identities.map(\.identity)) == Set(saved.added.identities),
                  read.birthday == saved.added.birthday, read.address == address else { throw SaveProblem.changed }
            try save { $0.delete(current) }
            return
        }
        guard !saved.added.isEmpty else { return }
        let added = Set(saved.added.identities)
        current.phoneNumbers.removeAll { Identity($0.value.stringValue, region: region).map(added.contains) ?? false }
        current.emailAddresses.removeAll { Identity($0.value as String, region: region).map(added.contains) ?? false }
        if let birthday = saved.added.birthday, read.birthday == birthday { current.birthday = nil }
        if address != nil, read.address == address, current.postalAddresses.count == 1 { current.postalAddresses = [] }
        current.socialProfiles.removeAll { Reaching.linkedInProfile($0.value.urlString).map { added.contains(Identity(.linkedin, $0)) } ?? false }
        // Someone may have picked another one since.
        if let photo = saved.added.photo, Self.hasPhoto(photo, current) { current.imageData = nil }
        try save { $0.update(current) }
    }

    // MARK: Details

    private static func add(_ details: ContactDetails, _ photo: Data?, to contact: CNMutableContact) {
        for identity in details.identities {
            // The app doesn't know if a number is a mobile or an office.
            switch identity.kind {
            case .phone: contact.phoneNumbers.append(CNLabeledValue(label: CNLabelOther, value: CNPhoneNumber(stringValue: identity.formatted)))
            case .email: contact.emailAddresses.append(CNLabeledValue(label: CNLabelOther, value: identity.value as NSString))
            case .linkedin:
                let profile = CNSocialProfile(urlString: Reaching.linkedInURL(identity)?.absoluteString, username: identity.formatted, userIdentifier: nil, service: CNSocialProfileServiceLinkedIn)
                contact.socialProfiles.append(CNLabeledValue(label: nil, value: profile))
            default: break
            }
        }
        if details.photo != nil { contact.imageData = photo }
        if let birthday = details.birthday { contact.birthday = DateComponents(year: birthday.year, month: birthday.month, day: birthday.day) }
        if let address = details.address {
            // The app keeps an address as one text, and taking it apart could lose some of it.
            let postal = CNMutablePostalAddress()
            postal.street = oneLine(address)
            contact.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: postal)]
        }
    }

    private static func oneLine(_ address: String) -> String { address.replacingOccurrences(of: "\n", with: ", ") }

    /// Splits a name only when the parts give the same name again.
    private static func setName(_ name: String, of contact: CNMutableContact) {
        let formatter = PersonNameComponentsFormatter()
        formatter.style = .long
        guard let parts = formatter.personNameComponents(from: name), formatter.string(from: parts) == name else {
            contact.givenName = name
            return
        }
        contact.namePrefix = parts.namePrefix ?? ""
        contact.givenName = parts.givenName ?? ""
        contact.middleName = parts.middleName ?? ""
        contact.familyName = parts.familyName ?? ""
        contact.nameSuffix = parts.nameSuffix ?? ""
    }

    private static let otherKeys = [
        CNContactImageDataKey, CNContactInstantMessageAddressesKey, CNContactRelationsKey, CNContactDatesKey, CNContactDepartmentNameKey,
    ]

    private static func hasPhoto(_ photo: Photo, _ contact: CNContact) -> Bool { contact.imageData.flatMap(PreparedPhoto.init).map { photo.looksLike($0) } ?? false }

    /// Whether there is nothing the app wouldn't have written.
    private static func hasNothingElse(_ contact: CNContact, besides added: ContactDetails) -> Bool {
        (added.photo.map { hasPhoto($0, contact) } ?? !contact.imageDataAvailable) && contact.instantMessageAddresses.isEmpty && contact.contactRelations.isEmpty && contact.dates.isEmpty && contact.departmentName.isEmpty
            && contact.organizationName.isEmpty && contact.jobTitle.isEmpty && contact.socialProfiles.count == added.identities.count { $0.kind == .linkedin } && contact.urlAddresses.isEmpty && contact.postalAddresses.count <= 1
    }

    // MARK: Contacts

    private func check() throws {
        guard Self.permission == .allowed else { throw SaveProblem.notAllowed }
    }

    private func mutable(_ id: String) throws -> CNMutableContact {
        do {
            let contact = try CNContactStore().unifiedContact(withIdentifier: id, keysToFetch: AppleContacts.keys + Self.otherKeys.map { $0 as NSString as any CNKeyDescriptor })
            guard let copy = contact.mutableCopy() as? CNMutableContact else { throw SaveProblem.gone }
            return copy
        } catch { throw Self.problem(error) }
    }

    private func save(_ change: (CNSaveRequest) -> Void) throws {
        let request = CNSaveRequest()
        change(request)
        do { try CNContactStore().execute(request) } catch { throw Self.problem(error) }
    }

    /// Core Data's private code for a contact with a note, when the app has no
    /// permission to read notes.
    private static let refusedForNote = 134_092

    private static func problem(_ error: any Error) -> SaveProblem {
        if let problem = error as? SaveProblem { return problem }
        if let error = error as? CNError {
            if error.code == .recordDoesNotExist { return .gone }
            if error.code == .authorizationDenied { return .notAllowed }
        }
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSCocoaErrorDomain, current.code == refusedForNote { return .hasNote }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .refused(error.localizedDescription)
    }
}
#endif
