import Foundation
import PeopleImport
import PeopleKit

// The read-only first step from the plan: lists everyone with the date you
// last spoke, and how much of your history could be matched and read. It keeps
// everything in memory and writes nothing.
#if canImport(Contacts)
let days = 90
let store = try PeopleStore(path: ":memory:", key: nil)
await Importer.requestAccess()
FileHandle.standardError.write(Data("Reading this Mac. Nothing is saved or sent.\n".utf8))
let report = Importer(store: store).run()

for (source, problem) in report.problems.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
    let reason = switch problem {
    case .notAllowed where source == .messages || source == .calls:
        "no access. Allow Full Disk Access for your terminal in System Settings, Privacy & Security, then open it again."
    case .notAllowed: "no access. Allow it in System Settings, Privacy & Security."
    case .unreadable: "this version of macOS stores it differently than expected."
    }
    print("\(source.rawValue.capitalized): \(reason)")
}

let phrases = Phrases()
let limit = CommandLine.arguments.contains("--all") ? Int.max : 50
for person in try store.people().prefix(limit) {
    guard let last = person.lastContact else { continue }
    let headline = last.headline.replacingOccurrences(of: "\n", with: " ")
    print("\(phrases.ago(last.date).padding(toLength: 15, withPad: " ", startingAt: 0)) \(person.name.padding(toLength: 28, withPad: " ", startingAt: 0)) \(headline.prefix(60))")
}

let coverage = try Coverage(store: store, since: Date().addingTimeInterval(-Double(days) * 86400))
print("\nOne-to-one messages in the last \(days) days: \(coverage.total)")
print("With a person in Contacts:                 \(coverage.percent(coverage.matched))")
print("With readable text or an attachment:       \(coverage.percent(coverage.readable))")
print("Both (the plan asks for 90%):              \(coverage.percent(coverage.both))")
#else
print("people-scan reads the databases macOS keeps, so it only runs on a Mac.")
#endif
