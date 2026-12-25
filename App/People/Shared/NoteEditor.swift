import PeopleKit
import SwiftUI

/// The text view for a note. It shows the text as it is typed, with its marks.
///
/// SwiftUI's `TextEditor` takes a change from a button only as a whole new
/// text, and Undo then garbles it. Here the system's text view makes the
/// change itself, so Undo takes it back in one step.
struct NoteEditor {
    let draft: NoteDraft
    /// What the draft says now.
    let text: String
    let prompt: String
    /// Set to true, it puts the cursor in the text.
    @Binding var isWriting: Bool

    func makeCoordinator() -> Coordinator { Coordinator(draft) }

    /// The font, the color and the space between lines.
    private static var attributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = NoteField.lineSpacing
        #if os(macOS)
        return [.font: NSFont.systemFont(ofSize: NoteField.size), .foregroundColor: NSColor(Theme.ink), .paragraphStyle: style]
        #else
        return [.font: UIFont.systemFont(ofSize: NoteField.size), .foregroundColor: UIColor(Theme.ink), .paragraphStyle: style]
        #endif
    }

    /// Changes the text for the buttons and for Return, and says what was typed.
    final class Coordinator: NSObject {
        private let draft: NoteDraft
        fileprivate var isWriting: Binding<Bool>?
        /// Whether the cursor still has to go into the text.
        private var isWaiting = false
        private var wasWriting = false
        fileprivate weak var view: NoteTextView?
        #if os(macOS)
        /// Its own, so that nothing of a closed note stays in the window's.
        private let undoManager = UndoManager()
        #endif

        fileprivate init(_ draft: NoteDraft) { self.draft = draft }

        /// Adds a format to what is selected, or takes it off.
        func format(_ format: MarkdownEdit.Format) {
            guard let view else { return }
            // What is still being composed counts as typed.
            #if os(macOS)
            if view.hasMarkedText() { view.unmarkText() }
            #else
            if view.markedTextRange != nil { view.unmarkText() }
            #endif
            apply(edit(in: view).toggling(format), to: view)
        }

        /// Puts the cursor in the text once that is asked for. The view may not
        /// be in a window yet.
        fileprivate func focus(_ asked: Bool) {
            if asked, !wasWriting { isWaiting = true }
            wasWriting = asked
            focusIfWaiting()
        }

        fileprivate func focusIfWaiting() {
            guard isWaiting, let view, view.window != nil else { return }
            isWaiting = false
            // Not while SwiftUI updates its views.
            Task {
                #if os(macOS)
                view.window?.makeFirstResponder(view)
                #else
                view.becomeFirstResponder()
                #endif
            }
        }

        fileprivate func say(isWriting now: Bool) {
            Task { if isWriting?.wrappedValue != now { isWriting?.wrappedValue = now } }
        }
    }
}

#if os(macOS)
/// Says when the cursor comes and goes. The delegate only hears of it once
/// something was typed.
final class NoteTextView: NSTextView {
    fileprivate weak var coordinator: NoteEditor.Coordinator?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        coordinator?.focusIfWaiting()
    }

    override func becomeFirstResponder() -> Bool {
        let isFirst = super.becomeFirstResponder()
        if isFirst { coordinator?.say(isWriting: true) }
        return isFirst
    }

    override func resignFirstResponder() -> Bool {
        let isGone = super.resignFirstResponder()
        if isGone { coordinator?.say(isWriting: false) }
        return isGone
    }
}

/// A click below the text also starts writing.
private final class NoteScrollView: NSScrollView {
    override func mouseDown(with event: NSEvent) {
        if let documentView { window?.makeFirstResponder(documentView) } else { super.mouseDown(with: event) }
    }
}

