import PeopleKit
import SwiftUI

/// The field for a note's text. It reads along, shows formats as they are
/// typed, and keeps what was written in case the app is stopped.
///
/// What is typed is the note: the field only colors it.
struct NoteField: View {
    @Bindable var draft: NoteDraft
    let prompt: String
    @Environment(AppModel.self) private var model

    static let size: CGFloat = Theme.fit(19, iPad: 17, mac: 14)

    var body: some View {
        TextEditor(text: $draft.shown, selection: $draft.selection)
            .font(.system(size: Self.size)).lineSpacing(Theme.fit(4, iPad: 3, mac: 2)).scrollContentBackground(.hidden)
            // Some Macs always show a scroll bar, also next to nothing.
            .scrollIndicators(draft.text.isEmpty ? .never : .automatic)
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text(prompt).font(.system(size: Self.size)).foregroundStyle(Theme.muted)
                        // Where the editor starts its own text.
                        .padding(.leading, 5).padding(.top, AppModel.isMac ? 0 : 8).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            // The page's edge, not the editor's own.
            .padding(.leading, -5)
            .accessibilityLabel(prompt)
            .onChange(of: draft.shown) { draft.takeShown() }
            .onChange(of: draft.text, initial: true) { draft.read(with: model.noteReader) }
            .task(id: draft.changedAt) {
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { model.keepDrafts() }
            }
    }

    /// A text as the field shows it, with the marks of its formats in grey.
    static func styled(_ text: String) -> AttributedString {
        var result = AttributedString()
        func add(_ range: Range<String.Index>, _ style: Markdown.Style = [], isMark: Bool = false, isHeading: Bool = false, isLink: Bool = false) {
            guard !range.isEmpty else { return }
            var part = AttributedString(text[range])
            if isMark { part.foregroundColor = Theme.muted } else if isLink { part.foregroundColor = Theme.accent }
            if !style.isEmpty || isHeading {
                let font = Font.system(size: size, weight: style.contains(.bold) || isHeading ? .bold : nil, design: style.contains(.code) ? .monospaced : .rounded)
                part.font = style.contains(.italic) ? font.italic() : font
            }
            if style.contains(.struck) { part.strikethroughStyle = .single }
            result += part
        }
        var last = text.startIndex
        for line in Markdown(text).lines {
            let isHeading = if case .heading = line.kind { true } else { false }
            for span in line.spans {
                add(last..<span.range.lowerBound, isMark: true)
                add(span.range, span.style, isHeading: isHeading, isLink: span.link != nil)
                last = span.range.upperBound
            }
            add(last..<line.range.upperBound, isMark: true)
            // The line's end looks like nothing, whatever is before it.
            let next = line.range.upperBound < text.endIndex ? text.index(after: line.range.upperBound) : text.endIndex
            add(line.range.upperBound..<next)
            last = next
        }
        return result
    }
}

extension NoteDraft {
    /// Takes what was typed, and shows its formats.
    func takeShown() {
        let new = String(shown.characters)
        guard new != text else { return }
        // Only what was typed goes on with a list, and not what was pasted or deleted.
        let isReturn = new.count == text.count + 1
        text = new
        if isReturn, let edit = edit, let more = edit.continuingList() { apply(more) } else { style() }
    }

    /// Adds a format to what is selected, or takes it off.
    func format(_ format: MarkdownEdit.Format) { if let edit { apply(edit.toggling(format)) } }

    /// The text and what is selected in it.
    private var edit: MarkdownEdit? {
        func index(_ index: AttributedString.Index) -> String.Index { text.index(text.startIndex, offsetBy: shown.characters.distance(from: shown.startIndex, to: index)) }
        guard shown.characters.count == text.count else { return nil }
        switch selection.indices(in: shown) {
        case let .insertionPoint(cursor): return MarkdownEdit(text, index(cursor)..<index(cursor))
        case let .ranges(ranges):
            guard let first = ranges.ranges.first, let last = ranges.ranges.last else { return nil }
            return MarkdownEdit(text, index(first.lowerBound)..<index(last.upperBound))
        }
    }

    private func apply(_ edit: MarkdownEdit) {
        guard edit.text != text else { return }
        text = edit.text
        let new = NoteField.styled(edit.text)
        func index(_ index: String.Index) -> AttributedString.Index { new.characters.index(new.startIndex, offsetBy: edit.text.distance(from: edit.text.startIndex, to: index)) }
        let (start, end) = (index(edit.selection.lowerBound), index(edit.selection.upperBound))
        shown = new
        selection = start == end ? AttributedTextSelection(insertionPoint: start) : AttributedTextSelection(range: start..<end)
    }

    /// Changes only how the text looks. Without a difference nothing is
    /// written, so that typing accents and other scripts isn't interrupted.
    private func style() {
        let new = NoteField.styled(text)
        guard !shown.looksLike(new) else { return }
        shown.transform(updating: &selection) { shown in
            var index = shown.startIndex
            for run in new.runs {
                let end = shown.characters.index(index, offsetBy: new.characters.distance(from: run.range.lowerBound, to: run.range.upperBound))
                shown[index..<end].font = run.font
                shown[index..<end].foregroundColor = run.foregroundColor
                shown[index..<end].strikethroughStyle = run.strikethroughStyle
                index = end
            }
        }
    }
}

private extension AttributedString {
    /// Whether the formats are the same, whatever else the editor adds.
    func looksLike(_ other: AttributedString) -> Bool {
        struct Look: Equatable { var length: Int; var font: Font?, color: Color?, strike: Text.LineStyle? }
        func looks(_ text: AttributedString) -> [Look] {
            var result: [Look] = []
            for run in text.runs {
                let look = Look(length: text.characters.distance(from: run.range.lowerBound, to: run.range.upperBound), font: run.font, color: run.foregroundColor, strike: run.strikethroughStyle)
                if let last = result.last, last.font == look.font, last.color == look.color, last.strike == look.strike { result[result.count - 1].length += look.length } else { result.append(look) }
            }
            return result
        }
        return looks(self) == looks(other)
    }
}

/// Below a note that is being written: formats, and a reminder of your own.
struct NoteBar: View {
    @Bindable var draft: NoteDraft
    @State private var isAdding = false

    private static let size: CGFloat = Theme.fit(40, iPad: 36, mac: 26)

    var body: some View {
        HStack(spacing: Theme.fit(2, iPad: 2, mac: 1)) {
            button("Bold", "bold", .bold, "b")
            button("Italic", "italic", .italic, "i")
            button("Heading", "textformat.size", .heading, "t")
            button("List", "list.bullet", .list, "l")
            Spacer(minLength: 8)
            Button("Remind me", systemImage: "bell") { isAdding = true }.buttonStyle(.pill(.quiet)).help("Reminds you on a day you pick")
        }
        .sheet(isPresented: $isAdding) { ReminderEditor(about: draft.guests.map(\.id)) { draft.add($0) } }
    }

    private func button(_ title: String, _ symbol: String, _ format: MarkdownEdit.Format, _ key: KeyEquivalent) -> some View {
        Button { draft.format(format) } label: {
            Image(systemName: symbol).font(.system(size: Theme.fit(17, iPad: 16, mac: 13), weight: .medium)).foregroundStyle(Theme.muted).frame(width: Self.size, height: Self.size).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
        .keyboardShortcut(key, modifiers: format == .bold || format == .italic ? .command : [.command, .shift])
    }
}
