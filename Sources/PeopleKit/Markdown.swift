import Foundation

/// The parts of Markdown that a note can have. The note itself stays the text
/// that was typed, so a device or an app that doesn't know Markdown shows that.
///
/// Every line stands for itself, and nothing that isn't clearly Markdown is
/// taken for it: "2 * 3 * 4" and "a_name_like_this" stay as they are.
public struct Markdown: Sendable, Equatable {
    public struct Style: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1)
        public static let italic = Style(rawValue: 2)
        public static let struck = Style(rawValue: 4)
        public static let code = Style(rawValue: 8)
    }

    /// Text that looks the same throughout.
    public struct Span: Sendable, Equatable {
        /// Where it is in the note.
        public let range: Range<String.Index>
        public let style: Style
        public let link: URL?
    }

    public enum Kind: Sendable, Equatable {
        case text, bullet, quote
        /// From 1, which is the largest.
        case heading(Int)
        /// With the number as it was typed.
        case numbered(String)
        case task(isDone: Bool)
    }

    public struct Line: Sendable, Equatable {
        public let kind: Kind
        /// How far a list is indented, in steps.
        public let level: Int
        /// All of it, with what isn't shown.
        public let range: Range<String.Index>
        /// Without the "- " or "# " in front.
        public let content: Range<String.Index>
        public let spans: [Span]

        /// What is in front of the text of a list.
        public var marker: String? {
            switch kind {
            case .bullet: "•"
            case let .numbered(number): number
            case let .task(isDone): isDone ? "☑" : "☐"
            case .text, .heading, .quote: nil
            }
        }
    }

    public let text: String
    public let lines: [Line]

    public init(_ text: String) {
        self.text = text
        lines = Self.lines(of: text).map { Self.line($0, in: text) }
    }

    /// The text without what is only there to format it.
    public static func plain(_ text: String) -> String {
        let note = Markdown(text)
        return note.lines.map { line in
            String(repeating: "  ", count: line.level) + (line.marker.map { $0 + " " } ?? "") + line.spans.map { text[$0.range] }.joined()
        }.joined(separator: "\n")
    }

    /// The same for a part of it, without the markers of lists.
    func plain(in range: Range<String.Index>) -> String {
        lines.flatMap(\.spans).map { text[$0.range.clamped(to: range)] }.joined()
    }

    // MARK: Lines

    static func lines(of text: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = [], start = text.startIndex
        while let end = text[start...].firstIndex(where: \.isNewline) {
            result.append(start..<end)
            start = text.index(after: end)
        }
        return result + [start..<text.endIndex]
    }

    private static func line(_ range: Range<String.Index>, in text: String) -> Line {
        let (kind, level, start) = prefix(of: range, in: text)
        var reader = SpanReader(text: text)
        reader.read(start..<range.upperBound, [], nil)
        return Line(kind: kind, level: level, range: range, content: start..<range.upperBound, spans: reader.spans)
    }

    /// What a line is, how far it's indented, and where its own text starts.
    static func prefix(of range: Range<String.Index>, in text: String) -> (Kind, level: Int, start: String.Index) {
        let line = text[range]
        let first = line.firstIndex { !$0.isWhitespace } ?? line.endIndex
        let level = line[..<first].reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
        let rest = line[first...]
        /// Where the text starts after a marker and a space.
        func after(_ count: Int) -> String.Index? {
            guard let space = rest.index(rest.startIndex, offsetBy: count, limitedBy: rest.endIndex), space < rest.endIndex, rest[space] == " " || rest[space] == "\t" else { return nil }
            return rest.index(after: space)
        }
        let nothing = (Kind.text, 0, range.lowerBound)
        guard let character = rest.first else { return nothing }
        switch character {
        case "#":
            let count = rest.prefix { $0 == "#" }.count
            return count <= 6 ? after(count).map { (.heading(count), 0, $0) } ?? nothing : nothing
        case ">": return after(1).map { (.quote, 0, $0) } ?? nothing
        case "-", "*", "+", "•":
            guard let start = after(1) else { return nothing }
            for (box, isDone) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where text[start..<range.upperBound].hasPrefix(box) {
                return (.task(isDone: isDone), level, text.index(start, offsetBy: 4))
            }
            return (.bullet, level, start)
        default:
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard (1...3).contains(digits.count), let end = rest[digits.endIndex...].first, end == "." || end == ")", let start = after(digits.count + 1) else { return nothing }
            // "24. December" is a day.
            guard !NoteReader.isMonth(text[start..<range.upperBound].prefix(while: \.isLetter)) else { return nothing }
            return (.numbered(digits + String(end)), level, start)
        }
    }
}

