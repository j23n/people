import Foundation

/// Takes everything out of the app, so that leaving is always possible.
public enum Export {
    public static func vCards(from store: PeopleStore) throws -> String {
        let graph = try store.graph()
        return try graph.people.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }.map { person in
            var lines = ["BEGIN:VCARD", "VERSION:3.0", "FN:\(escape(person.name))"]
            let words = person.name.split(separator: " ")
            lines.append("N:\(escape(words.dropFirst().joined(separator: " ")));\(escape(words.first.map(String.init) ?? ""));;;")
            if let organisation = person.organisation { lines.append("ORG:\(escape(organisation))") }
            if let title = person.jobTitle { lines.append("TITLE:\(escape(title))") }
            for identity in person.current {
                switch identity.kind {
                case .phone: lines.append("TEL:\(identity.value)")
                case .email: lines.append("EMAIL:\(escape(identity.value))")
                case .linkedin: lines.append("URL:https://www.linkedin.com/in/\(identity.value)/")
                default: break
                }
            }
            if let birthday = person.birthday { lines.append("BDAY:\(birthday.text)") }
            // The way Apple Contacts writes a date with a label of its own.
            if let day = person.deathday {
                let noYear = 1604, date = Birthday(year: day.year ?? noYear, month: day.month, day: day.day).text
                lines += ["item1.X-ABDATE\(day.year == nil ? ";X-APPLE-OMIT-YEAR=\(noYear)" : ""):\(date)", "item1.X-ABLabel:\(ImportedContact.deathLabel)"]
            }
            if let address = person.address { lines.append("ADR:;;\(escape(address));;;;") }
            // One that was chosen here is nowhere else.
            if let photo = person.photo, photo.source == .picked, let data = try store.photos.data(photo) { lines.append("PHOTO;ENCODING=b;TYPE=JPEG:\(data.base64EncodedString())") }
            if !person.tags.isEmpty { lines.append("CATEGORIES:\(person.tags.map(escape).joined(separator: ","))") }
            let notes = [person.goodToKnow].compactMap { $0 } + (graph.notes[person.id] ?? []).sorted { $0.date < $1.date }.map(\.text)
            if !notes.isEmpty { lines.append("NOTE:\(escape(notes.joined(separator: "\n")))") }
            return (lines + ["END:VCARD"]).map(fold).joined(separator: "\r\n") + "\r\n"
        }.joined()
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
    }

    /// Lines may hold 75 bytes. Longer ones continue after a space.
    private static func fold(_ line: String) -> String {
        var result = "", width = 0
        for character in line {
            let size = String(character).utf8.count
            if width + size > 74 {
                result += "\r\n "
                width = 1
            }
            result.append(character)
            width += size
        }
        return result
    }

    private struct Document: Encodable {
        struct Person: Encodable {
            var id: String, name: String, organisation: String?, jobTitle: String?, address: String?, birthday: String?, deathday: String?, howMet: String?
            var tags: [String], keepInTouchDays: Int?, circle: String?, goodToKnow: String?, identities: [String], notes: [Note], reminders: [Reminder]
        }
        struct Note: Encodable {
            var date: Date, text: String, channel: String?
            /// The ids of everyone else it is about.
            var others: [String]?
        }
        struct Reminder: Encodable { var date: Date, title: String, doneAt: Date? }
        struct Item: Encodable {
            var id: String, channel: String, direction: String, date: Date, participants: [String], group: String?, title: String?, text: String?, seconds: Double?
            /// The ids of those who were at an event.
            var people: [String]?
        }
        var people: [Person]
        var history: [Item]
    }

    public static func json(from store: PeopleStore) throws -> Data {
        let graph = try store.graph()
        let people = graph.people.values.sorted { $0.id < $1.id }.map { person in
            Document.Person(
                id: person.id.name, name: person.name, organisation: person.organisation, jobTitle: person.jobTitle, address: person.address,
                birthday: person.birthday?.text, deathday: person.deathday?.text, howMet: person.howMet, tags: person.tags, keepInTouchDays: person.intervalDays, circle: person.circle?.rawValue, goodToKnow: person.goodToKnow, identities: person.identities.map(\.key),
                notes: (graph.notes[person.id] ?? []).sorted { $0.date < $1.date }.map { .init(date: $0.date, text: $0.text, channel: $0.channel?.rawValue, others: $0.others.isEmpty ? nil : $0.people.filter { $0 != person.id }.map(\.name)) },
                reminders: (graph.reminders[person.id] ?? []).sorted { $0.date < $1.date }.map { .init(date: $0.date, title: $0.title, doneAt: $0.doneAt) }
            )
        }
        var history: [Document.Item] = []
        try store.history.forEach {
            history.append(.init(id: $0.id, channel: $0.channel.rawValue, direction: $0.direction.rawValue, date: $0.date, participants: $0.participants.map(\.key),
                                 group: $0.group, title: $0.title, text: $0.text, seconds: $0.duration,
                                 people: $0.channel == .meeting ? graph.people(at: $0).map(\.name) : nil))
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Document(people: people, history: history))
    }
}
