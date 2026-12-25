import Foundation

extension PeopleGraph {
    /// The people who most likely knew someone who died: their connections,
    /// whom you met through them or them through, who is in the same notes, and
    /// who is in the same groups.
    func whoKnew(_ person: Person, limit: Int = 5) -> [Person] {
        let connected = (relationships[person.id] ?? []).map(\.other)
        let introduced = [person.metThrough].compactMap(resolve) + people.values.filter { resolve($0.metThrough) == person.id }.map(\.id)
        let noted = (notes[person.id] ?? []).flatMap(\.people)
        // Two that early versions made say only whether someone is there for work.
        let groups = Set(person.tags).subtracting(["personal", "work"])
        let grouped = people.values.filter { !groups.isDisjoint(with: $0.tags) }.map(\.id)
        var known: Set<EntityID> = [person.id]
        return [connected, introduced, noted, grouped].flatMap { ids in
            ids.filter { known.insert($0).inserted }.compactMap { people[$0] }.filter { !$0.hasDied }
                .sorted { ($0.circle?.intervalDays ?? .max, $0.name, $0.id) < ($1.circle?.intervalDays ?? .max, $1.name, $1.id) }
        }.prefix(limit).map { $0 }
    }
}

extension Phrases {
    /// "1 year", "12 years"
    func years(_ count: Int) -> String { "\(count) year\(count == 1 ? "" : "s")" }

    /// "Died 12 January 2024"
    public func died(_ day: Birthday) -> String { "Died \(date(day))" }

    /// "12 January 2024", or without the year when nobody knows it.
    public func date(_ day: Birthday) -> String {
        guard let year = day.year, let date = calendar.date(from: DateComponents(year: year, month: day.month, day: day.day)) else { return birthday(day) }
        return format(.dateTime.day().month(.wide).year(), date)
    }
}