extension NoteEditor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NoteScrollView(), view = NoteTextView(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = view
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = .zero
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.usesFontPanel = false
        view.allowsUndo = true
        view.typingAttributes = Self.attributes
        view.defaultParagraphStyle = Self.attributes[.paragraphStyle] as? NSParagraphStyle
        view.setAccessibilityLabel(prompt)
        view.delegate = context.coordinator
        view.coordinator = context.coordinator
        context.coordinator.view = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = context.coordinator.view else { return }
        draft.editor = context.coordinator
        context.coordinator.isWriting = $isWriting
        if view.string != text {
            view.string = text
            view.textStorage?.setAttributes(Self.attributes, range: NSRange(location: 0, length: view.string.utf16.count))
            view.typingAttributes = Self.attributes
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            view.undoManager?.removeAllActions()
        }
        context.coordinator.focus(isWriting)
    }
}

extension NoteEditor.Coordinator: NSTextViewDelegate {
    private func edit(in view: NSTextView) -> MarkdownEdit { MarkdownEdit(view.string, view.selectedRange()) }

    private func apply(_ edit: MarkdownEdit, to view: NSTextView) {
        let (range, new) = edit.change(from: view.string)
        guard range.length > 0 || !new.isEmpty else { return }
        // A step of its own for Undo, apart from what was typed before and after.
        view.breakUndoCoalescing()
        view.insertText(new, replacementRange: range)
        view.breakUndoCoalescing()
        view.setSelectedRange(edit.selected)
    }

    func textDidChange(_ notification: Notification) {
        guard let view else { return }
        var text = view.string
        text.makeContiguousUTF8()
        draft.text = text
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText(), let edit = edit(in: textView).returning() else { return false }
        apply(edit, to: textView)
        textView.scrollRangeToVisible(textView.selectedRange())
        return true
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undoManager }
}
#else
final class NoteTextView: UITextView {
    fileprivate weak var coordinator: NoteEditor.Coordinator?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        coordinator?.focusIfWaiting()
    }
}

extension NoteEditor: UIViewRepresentable {
    func makeUIView(context: Context) -> NoteTextView {
        let view = NoteTextView(frame: .zero)
        view.backgroundColor = .clear
        view.tintColor = UIColor(Theme.accent)
        view.typingAttributes = Self.attributes
        view.accessibilityLabel = prompt
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.delegate = context.coordinator
        view.coordinator = context.coordinator
        context.coordinator.view = view
        return view
    }

    func updateUIView(_ view: NoteTextView, context: Context) {
        draft.editor = context.coordinator
        context.coordinator.isWriting = $isWriting
        if view.text != text {
            view.attributedText = NSAttributedString(string: text, attributes: Self.attributes)
            view.typingAttributes = Self.attributes
            view.selectedRange = NSRange(location: text.utf16.count, length: 0)
            view.undoManager?.removeAllActions()
        }
        context.coordinator.focus(isWriting)
    }
}

extension NoteEditor.Coordinator: UITextViewDelegate {
    private func edit(in view: UITextView) -> MarkdownEdit { MarkdownEdit(view.text, view.selectedRange) }

    private func apply(_ edit: MarkdownEdit, to view: UITextView) {
        let (range, new) = edit.change(from: view.text)
        guard range.length > 0 || !new.isEmpty,
              let start = view.position(from: view.beginningOfDocument, offset: range.location),
              let end = view.position(from: start, offset: range.length), let part = view.textRange(from: start, to: end) else { return }
        view.replace(part, withText: new)
        view.selectedRange = edit.selected
        // The view doesn't say so itself for every change from outside.
        textViewDidChange(view)
    }

    func textViewDidChange(_ textView: UITextView) {
        var text: String = textView.text
        text.makeContiguousUTF8()
        draft.text = text
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard text == "\n", textView.markedTextRange == nil, let edit = MarkdownEdit(textView.text, range).returning() else { return true }
        apply(edit, to: textView)
        textView.scrollRangeToVisible(textView.selectedRange)
        return false
    }

    func textViewDidBeginEditing(_ textView: UITextView) { say(isWriting: true) }
    func textViewDidEndEditing(_ textView: UITextView) { say(isWriting: false) }
}
#endif
