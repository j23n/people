import Foundation

/// Everyone whose name starts with one letter.
public struct LetterSection: Identifiable, Sendable, Equatable {
    /// A capital without accents, or "#" for names that start with something else.
    public let letter: String
    public let people: [PersonSummary]
    public var id: String { letter }

    static let other = "#"

    public init(letter: String, people: [PersonSummary]) {
        self.letter = letter
        self.people = people
    }

    /// Sorts people by the name they are shown with. "#" comes last.
    public static func sections(_ people: [PersonSummary]) -> [LetterSection] {
        Dictionary(grouping: people) { letter(of: $0.name) }
            .map { letter, people in LetterSection(letter: letter, people: people.sorted { isBefore($0.name, $1.name) }) }
            .sorted { ($0.letter == other) == ($1.letter == other) ? isBefore($0.letter, $1.letter) : $1.letter == other }
    }

    private static func letter(of name: String) -> String {
        guard let first = name.first(where: { !$0.isWhitespace }), first.isLetter else { return other }
        return String(first).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).uppercased().first.map(String.init) ?? other
    }

    private static func isBefore(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
}
