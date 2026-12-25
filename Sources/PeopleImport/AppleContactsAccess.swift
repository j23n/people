#if canImport(Contacts)
import Contacts
import Foundation
import PeopleKit

/// Changes the real Apple Contacts. This is the only code that does.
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
        var originals: [ContactEdit: [SavedContact.Original]] = [:]
        if !missing.isEmpty {
            Self.add(missing, photo, to: current)
            for edit in missing.edits { originals[edit] = make(edit, on: current) }
            try save { $0.update(current) }
        }
        return SavedContact(contact: contact, isNew: false, name: name, added: missing, originals: originals)
    }

    public func undo(_ saved: SavedContact) throws {
        try check()
        let current = try mutable(saved.contact), read = AppleContacts.convert(current, region: region)
        let address = saved.added.address.map(Self.oneLine)
        if saved.isNew {
            // Someone may have added to it, or Contacts may have linked it with
            // another one. Deleting it would take all of that along.
            guard Self.hasNothingElse(current, besides: saved.added), Matching.isSame(read.name, saved.name), Set(read.identities.map(\.identity)) == Set(saved.added.identities),
                  read.birthday == saved.added.birthday, read.deathday == saved.added.deathday, read.address == address else { throw SaveProblem.changed }
            try save { $0.delete(current) }
            return
        }
        guard !saved.added.isEmpty else { return }
        let added = Set(saved.added.identities)
        current.phoneNumbers.removeAll { Identity($0.value.stringValue, region: region).map(added.contains) ?? false }
        current.emailAddresses.removeAll { Identity($0.value as String, region: region).map(added.contains) ?? false }
        if let birthday = saved.added.birthday, read.birthday == birthday { current.birthday = nil }
        if let deathday = saved.added.deathday, read.deathday == deathday { Self.setDeathday(nil, of: current) }
        for edit in saved.added.edits.reversed() { undo(edit, saved.originals[edit] ?? [], on: current) }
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
        if let birthday = details.birthday { contact.birthday = date(birthday) }
        if let deathday = details.deathday { setDeathday(deathday, of: contact) }
        if let address = details.address {
            // The app keeps an address as one text, and taking it apart could lose some of it.
            let postal = CNMutablePostalAddress()
            postal.street = oneLine(address)
            contact.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: postal)]
        }
    }

    // MARK: Edits

    private func make(_ edit: ContactEdit, on contact: CNMutableContact) -> [SavedContact.Original] {
        switch edit {
        case let .identity(old, new):
            if old.kind == .phone {
                let found = contact.phoneNumbers.filter(isSame(old)), place = contact.phoneNumbers.firstIndex(where: isSame(old)) ?? 0
                contact.phoneNumbers = Self.swap(contact.phoneNumbers, isSame(old), with: new.map { [CNLabeledValue(label: found.first?.label, value: CNPhoneNumber(stringValue: $0.formatted))] } ?? [])
                return found.map { .init(label: $0.label, ["value": $0.value.stringValue], place: place) }
            }
            let found = contact.emailAddresses.filter(isSame(old)), place = contact.emailAddresses.firstIndex(where: isSame(old)) ?? 0
            contact.emailAddresses = Self.swap(contact.emailAddresses, isSame(old), with: new.map { [CNLabeledValue(label: found.first?.label, value: $0.value as NSString)] } ?? [])
            return found.map { .init(label: $0.label, ["value": $0.value as String], place: place) }
        case let .detail(.name, _, new):
            let old = SavedContact.Original([
                CNContactNamePrefixKey: contact.namePrefix, CNContactGivenNameKey: contact.givenName, CNContactMiddleNameKey: contact.middleName,
                CNContactFamilyNameKey: contact.familyName, CNContactNameSuffixKey: contact.nameSuffix,
            ])
            Self.setName(new ?? "", of: contact)
            return [old]
        case let .detail(.address, _, new):
            // The app shows the first one, so the others stay.
            guard let first = contact.postalAddresses.first else { return [] }
            contact.postalAddresses[0...0] = new.map { [CNLabeledValue(label: first.label, value: Self.address($0, insteadOf: first.value))] } ?? []
            return [.init(label: first.label, Self.parts(of: first.value))]
        case let .detail(.deathday, _, new):
            let place = contact.dates.firstIndex(where: Self.isDeath) ?? 0, label = contact.dates.first(where: Self.isDeath)?.label
            Self.setDeathday(new.flatMap(Birthday.init), of: contact)
            return [.init(label: label, place: place)]
        case let .detail(detail, _, new):
            Self.set(detail, new, of: contact)
            return []
        }
    }

    /// Someone may have changed it again since. Then it stays.
    private func undo(_ edit: ContactEdit, _ originals: [SavedContact.Original], on contact: CNMutableContact) {
        switch edit {
        case let .identity(old, new):
            let place = originals.first?.place ?? 0
            if old.kind == .phone {
                let before = originals.map { CNLabeledValue(label: $0.label, value: CNPhoneNumber(stringValue: $0.parts["value"] ?? old.formatted)) }
                guard !contact.phoneNumbers.contains(where: isSame(old)) else { return }
                if let new { contact.phoneNumbers = Self.swap(contact.phoneNumbers, isSame(new), with: before) } else { contact.phoneNumbers.insert(contentsOf: before, at: min(place, contact.phoneNumbers.count)) }
            } else {
                let before = originals.map { CNLabeledValue(label: $0.label, value: ($0.parts["value"] ?? old.value) as NSString) }
                guard !contact.emailAddresses.contains(where: isSame(old)) else { return }
                if let new { contact.emailAddresses = Self.swap(contact.emailAddresses, isSame(new), with: before) } else { contact.emailAddresses.insert(contentsOf: before, at: min(place, contact.emailAddresses.count)) }
            }
        case .detail(.address, _, nil):
            // Contacts may have another one, which the app reads now.
            guard let original = originals.first else { return }
            let before = Self.address(original.parts)
            if contact.postalAddresses.contains(where: { Self.read($0.value) == Self.read(before) }) { return }
            contact.postalAddresses.insert(CNLabeledValue(label: original.label, value: before), at: 0)
        case let .detail(detail, old, new):
            guard detail.isSame(AppleContacts.convert(contact, region: region)[detail], new) else { return }
            switch detail {
            case .name:
                guard let parts = originals.first?.parts else { return }
                contact.namePrefix = parts[CNContactNamePrefixKey] ?? ""
                contact.givenName = parts[CNContactGivenNameKey] ?? ""
                contact.middleName = parts[CNContactMiddleNameKey] ?? ""
                contact.familyName = parts[CNContactFamilyNameKey] ?? ""
                contact.nameSuffix = parts[CNContactNameSuffixKey] ?? ""
            case .address:
                guard let original = originals.first else { return }
                contact.postalAddresses[0] = CNLabeledValue(label: original.label, value: Self.address(original.parts))
            case .deathday: Self.setDeathday(old.flatMap(Birthday.init), of: contact, label: originals.first?.label, at: originals.first?.place)
            default: Self.set(detail, old, of: contact)
            }
        }
    }

    private static func set(_ detail: ContactEdit.Detail, _ value: String?, of contact: CNMutableContact) {
        switch detail {
        case .organisation: contact.organizationName = value ?? ""
        case .jobTitle: contact.jobTitle = value ?? ""
        case .birthday: contact.birthday = value.flatMap(Birthday.init).map(date)
        case .name, .address, .deathday: break
        }
    }

    private static func date(_ day: Birthday) -> DateComponents { DateComponents(year: day.year, month: day.month, day: day.day) }
    private static func isDeath(_ date: CNLabeledValue<NSDateComponents>) -> Bool { ImportedContact.isDeath(label: date.label) }

    /// Changes the date that says when someone died, and leaves the others. It
    /// keeps its label, and a new one gets `label` or the app's own.
    private static func setDeathday(_ day: Birthday?, of contact: CNMutableContact, label: String? = nil, at place: Int? = nil) {
        let old = contact.dates.firstIndex(where: isDeath), label = old.flatMap { contact.dates[$0].label } ?? label ?? ImportedContact.deathLabel
        let new = day.map { CNLabeledValue(label: label, value: date($0) as NSDateComponents) }
        if let old { contact.dates.replaceSubrange(old...old, with: new.map { [$0] } ?? []) } else if let new { contact.dates.insert(new, at: min(place ?? .max, contact.dates.count)) }
    }

    private func isSame(_ identity: Identity) -> (CNLabeledValue<CNPhoneNumber>) -> Bool { { Identity($0.value.stringValue, region: region) == identity } }
    private func isSame(_ identity: Identity) -> (CNLabeledValue<NSString>) -> Bool { { Identity($0.value as String, region: region) == identity } }

    /// Puts something in the place of the first match, and drops the others.
    private static func swap<Value>(_ list: [Value], _ isOld: (Value) -> Bool, with new: [Value]) -> [Value] {
        guard let place = list.firstIndex(where: isOld) else { return list }
        var result = list.filter { !isOld($0) }
        result.insert(contentsOf: new, at: place)
        return result
    }

    // MARK: Addresses

    /// The app keeps an address as one text. Its parts are used only when they
    /// give the same text again. Otherwise all of it goes into the street.
    private static func address(_ text: String, insteadOf old: CNPostalAddress) -> CNPostalAddress {
        let text = oneLine(text), before = read(old), street = oneLine(old.street)
        // Another street in the same town.
        if before.hasPrefix(street), let same = old.mutableCopy() as? CNMutablePostalAddress {
            let town = before.dropFirst(street.count)
            if text.hasSuffix(town) {
                same.street = String(text.dropLast(town.count))
                if read(same) == text { return same }
            }
        }
        let new = CNMutablePostalAddress(), whole = NSRange(text.startIndex..., in: text)
        let found = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue).firstMatch(in: text, range: whole)
        if let found, found.range == whole, let parts = found.addressComponents {
            new.street = parts[.street] ?? ""
            new.city = parts[.city] ?? ""
            new.state = parts[.state] ?? ""
            new.postalCode = parts[.zip] ?? ""
            new.country = parts[.country] ?? ""
            // It says in which order to write the parts.
            if new.country == old.country { new.isoCountryCode = old.isoCountryCode }
            if read(new) == text { return new }
        }
        let plain = CNMutablePostalAddress()
        plain.street = text
        return plain
    }

    private static func read(_ address: CNPostalAddress) -> String { oneLine(CNPostalAddressFormatter.string(from: address, style: .mailingAddress)) }

    private static func parts(of address: CNPostalAddress) -> [String: String] {
        [
            CNPostalAddressStreetKey: address.street, CNPostalAddressSubLocalityKey: address.subLocality, CNPostalAddressCityKey: address.city,
            CNPostalAddressSubAdministrativeAreaKey: address.subAdministrativeArea, CNPostalAddressStateKey: address.state, CNPostalAddressPostalCodeKey: address.postalCode,
            CNPostalAddressCountryKey: address.country, CNPostalAddressISOCountryCodeKey: address.isoCountryCode,
        ]
    }

    private static func address(_ parts: [String: String]) -> CNPostalAddress {
        let address = CNMutablePostalAddress()
        address.street = parts[CNPostalAddressStreetKey] ?? ""
        address.subLocality = parts[CNPostalAddressSubLocalityKey] ?? ""
        address.city = parts[CNPostalAddressCityKey] ?? ""
        address.subAdministrativeArea = parts[CNPostalAddressSubAdministrativeAreaKey] ?? ""
        address.state = parts[CNPostalAddressStateKey] ?? ""
        address.postalCode = parts[CNPostalAddressPostalCodeKey] ?? ""
        address.country = parts[CNPostalAddressCountryKey] ?? ""
        address.isoCountryCode = parts[CNPostalAddressISOCountryCodeKey] ?? ""
        return address
    }

    private static func oneLine(_ address: String) -> String { address.replacingOccurrences(of: "\n", with: ", ") }

    /// Splits a name only when the parts give the same name again.
    private static func setName(_ name: String, of contact: CNMutableContact) {
        let formatter = PersonNameComponentsFormatter()
        formatter.style = .long
        let parts = formatter.personNameComponents(from: name).flatMap { formatter.string(from: $0) == name ? $0 : nil }
        contact.namePrefix = parts?.namePrefix ?? ""
        contact.givenName = parts.map { $0.givenName ?? "" } ?? name
        contact.middleName = parts?.middleName ?? ""
        contact.familyName = parts?.familyName ?? ""
        contact.nameSuffix = parts?.nameSuffix ?? ""
    }

    private static let otherKeys = [
        CNContactImageDataKey, CNContactInstantMessageAddressesKey, CNContactRelationsKey, CNContactDepartmentNameKey,
    ]

    private static func hasPhoto(_ photo: Photo, _ contact: CNContact) -> Bool { contact.imageData.flatMap(PreparedPhoto.init).map { photo.looksLike($0) } ?? false }

    /// Whether there is nothing the app wouldn't have written.
    private static func hasNothingElse(_ contact: CNContact, besides added: ContactDetails) -> Bool {
        (added.photo.map { hasPhoto($0, contact) } ?? !contact.imageDataAvailable) && contact.instantMessageAddresses.isEmpty && contact.contactRelations.isEmpty && contact.dates.count == (added.deathday == nil ? 0 : 1) && contact.departmentName.isEmpty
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
