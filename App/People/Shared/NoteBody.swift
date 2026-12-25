import PeopleKit
import SwiftUI

/// All of a note, with its formats, and the names of everyone it is about in
/// their color.
struct NoteBody: View {
    let note: Note
    /// Whose page it is on. Their own name needs no color there.
    var person: EntityID?
    @Environment(AppModel.self) private var model

    var body: some View {
        let markdown = Markdown(note.text), names = model.names(in: note, without: person)
        VStack(alignment: .leading, spacing: Theme.fit(3, iPad: 2, mac: 2)) {
            ForEach(Array(markdown.lines.enumerated()), id: \.offset) { _, line in row(line, markdown.text(of: line, names)) }
        }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
    }

    @ViewBuilder private func row(_ line: Markdown.Line, _ text: AttributedString) -> some View {
        switch line.kind {
        // An empty line is as high as one with text.
        case .text: Text(formatted: text.characters.isEmpty ? " " : text).fixedSize(horizontal: false, vertical: true)
        case let .heading(level): Text(formatted: text).font(.system(size: Theme.sectionTitle + (level == 1 ? 2 : 0), weight: .bold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        case .quote:
            Text(formatted: text).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(Theme.line).frame(width: 3) }
        case .bullet, .numbered, .task:
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                marker(line).foregroundStyle(Theme.muted)
                Text(formatted: text).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, 2 + CGFloat(min(line.level, 4)) * 16)
        }
    }

    @ViewBuilder private func marker(_ line: Markdown.Line) -> some View {
        if case let .task(isDone) = line.kind {
            Image(systemName: isDone ? "checkmark.square" : "square").accessibilityLabel(isDone ? "Done" : "To do")
        } else { Text(line.marker ?? "").monospacedDigit() }
    }
}

extension Text {
    /// The app's rounded font has no italic, so those words are in the
    /// system's plain one, and code is in the one for code.
    init(formatted text: AttributedString) {
        let designs = text.runs.map { run -> Font.Design? in
            guard let intent = run.inlinePresentationIntent else { return nil }
            return intent.contains(.code) ? .monospaced : intent.contains(.emphasized) ? .default : nil
        }
        guard designs.contains(where: { $0 != nil }) else { self.init(text); return }
        self = zip(text.runs, designs).reduce(Text(verbatim: "")) { result, next in
            let part = Text(AttributedString(text[next.0.range]))
            return Text("\(result)\(next.1.map { part.fontDesign($0) } ?? part)")
        }
    }
}

extension Markdown {
    /// Names in a note, and the color of each.
    typealias Names = [(range: Range<String.Index>, color: Color)]

    /// The text of a line, without what is only there to format it.
    func text(of line: Line, _ names: Names = []) -> AttributedString {
        var result = AttributedString()
        for span in line.spans {
            var index = span.range.lowerBound
            while index < span.range.upperBound {
                // Up to where the next name starts or this one ends.
                let name = names.first { $0.range.contains(index) }
                let end = min(span.range.upperBound, name?.range.upperBound ?? names.map(\.range.lowerBound).filter { $0 > index }.min() ?? span.range.upperBound)
                var part = AttributedString(text[index..<end])
                var intent: InlinePresentationIntent = []
                if span.style.contains(.bold) || name != nil { intent.insert(.stronglyEmphasized) }
                if span.style.contains(.italic) { intent.insert(.emphasized) }
                if span.style.contains(.struck) { intent.insert(.strikethrough) }
                if span.style.contains(.code) { intent.insert(.code) }
                if !intent.isEmpty { part.inlinePresentationIntent = intent }
                if let name { part.foregroundColor = name.color }
                part.link = span.link
                result += part
                index = end
            }
        }
        return result
    }
}

extension AppModel {
    /// Where the names of everyone a note is about are, for more than one.
    func names(in note: Note, without person: EntityID?) -> Markdown.Names {
        let people = Set(note.people)
        guard people.count > 1 || person == nil, let mentions = noteReader?.read(note.text).mentions else { return [] }
        return mentions.compactMap { mention in
            guard let who = mention.people.first(where: people.contains), who != person else { return nil }
            return (mention.range, Theme.hue(who).ink)
        }
    }

    /// A note in a few lines, with the names of everyone it is about in their
    /// color.
    func coloured(_ note: Note, without person: EntityID? = nil) -> AttributedString {
        let markdown = Markdown(note.text), names = names(in: note, without: person)
        var result = AttributedString()
        for (index, line) in markdown.lines.enumerated() {
            if index > 0 { result += AttributedString("\n") }
            if let marker = line.marker { result += AttributedString(String(repeating: "  ", count: line.level) + marker + " ") }
            var text = markdown.text(of: line, names)
            if case .heading = line.kind { text.inlinePresentationIntent = .stronglyEmphasized }
            result += text
        }
        // The line opens something itself.
        result.link = nil
        return result
    }
}