/// Reads what is inside one line.
private struct SpanReader {
    let text: String
    var spans: [Markdown.Span] = []

    private static let delimiters: [(String, Markdown.Style)] = [("**", .bold), ("__", .bold), ("~~", .struck), ("*", .italic), ("_", .italic)]

    mutating func read(_ range: Range<String.Index>, _ style: Markdown.Style, _ link: URL?) {
        var start = range.lowerBound, index = start
        /// Ends the text before something, and goes on after it.
        func add(until end: String.Index) { if start < end { spans.append(.init(range: start..<end, style: style, link: link)) } }
        scan: while index < range.upperBound {
            let next = text.index(after: index)
            switch text[index] {
            case "\\" where next < range.upperBound && "\\*_~`[]#>-+.!()".contains(text[next]):
                add(until: index)
                (start, index) = (next, text.index(after: next))
                continue scan
            case "`":
                if let end = text[next..<range.upperBound].firstIndex(of: "`"), end > next {
                    add(until: index)
                    spans.append(.init(range: next..<end, style: style.union(.code), link: link))
                    index = text.index(after: end)
                    start = index
                    continue scan
                }
            case "[" where link == nil:
                if let (label, url, end) = self.link(at: index, in: range) {
                    add(until: index)
                    read(label, style, url)
                    (start, index) = (end, end)
                    continue scan
                }
            case "h" where link == nil && !isWord(before: index, in: range):
                if let (url, end) = address(at: index, in: range) {
                    add(until: index)
                    spans.append(.init(range: index..<end, style: style, link: url))
                    (start, index) = (end, end)
                    continue scan
                }
            case "*", "_", "~":
                for (delimiter, added) in Self.delimiters where text[index..<range.upperBound].hasPrefix(delimiter) {
                    guard let inside = inside(delimiter, at: index, in: range) else { continue }
                    add(until: index)
                    read(inside, style.union(added), link)
                    index = text.index(inside.upperBound, offsetBy: delimiter.count)
                    start = index
                    continue scan
                }
                // None of a row of them starts anything.
                index = text[index..<range.upperBound].firstIndex { $0 != text[index] } ?? range.upperBound
                continue scan
            default: break
            }
            index = next
        }
        add(until: range.upperBound)
    }

    private func isWord(before index: String.Index, in range: Range<String.Index>) -> Bool {
        guard index > range.lowerBound else { return false }
        let character = text[text.index(before: index)]
        return character.isLetter || character.isNumber
    }

    private func isWord(at index: String.Index, in range: Range<String.Index>) -> Bool {
        index < range.upperBound && (text[index].isLetter || text[index].isNumber)
    }

    /// What is between a delimiter and the one that ends it.
    private func inside(_ delimiter: String, at index: String.Index, in range: Range<String.Index>) -> Range<String.Index>? {
        guard let character = delimiter.first else { return nil }
        // Only "**" and "~~" may start or end inside a word.
        let isStrict = delimiter.count == 1 || character == "_"
        let start = text.index(index, offsetBy: delimiter.count)
        guard start < range.upperBound, !text[start].isWhitespace, !(isStrict && isWord(before: index, in: range)) else { return nil }
        var from = start
        while let first = text[from..<range.upperBound].firstIndex(of: character) {
            let end = text[first..<range.upperBound].firstIndex { $0 != character } ?? range.upperBound
            let count = text.distance(from: first, to: end)
            from = end
            // "**" isn't the end of "*", but in "***" both end.
            guard first > start, !text[text.index(before: first)].isWhitespace, count >= delimiter.count, delimiter.count == 2 || count != 2, !(isStrict && isWord(at: end, in: range)) else { continue }
            return start..<text.index(end, offsetBy: -delimiter.count)
        }
        return nil
    }

