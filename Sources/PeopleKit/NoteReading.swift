import Foundation

/// What the text of a note says: who it is about, whether you were in touch,
/// and which days it names.
public struct NoteReading: Sendable, Equatable {
    public struct Mention: Sendable, Equatable {
        /// Everyone the name may mean, whoever you saw last first.
        public let people: [EntityID]
        public let range: Range<String.Index>
        /// Whether the text says that you were in touch with them.
        public let isThere: Bool
    }

    /// A day to come, and what is on then.
    public struct Day: Sendable, Equatable {
        /// How exactly the text names it. "In March" starts on the 1st, and
        /// means the whole month.
        public enum Precision: Sendable { case day, week, month, season, year }

        public let title: String
        /// All of the sentence it is in.
        public let sentence: String
        public let date: Date
        public let precision: Precision
        /// Whether something starts or ends then, as in "until March", which the
        /// title doesn't say.
        public let isLimit: Bool
        /// Whether the sentence tells of something that is over, so that the
        /// day may be as well.
        public let isPast: Bool
        public let range: Range<String.Index>
        /// The name closest before it.
        public let person: EntityID?
    }

    public var mentions: [Mention] = []
    public var days: [Day] = []
    /// How you were in touch, or nil if it doesn't say that you were.
    public var channel: Channel?
    /// The same without a name, such as "Long walk by the canal". It may be
    /// about anything, so it's only worth a question.
    public var possibleChannel: Channel?

    public init() {}
}

/// Finds names and days in a note. It only looks for words, so everything it
/// finds is an offer.
public struct NoteReader: Sendable {
    private let titles: TitleReader
    private let calendar: Calendar
    private let now: Date

    init(titles: TitleReader, now: Date, calendar: Calendar) { (self.titles, self.now, self.calendar) = (titles, now, calendar) }

    struct Word {
        let text: Substring
        /// Without accents and capitals.
        let key: String
        let range: Range<String.Index>
        /// Which sentence it is in.
        let sentence: Int
        let isFirst: Bool
    }

    /// Words and numbers. The full stop in "1. Februar" doesn't end a sentence.
    static func words(_ text: String) -> [Word] {
        var result: [Word] = [], index = text.startIndex, sentence = 0, isFirst = true
        while index < text.endIndex {
            let character = text[index]
            if character.isLetter || character.isNumber {
                var end = index
                while end < text.endIndex, text[end].isLetter || text[end].isNumber || "'’-".contains(text[end]) { end = text.index(after: end) }
                result.append(Word(text: text[index..<end], key: TitleReader.key(String(text[index..<end])), range: index..<end, sentence: sentence, isFirst: isFirst))
                (index, isFirst) = (end, false)
            } else {
                let isOrdinal = character == "." && result.last.map { $0.range.upperBound == index && Int($0.text) != nil } ?? false
                    && months[TitleReader.key(String(text[text.index(after: index)...].drop(while: \.isWhitespace).prefix(while: \.isLetter)))] != nil
                if ("!?\n".contains(character) || character == "." && !isOrdinal), !isFirst { (sentence, isFirst) = (sentence + 1, true) }
                index = text.index(after: index)
            }
        }
        return result
    }

    public func read(_ text: String) -> NoteReading {
        let words = Self.words(text)
        var reading = NoteReading()
        var days = days(in: text, words)
        let names = titles.names(in: words)
        for sentence in Set(words.map(\.sentence)).sorted() {
            let indices = words.indices.filter { words[$0].sentence == sentence }
            let isAhead = days.contains { $0.sentence == sentence } || indices.contains { Self.ahead.contains(words[$0].key) }
            // "Lunch with Ines" says how, and so does "met Ines".
            let how = indices.lazy.compactMap { Self.contact[words[$0].key] }.first
            if !isAhead, reading.possibleChannel == nil { reading.possibleChannel = how }
            var there: Set<Int> = []
            var isWith = false
            for index in indices {
                if let name = names.first(where: { $0.words.contains(index) }) {
                    if isWith { there.insert(name.words.lowerBound) }
                } else if Self.with.contains(words[index].key) || Self.contactVerbs.contains(words[index].key) {
                    isWith = true
                } else if !Self.and.contains(words[index].key) { isWith = false }
            }
            for name in names where indices.contains(name.words.lowerBound) {
                let isThere = how != nil && !isAhead && there.contains(name.words.lowerBound)
                if isThere, reading.channel == nil { reading.channel = how }
                reading.mentions.append(.init(people: name.people, range: words[name.words.lowerBound].range.lowerBound..<words[name.words.upperBound - 1].range.upperBound, isThere: isThere))
            }
        }
        days.sort { $0.range.lowerBound < $1.range.lowerBound }
        let note = Markdown(days.isEmpty ? "" : text)
        reading.days = days.map { day in
            let texts = title(of: day, in: note, words)
            return NoteReading.Day(
                title: texts.title, sentence: texts.sentence, date: day.date, precision: day.precision,
                isLimit: words.contains { $0.range.lowerBound == day.range.lowerBound && Self.limits.contains($0.key) },
                isPast: words.contains { $0.sentence == day.sentence && Self.over.contains($0.key) },
                range: day.range, person: reading.mentions.last { $0.range.lowerBound < day.range.upperBound }?.people.first)
        }
        return reading
    }

