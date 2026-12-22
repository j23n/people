#if os(macOS)
import AppKit
import PeopleKit
import UniformTypeIdentifiers

/// Hands an event to Calendar, which asks where to put it.
enum CalendarFile {
    static func open(title: String, date: Date) {
        let start = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        let stamp = Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted)
        let name = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
        let lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//People//EN", "BEGIN:VEVENT", "UID:\(UUID().uuidString)", "DTSTAMP:\(Date().formatted(stamp))",
            "DTSTART:\(start.formatted(stamp))", "DTEND:\(start.addingTimeInterval(3600).formatted(stamp))", "SUMMARY:\(name)", "END:VEVENT", "END:VCALENDAR",
        ]
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).ics")
        guard (try? Data((lines.joined(separator: "\r\n") + "\r\n").utf8).write(to: file)) != nil else { return }
        NSWorkspace.shared.open(file)
    }
}

enum Exporting {
    nonisolated enum Format: Sendable { case vCard, json }

    /// The file isn't encrypted, so this asks who is there first.
    static func save(_ format: Format, from model: AppModel) {
        Task {
            guard await DeviceOwner.confirm("Export your people to a file that isn’t encrypted") else { return }
            let panel = NSSavePanel()
            panel.message = format == .vCard ? "The file isn’t encrypted." : "The file isn’t encrypted, and includes every note and message."
            panel.nameFieldStringValue = format == .vCard ? "People.vcf" : "People.json"
            panel.allowedContentTypes = [format == .vCard ? .vCard : .json]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let store = model.store
            do {
                try await Task.detached {
                    try (format == .vCard ? Data(Export.vCards(from: store).utf8) : Export.json(from: store)).write(to: url, options: .atomic)
                }.value
            } catch { model.problem = "The export couldn’t be saved. \(error.localizedDescription)" }
        }
    }
}
#endif