    /// "[a name](https://example.com)"
    private func link(at index: String.Index, in range: Range<String.Index>) -> (Range<String.Index>, URL, String.Index)? {
        let start = text.index(after: index)
        guard let close = text[start..<range.upperBound].firstIndex(of: "]"), close > start else { return nil }
        let open = text.index(after: close)
        guard open < range.upperBound, text[open] == "(", let end = text[open..<range.upperBound].firstIndex(of: ")") else { return nil }
        let address = String(text[text.index(after: open)..<end])
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "tel"].contains(scheme) else { return nil }
        return (start..<close, url, text.index(after: end))
    }

    /// An address that was typed or pasted on its own.
    private func address(at index: String.Index, in range: Range<String.Index>) -> (URL, String.Index)? {
        let rest = text[index..<range.upperBound]
        guard rest.hasPrefix("https://") || rest.hasPrefix("http://") else { return nil }
        var word = rest.prefix { !$0.isWhitespace && !"<>\"“”*".contains($0) }
        // The end of the sentence isn't part of it.
        while let last = word.last, ".,;:!?'’)".contains(last), last != ")" || !word.contains("(") { word = word.dropLast() }
        guard let url = URL(string: String(word)), url.host()?.isEmpty == false else { return nil }
        return (url, word.endIndex)
    }
}

// MARK: Writing

/// A text and what is selected in it, after a change.
public struct MarkdownEdit: Sendable, Equatable {
    public var text: String
    public var selection: Range<String.Index>

    public init(_ text: String, _ selection: Range<String.Index>) { (self.text, self.selection) = (text, selection) }

    /// The formats that have a button.
    public enum Format: Sendable, CaseIterable { case bold, italic, heading, list }

    /// Adds a format to what is selected, or takes it off again.
    public func toggling(_ format: Format) -> MarkdownEdit {
        switch format {
        case .bold: toggling(marks: 2)
        case .italic: toggling(marks: 1)
        case .heading: toggling("# ") { if case .heading = $0 { true } else { false } }
        case .list: toggling("- ") { $0 == .bullet }
        }
    }

    /// Whether the selected text has a format already.
    public func has(_ format: Format) -> Bool {
        let lines = selectedLines.map { Markdown.prefix(of: $0, in: text).0 }
        return switch format {
        case .bold: starsAround(shrunk) >= 2
        case .italic: [1, 3].contains(starsAround(shrunk))
        case .heading: lines.allSatisfy { if case .heading = $0 { true } else { false } }
        case .list: lines.allSatisfy { $0 == .bullet }
        }
    }

    // MARK: Bold and italic

    /// How many stars are on both sides of a part.
    private func starsAround(_ range: Range<String.Index>) -> Int {
        min(text[..<range.lowerBound].reversed().prefix { $0 == "*" }.count, text[range.upperBound...].prefix { $0 == "*" }.count)
    }

    /// The selection without spaces, and without the stars that format all of it.
    private var shrunk: Range<String.Index> { shrunk(selection) }
    private func shrunk(_ range: Range<String.Index>) -> Range<String.Index> {
        var part = text[range]
        while part.first?.isWhitespace == true { part = part.dropFirst() }
        while part.last?.isWhitespace == true { part = part.dropLast() }
        while part.count > 2, part.first == "*", part.last == "*",
              Markdown(String(part)).lines.flatMap(\.spans).allSatisfy({ !$0.style.isDisjoint(with: [.bold, .italic]) }) { part = part.dropFirst().dropLast() }
        return part.startIndex..<part.endIndex
    }

    private func toggling(marks count: Int) -> MarkdownEdit {
        let stars = String(repeating: "*", count: count), isOn = has(count == 2 ? .bold : .italic)
        // Every line stands for itself.
        let parts: [Range<String.Index>] = selection.isEmpty ? [selection] : selectedLines.compactMap { line in
            let part = shrunk(Markdown.prefix(of: line, in: text).start..<line.upperBound).clamped(to: selection), own = shrunk(part)
            return own.isEmpty ? nil : own
        }
        guard !parts.isEmpty else { return self }
        var changes: [Change] = []
        for part in parts {
            if isOn {
                guard starsAround(part) >= count else { continue }
                changes.append(Change(range: text.index(part.lowerBound, offsetBy: -count)..<part.lowerBound, new: ""))
                changes.append(Change(range: part.upperBound..<text.index(part.upperBound, offsetBy: count), new: "", isAfter: true))
            } else {
                changes.append(Change(range: part.lowerBound..<part.lowerBound, new: stars))
                changes.append(Change(range: part.upperBound..<part.upperBound, new: stars, isAfter: true))
            }
        }
        guard let first = parts.first, let last = parts.last else { return self }
        return applying(changes, selecting: first.lowerBound..<last.upperBound)
    }

    // MARK: Whole lines