    // MARK: Days

    private struct FoundDay { var date: Date; var precision: NoteReading.Day.Precision; var range: Range<String.Index>; var sentence: Int }

    private func days(in text: String, _ words: [Word]) -> [FoundDay] {
        var result: [FoundDay] = [], index = 0
        let today = calendar.startOfDay(for: now), latest = calendar.date(byAdding: .day, value: 400, to: today) ?? today
        while index < words.count {
            guard let (date, end, precision) = day(words, at: index), date > today, date <= latest else { index += 1; continue }
            var start = index, last = end
            // "since May" is over, and "on May 3" is all of it.
            if start > 0, words[start - 1].sentence == words[index].sentence {
                if Self.past.contains(words[start - 1].key) { index = end; continue }
                if Self.before.contains(words[start - 1].key) { start -= 1 }
            }
            last = time(words, after: last)
            result.append(FoundDay(date: date, precision: precision, range: words[start].range.lowerBound..<words[last - 1].range.upperBound, sentence: words[index].sentence))
            index = last
        }
        return result
    }

    /// Skips "at noon", "at 5 pm" and "um 17 Uhr".
    private func time(_ words: [Word], after end: Int) -> Int {
        guard end + 1 < words.count, words[end].sentence == words[end + 1].sentence, ["at", "um"].contains(words[end].key) else { return end }
        guard ["noon", "midnight"].contains(words[end + 1].key) || words[end + 1].key.first?.isNumber == true else { return end }
        var last = end + 2
        // "5:30 pm" is three words.
        while last < words.count, words[last].sentence == words[end].sentence, words[last].key.allSatisfy(\.isNumber) || ["am", "pm", "uhr", "a", "p", "m"].contains(words[last].key) { last += 1 }
        return last
    }

