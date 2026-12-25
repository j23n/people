import PeopleKit
import SwiftUI

/// The field for a note's text. It reads along, and keeps what was written in
/// case the app is stopped.
struct NoteField: View {
    @Bindable var draft: NoteDraft
    let prompt: String
    @Binding var isWriting: Bool
    @Environment(AppModel.self) private var model

    static let size: CGFloat = Theme.fit(19, iPad: 17, mac: 14)
    static let lineSpacing: CGFloat = Theme.fit(4, iPad: 3, mac: 2)

    var body: some View {
        NoteEditor(draft: draft, text: draft.text, prompt: prompt, isWriting: $isWriting).id(draft.id)
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text(prompt).font(.system(size: Self.size)).foregroundStyle(Theme.muted)
                        // Where the editor starts its own text.
                        .padding(.leading, 5).padding(.top, AppModel.isMac ? 0 : 8).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            // The page's edge, not the editor's own.
            .padding(.leading, -5)
            .onChange(of: draft.text, initial: true) { draft.read(with: model.noteReader) }
            .task(id: draft.changedAt) {
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { model.keepDrafts() }
            }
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
        Button { draft.editor?.format(format) } label: {
            Image(systemName: symbol).font(.system(size: Theme.fit(17, iPad: 16, mac: 13), weight: .medium)).foregroundStyle(Theme.muted).frame(width: Self.size, height: Self.size).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
        .keyboardShortcut(key, modifiers: format == .bold || format == .italic ? .command : [.command, .shift])
    }
}
