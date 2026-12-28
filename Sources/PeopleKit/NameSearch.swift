import Foundation

extension PeopleGraph {
    /// People for a name that is still being typed, best first. Every typed
    /// word has to start a word of the name, in any order. Accents, case and
    /// punctuation don't count.
    public func people(named text: String, excluding: Set<EntityID> = [], limit: Int = .max) -> [Person] {
        let typed = Self.typed(text)
        guard let first = typed.first else { return [] }
        let excluded = Set(excluding.map { resolve($0) ?? $0 })
        let found = people.values.filter { !excluded.contains($0.id) }.compactMap { person -> (person: Person, rank: Int)? in
            let words = person.name.split(whereSeparator: \.isWhitespace)
            let starts = Self.starts(of: person.name)
            guard typed.allSatisfy({ word in starts.contains { $0.hasPrefix(word) } }) else { return nil }
            if words.map({ Self.plain($0) }) == typed { return (person, 0) }
            return (person, starts[0].hasPrefix(first) ? 1 : 2)
        }
        return found.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            let order = a.person.name.localizedStandardCompare(b.person.name)
            return order == .orderedSame ? a.person.id < b.person.id : order == .orderedAscending
        }.prefix(limit).map(\.person)
    }

    /// Everyone who can be picked with this text. Every typed word has to start
    /// a word of the name, of a group, or of where they work or you met.
    public func people(matching text: String) -> Set<EntityID> {
        let typed = Self.typed(text)
        return Set(people.values.filter { person in
            let texts = [person.name, person.organisation, person.jobTitle, person.howMet].compactMap { $0 } + person.tags.map(Self.title(ofGroup:))
            let starts = texts.flatMap(Self.starts)
            return typed.allSatisfy { word in starts.contains { $0.hasPrefix(word) } }
        }.map(\.id))
    }

    private static func typed(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map { plain($0) }.filter { !$0.isEmpty } }

    /// What a typed word can start. "Smith-Jones" is found by "Jones", and
    /// "O'Brien" by "OBrien".
    private static func starts(of text: String) -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace)
        return words.map { plain($0) } + words.flatMap { $0.split { !$0.isLetter && !$0.isNumber } }.map { plain($0) }
    }

    /// Which of these people and unnamed numbers a search of everything finds,
    /// in the same order. The text can be anywhere in the name, work, address,
    /// how you met, a group, or a number or account.
    public func summaries(matching text: String, among summaries: [PersonSummary]) -> [PersonSummary] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        func matches(_ text: String?) -> Bool { text.map { Self.contains(query, in: $0) } ?? false }
        let digits = query.filter(\.isNumber)
        return summaries.filter { summary in
            guard case let .person(id) = summary.id, let person = self.person(id) else { return matches(summary.name) }
            return [person.name, person.organisation, person.jobTitle, person.address, person.howMet].contains(where: matches)
                || person.tags.contains(where: matches)
                || person.identities.contains { matches($0.value) || (digits.count >= 4 && $0.value.contains(digits)) }
        }
    }

    static func contains(_ query: String, in text: String) -> Bool { text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }

    private static func plain(_ word: Substring) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en")).filter { $0.isLetter || $0.isNumber }
    }
}