    /// The day that the words from `index` on name, where they end, and how
    /// exact they are.
    private func day(_ words: [Word], at index: Int) -> (Date, Int, NoteReading.Day.Precision)? {
        let word = words[index], today = calendar.startOfDay(for: now)
        func key(_ offset: Int) -> String? { index + offset < words.count && words[index + offset].sentence == word.sentence ? words[index + offset].key : nil }
        func isAfter(_ keys: Set<String>) -> Bool { index > 0 && words[index - 1].sentence == word.sentence && keys.contains(words[index - 1].key) }
        func adding(_ unit: Calendar.Component, _ count: Int) -> Date? { calendar.date(byAdding: unit, value: count, to: today) }

        // "tomorrow". The German word means the morning with a capital.
        if word.key == "tomorrow" || word.text == "morgen" { return adding(.day, 1).map { ($0, index + 1, .day) } }
        if word.key == "ubermorgen" { return adding(.day, 2).map { ($0, index + 1, .day) } }
        // "2027-02-01"
        let parts = word.key.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3, parts[0] > 2000 { return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])).map { ($0, index + 1, .day) } }
        // "in 3 weeks"
        if word.key == "in", let count = key(1).flatMap(Self.number), let unit = key(2).flatMap({ Self.units[$0] }) {
            return adding(unit.0, count * unit.1).map { ($0, index + 3, Self.precision(unit)) }
        }
        // "next week"
        if ["next", "nachste", "nachsten", "nachster", "nachstes"].contains(word.key), let next = key(1), let unit = Self.units[next] {
            if unit.1 == 7 { return calendar.nextDate(after: today, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime).map { ($0, index + 2, .week) } }
            guard unit.0 != .day, let start = calendar.dateInterval(of: unit.0, for: today)?.start else { return nil }
            return calendar.date(byAdding: unit.0, value: 1, to: start).map { ($0, index + 2, Self.precision(unit)) }
        }
        // "Thursday"
        if word.text.first?.isUppercase == true, let weekday = Self.weekdays[word.key] {
            return calendar.nextDate(after: today, matching: DateComponents(weekday: weekday), matchingPolicy: .nextTime).map { ($0, index + 1, .day) }
        }
        // "3 May", "3rd of May", "3. Mai"
        if let day = Self.dayOfMonth(word.key) {
            let offset = key(1) == "of" ? 2 : 1
            if let month = key(offset).flatMap({ Self.months[$0] }) { return next(month, day, year: key(offset + 1)).map { ($0.0, index + offset + $0.1, .day) } }
        }
        if word.text.first?.isUppercase == true, let month = Self.months[word.key] {
            // "May 3"
            if let day = key(1).flatMap(Self.dayOfMonth) { return next(month, day, year: key(2)).map { ($0.0, index + 1 + $0.1, .day) } }
            // "in May", but not "May I" or "at May Street"
            if isAfter(Self.before), index + 1 == words.count || words[index + 1].sentence != word.sentence || words[index + 1].text.first?.isUppercase == false { return next(month, 1, year: key(1)).map { ($0.0, index + $0.1, .month) } }
        }
        if let (month, day) = Self.seasons[word.key], isAfter(Self.before) { return next(month, day, year: key(1)).map { ($0.0, index + $0.1, .season) } }
        return nil
    }

    /// The next time a day comes round, or in the year that follows it, and how
    /// many words that takes.
    private func next(_ month: Int, _ day: Int, year: String?) -> (Date, Int)? {
        if let year = year.flatMap(Int.init), (2000...2200).contains(year) {
            return calendar.date(from: DateComponents(year: year, month: month, day: day)).map { ($0, 2) }
        }
        // In this month already, "in December" isn't a day to come.
        return (Birthday(month: month, day: day).next(onOrAfter: now, calendar: calendar), 1)
    }

    /// The sentence without the day, and all of it.
    private func title(of day: FoundDay, in note: Markdown, _ words: [Word]) -> (title: String, sentence: String) {
        let text = note.text
        let own = words.filter { $0.sentence == day.sentence }
        guard let first = own.first, let last = own.last else { return ("", "") }
        let whole = note.plain(in: first.range.lowerBound..<last.range.upperBound)
        var parts = [text[first.range.lowerBound..<max(first.range.lowerBound, day.range.lowerBound)], text[min(day.range.upperBound, last.range.upperBound)..<last.range.upperBound]]
            .map { note.plain(in: $0.startIndex..<$0.endIndex).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }.filter { !$0.isEmpty }
        // "Starts, and moves" reads better than "Starts and moves" without it.
        if parts.count == 2, text[..<day.range.lowerBound].last == "," || text[day.range.upperBound...].first == "," { parts = [parts.joined(separator: ", ")] }
        var rest = parts.joined(separator: " ").split(separator: " ")
        // "Mom’s 70th is on March 13"
        if parts.count == 1, rest.count > 2, let word = rest.last, Self.copulas.contains(TitleReader.key(String(word))) { rest.removeLast() }
        let title = rest.count > 1 ? rest.joined(separator: " ") : whole
        func line(_ text: String) -> String { String((text.prefix(1).uppercased() + text.dropFirst()).prefix(80)) }
        return (line(title), line(whole))
    }

    // MARK: Words, in English and German

    private static let and: Set<String> = ["and", "und"]
    private static let with: Set<String> = ["with", "w", "mit"]
    private static let contactVerbs: Set<String> = ["met", "saw", "called", "phoned", "visited", "rang", "facetimed", "texted", "emailed", "getroffen", "angerufen", "besucht"]
    /// Words that tell that something is still to come.
    private static let ahead: Set<String> = ["will", "want", "wants", "should", "planning", "plan", "plans", "soon", "next", "invited", "invite", "would", "tomorrow", "mochte", "sollte", "bald"]
    private static let contact: [String: Channel] = {
        var words: [String: Channel] = [:]
        for word in ["met", "saw", "visited", "visit", "lunch", "dinner", "breakfast", "brunch", "coffee", "drinks", "drink", "beer", "tea", "walk", "hike", "run", "ran", "meeting", "party", "trip", "weekend",
                     "concert", "cinema", "museum", "climbing", "cooked", "ate", "getroffen", "besucht", "mittagessen", "abendessen", "essen", "fruhstuck", "kaffee", "bier", "spaziergang", "wanderung", "treffen", "kino", "konzert"] { words[word] = .inPerson }
        for word in ["called", "call", "phoned", "phone", "rang", "facetimed", "facetime", "talked", "spoke", "angerufen", "telefoniert", "anruf", "telefonat", "gesprochen"] { words[word] = .phone }
        for word in ["texted", "wrote", "chatted", "geschrieben"] { words[word] = .message }
        for word in ["emailed"] { words[word] = .email }
        return words
    }()
    private static let before: Set<String> = ["on", "in", "by", "at", "this", "next", "until", "from", "for", "am", "im", "bis", "ab", "zum", "diesen", "nachsten"]
    private static let past: Set<String> = ["since", "last", "seit", "letzten", "letzte", "letztes", "born", "geboren", "ago"]
    private static let limits: Set<String> = ["until", "by", "from", "bis", "ab"]
    private static let copulas: Set<String> = ["is", "are", "ist", "sind"]
    /// Words that tell of something that is over.
    private static let over: Set<String> = contactVerbs.union([
        "was", "were", "did", "had", "went", "came", "met", "ran", "moved", "started", "finished", "married", "retired", "spent", "stayed", "died", "born", "hurt",
        "war", "waren", "hatte", "ging", "kam", "geheiratet", "gestorben", "geboren", "gewesen",
    ])
    private static func precision(_ unit: (Calendar.Component, Int)) -> NoteReading.Day.Precision {
        switch unit { case (.month, _): .month; case (.year, _): .year; case (_, 7): .week; default: .day }
    }
    private static let units: [String: (Calendar.Component, Int)] = [
        "day": (.day, 1), "days": (.day, 1), "tag": (.day, 1), "tagen": (.day, 1),
        "week": (.day, 7), "weeks": (.day, 7), "woche": (.day, 7), "wochen": (.day, 7),
        "month": (.month, 1), "months": (.month, 1), "monat": (.month, 1), "monaten": (.month, 1), "year": (.year, 1), "jahr": (.year, 1),
    ]
    private static let weekdays: [String: Int] = [
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
        "sonntag": 1, "montag": 2, "dienstag": 3, "mittwoch": 4, "donnerstag": 5, "freitag": 6, "samstag": 7,
    ]
    private static let months: [String: Int] = [
        "january": 1, "jan": 1, "februar": 2, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4, "may": 5, "june": 6, "jun": 6, "july": 7, "jul": 7,
        "august": 8, "aug": 8, "september": 9, "sep": 9, "sept": 9, "october": 10, "oct": 10, "november": 11, "nov": 11, "december": 12, "dec": 12,
        "januar": 1, "marz": 3, "mai": 5, "juni": 6, "juli": 7, "oktober": 10, "dezember": 12,
    ]
    /// When each starts in the north.
    private static let seasons: [String: (Int, Int)] = [
        "spring": (3, 20), "summer": (6, 21), "autumn": (9, 22), "winter": (12, 21), "fruhling": (3, 20), "fruhjahr": (3, 20), "sommer": (6, 21), "herbst": (9, 22),
    ]

    static func isMonth(_ word: Substring) -> Bool { months[TitleReader.key(String(word))] != nil }

    private static func number(_ word: String) -> Int? {
        let names = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "einem": 1, "einer": 1, "zwei": 2, "drei": 3, "vier": 4, "funf": 5, "sechs": 6]
        return names[word] ?? Int(word).flatMap { (1...99).contains($0) ? $0 : nil }
    }

    /// 3 for "3", "3rd" and "3."
    private static func dayOfMonth(_ word: String) -> Int? {
        let digits = word.prefix(while: \.isNumber), rest = word.dropFirst(digits.count)
        guard ["", "st", "nd", "rd", "th"].contains(String(rest)), let day = Int(digits), (1...31).contains(day) else { return nil }
        return day
    }
}

extension PeopleStore {
    /// Reads notes with the names and the latest contacts there are now.
    public func noteReader(now: Date = Date(), calendar: Calendar = .current) throws -> NoteReader {
        NoteReader(titles: TitleReader(graph: try graph(), contacts: try contacts(now: now)), now: now, calendar: calendar)
    }
}
