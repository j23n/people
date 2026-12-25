import PeopleKit
import SwiftUI

/// The field for a note's text. It reads along, goes on with lists, and keeps
/// what was written in case the app is stopped.
///
/// It shows the text as it is typed. Coloring it meanwhile would interrupt
/// accents that take two keys, and put steps of its own into Undo.
struct NoteField: View {
    @Bindable var draft: NoteDraft
    let prompt: String
    @Environment(AppModel.self) private var model

    static let size: CGFloat = Theme.fit(19, iPad: 17, mac: 14)

    var body: some View {
        TextEditor(text: $draft.text, selection: $draft.selection)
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
            .onChange(of: draft.text, initial: true) { old, new in
                draft.read(with: model.noteReader)
                // Only what was typed goes on with a list, and not what was
                // pasted or taken back. The cursor moves right after the text.
                if new.utf16.count == old.utf16.count + 1 { Task { draft.continueList(in: new) } }
            }
            .task(id: draft.changedAt) {
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { model.keepDrafts() }
            }
    }
}

extension NoteDraft {
    /// Adds a format to what is selected, or takes it off.
    func format(_ format: MarkdownEdit.Format) { apply(edit.toggling(format)) }

    /// Starts the next item of a list after Return, unless the text has
    /// changed again since.
    fileprivate func continueList(in typed: String) {
        guard typed == text, selection != nil, let edit = edit.continuingList() else { return }
        apply(edit)
    }

    /// The text and what is selected in it, which is its end before anything was.
    private var edit: MarkdownEdit {
        let end = text.endIndex..<text.endIndex
        guard case let .selection(range)? = selection?.indices, range.upperBound <= text.endIndex else { return MarkdownEdit(text, end) }
        // The editor's own text may count in other units.
        return MarkdownEdit(text, Range(NSRange(range, in: text), in: text) ?? end)
    }

    private func apply(_ edit: MarkdownEdit) {
        guard edit.text != text else { return }
        text = edit.text
        selection = edit.selection.isEmpty ? TextSelection(insertionPoint: edit.selection.lowerBound) : TextSelection(range: edit.selection)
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
