#if canImport(Contacts) && canImport(EventKit)
import Contacts
import EventKit
import Foundation
import PeopleKit

extension Importer {
    /// Reads this Mac's own contacts, messages, calls and calendar.
    public init(store: PeopleStore, region: String = Locale.current.region?.identifier ?? "DE") {
        self.init(store: store, region: region, messagesPath: MessagesReader.defaultPath, callsPath: CallsReader.defaultPath,
                  contacts: { try AppleContacts.read(region: region, photos: store.usesPhotos) }, meetings: { try AppleCalendar.read(from: $0, to: $1) })
    }

    /// Shows macOS's own questions for contacts and calendar access. Full Disk
    /// Access can't be asked for, only granted in System Settings.
    public static func requestAccess() async {
        _ = try? await CNContactStore().requestAccess(for: .contacts)
        _ = try? await EKEventStore().requestFullAccessToEvents()
    }

    public static var canReadMessages: Bool {
        guard let file = FileHandle(forReadingAtPath: MessagesReader.defaultPath) else { return false }
        try? file.close()
        return true
    }
}

public enum AppleContacts {
    /// What the app reads. The notes field needs Apple's permission, and asking
    /// for it without that makes the whole request fail.
    static var keys: [any CNKeyDescriptor] {
        [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactOrganizationNameKey as NSString, CNContactJobTitleKey as NSString,
            CNContactPhoneNumbersKey as NSString, CNContactEmailAddressesKey as NSString, CNContactBirthdayKey as NSString,
            CNContactDatesKey as NSString, CNContactPostalAddressesKey as NSString, CNContactSocialProfilesKey as NSString, CNContactUrlAddressesKey as NSString,
            CNContactImageDataAvailableKey as NSString,
        ]
    }

    public static func read(region: String, photos: Bool = false) throws -> [ImportedContact] { try entries(region: region, photos: photos).map(\.contact) }

    static func entries(region: String, photos: Bool = false) throws -> [AddressBookEntry] {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { throw ImportProblem.notAllowed }
        var result: [AddressBookEntry] = []
        try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys + (photos ? [CNContactThumbnailImageDataKey as NSString] : []))) { contact, _ in
            var found = convert(contact, region: region)
            if photos { found.photo = contact.thumbnailImageData }
            result.append(AddressBookEntry(id: contact.identifier, contact: found))
        }
        return result
    }

    static func convert(_ contact: CNContact, region: String) -> ImportedContact {
        func label(_ raw: String?) -> String? { raw.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } }
        func day(_ date: DateComponents) -> Birthday? {
            guard let month = date.month, let day = date.day else { return nil }
            // Contacts without a year carry a placeholder such as 1604.
            return Birthday(year: date.year.flatMap { $0 > 1800 ? $0 : nil }, month: month, day: day)
        }
        func filled(_ text: String) -> String? { text.isEmpty ? nil : text }
        var identities: [(identity: Identity, label: String?)] = []
        for phone in contact.phoneNumbers {
            if let identity = Identity(phone.value.stringValue, region: region) { identities.append((identity, label(phone.label))) }
        }
        for email in contact.emailAddresses {
            if let identity = Identity(email.value as String, region: region) { identities.append((identity, label(email.label))) }
        }
        let links = contact.socialProfiles.map(\.value.urlString) + contact.urlAddresses.map { $0.value as String }
        if let profile = links.lazy.compactMap(Reaching.linkedInProfile).first { identities.append((Identity(.linkedin, profile), nil)) }
        return ImportedContact(
            name: CNContactFormatter.string(from: contact, style: .fullName) ?? "", organisation: filled(contact.organizationName),
            jobTitle: filled(contact.jobTitle),
            birthday: contact.birthday.flatMap(day), deathday: contact.dates.first { ImportedContact.isDeath(label: $0.label) }.flatMap { day($0.value as DateComponents) },
            address: contact.postalAddresses.first.map {
                CNPostalAddressFormatter.string(from: $0.value, style: .mailingAddress).replacingOccurrences(of: "\n", with: ", ")
            }.flatMap(filled),
            identities: identities, hasPhoto: contact.imageDataAvailable
        )
    }
}

enum AppleCalendar {
    /// More people than this makes it an event, not contact with each of them.
    static let largeMeeting = 6

    static func read(from start: Date, to end: Date) throws -> ImportedMeetings {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw ImportProblem.notAllowed }
        let store = EKEventStore()
        var result = ImportedMeetings(items: [], names: [:])
        // EventKit looks at no more than four years at once.
        var from = start
        while from < end {
            let to = min(Calendar.current.date(byAdding: .year, value: 1, to: from) ?? end, end)
            for event in store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil)) {
                // The app has birthdays already, and subscribed calendars hold
                // holidays and the like.
                guard event.startDate >= start, event.status != .canceled, ![.birthday, .subscription].contains(event.calendar.type) else { continue }
                let attendees = event.attendees ?? []
                guard !attendees.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) else { continue }
                let others = attendees.filter { !$0.isCurrentUser && $0.participantType != .room && $0.participantType != .resource }
                let people = others.compactMap { person -> (Identity, String?)? in
                    guard person.url.scheme?.lowercased() == "mailto", let identity = Identity(person.url.absoluteString.removingPercentEncoding ?? "", region: "DE") else { return nil }
                    return (identity, person.name)
                }
                for case let (identity, name?) in people { result.names[identity] = name }
                let identifier = event.calendarItemExternalIdentifier ?? event.eventIdentifier ?? ""
                let id = StableID.make("calendar", identifier, String(Int(event.occurrenceDate.timeIntervalSince1970)))
                result.items.append(HistoryItem(
                    id: id, channel: .meeting, direction: .none, date: event.startDate, participants: people.map(\.0),
                    group: people.count > largeMeeting ? "event:\(id)" : nil, title: event.title,
                    text: event.location.flatMap { $0.isEmpty ? nil : $0.replacingOccurrences(of: "\n", with: ", ") },
                    duration: event.isAllDay ? nil : event.endDate.timeIntervalSince(event.startDate),
                    series: identifier.isEmpty ? nil : StableID.make("calendar", identifier), recurrence: recurrence(of: event)
                ))
            }
            from = to
        }
        return result
    }

    private static func recurrence(of event: EKEvent) -> Recurrence? {
        guard event.hasRecurrenceRules || event.isDetached else { return nil }
        guard let rule = event.recurrenceRules?.first, rule.interval == 1 else { return .other }
        return switch rule.frequency {
        case .daily: .daily
        case .weekly: (rule.daysOfTheWeek?.count ?? 1) > 1 ? .weekly : .weekday
        case .monthly: .monthly
        case .yearly: .yearly
        @unknown default: .other
        }
    }
}
#endif