    private var selectedLines: [Range<String.Index>] {
        Markdown.lines(of: text).filter { $0.lowerBound <= selection.upperBound && $0.upperBound >= selection.lowerBound }
    }

    private func toggling(_ marker: String, _ isOn: (Markdown.Kind) -> Bool) -> MarkdownEdit {
        // An empty line between two others stays empty.
        let all = selectedLines, lines = all.count == 1 ? all : all.filter { !text[$0].allSatisfy(\.isWhitespace) }
        let found = lines.map { Markdown.prefix(of: $0, in: text) }
        let removes = !found.isEmpty && found.allSatisfy { isOn($0.0) }
        return applying(zip(lines, found).map { line, found in Change(range: line.lowerBound..<found.start, new: removes ? "" : marker) }, selecting: selection)
    }

    /// What Return does in a list: it starts the next item, or ends the list on
    /// an item without text. Nil where it only starts a new line.
    public func returning() -> MarkdownEdit? {
        let cursor = selection.lowerBound
        guard let line = Markdown.lines(of: text).last(where: { $0.lowerBound <= cursor && cursor <= $0.upperBound }) else { return nil }
        let (kind, _, start) = Markdown.prefix(of: line, in: text), marker: String
        guard cursor >= start else { return nil }
        switch kind {
        case .bullet: marker = String(text[line.lowerBound..<start])
        case .task: marker = text[line.lowerBound..<start].replacingOccurrences(of: "[x]", with: "[ ]", options: .caseInsensitive)
        case let .numbered(number):
            guard let sign = number.last, let count = Int(number.dropLast()) else { return nil }
            marker = text[line.lowerBound..<start].prefix(while: \.isWhitespace) + "\(count + 1)\(sign) "
        case .text, .heading, .quote: return nil
        }
        let end = selection.upperBound..<selection.upperBound
        if selection.isEmpty, text[start..<line.upperBound].allSatisfy(\.isWhitespace) { return applying([Change(range: line, new: "")], selecting: end) }
        return applying([Change(range: selection, new: "\n" + marker)], selecting: end)
    }

    private struct Change {
        let range: Range<String.Index>
        let new: String
        /// Whether what is new comes after the end of the selection there, and
        /// not before its start.
        var isAfter = false
    }

    /// Makes changes that are in order and don't overlap. What was selected
    /// stays selected.
    private func applying(_ changes: [Change], selecting: Range<String.Index>) -> MarkdownEdit {
        var result = "", last = text.startIndex
        for change in changes {
            result += text[last..<change.range.lowerBound] + change.new
            last = change.range.upperBound
        }
        result += text[last...]
        // Counted as a text view does. A mark and an accent after it are one
        // character, so counting characters could end after the text.
        func moved(_ index: String.Index) -> String.Index {
            var offset = index.utf16Offset(in: text)
            for change in changes {
                let old = text.utf16.distance(from: change.range.lowerBound, to: change.range.upperBound)
                if change.range.upperBound < index || change.range.upperBound == index && !change.isAfter { offset += change.new.utf16.count - old }
                else if change.range.lowerBound < index { offset += change.new.utf16.count - text.utf16.distance(from: change.range.lowerBound, to: index) }
            }
            return String.Index(utf16Offset: offset, in: result)
        }
        return MarkdownEdit(result, moved(selecting.lowerBound)..<moved(selecting.upperBound))
    }
}

// MARK: In a text view

extension MarkdownEdit {
    /// The text and the selection of a text view, which counts in UTF-16.
    public init(_ text: String, _ selected: NSRange) {
        var text = text
        text.makeContiguousUTF8()
        self.init(text, Range(selected, in: text) ?? text.endIndex..<text.endIndex)
    }

    public var selected: NSRange { NSRange(selection, in: text) }

    /// The one part of an earlier text to replace to get this one, so that a
    /// text view can take it back in one step.
    public func change(from old: String) -> (range: NSRange, new: String) {
        var (start, newStart, end, newEnd) = (old.startIndex, text.startIndex, old.endIndex, text.endIndex)
        while start < end, newStart < newEnd, old[start] == text[newStart] {
            old.formIndex(after: &start)
            text.formIndex(after: &newStart)
        }
        while start < end, newStart < newEnd {
            let (before, newBefore) = (old.index(before: end), text.index(before: newEnd))
            guard old[before] == text[newBefore] else { break }
            (end, newEnd) = (before, newBefore)
        }
        return (NSRange(start..<end, in: old), String(text[newStart..<newEnd]))
    }
}
