import Foundation
import Testing
@testable import PeopleKit

struct MarkdownTests {
    /// Each part of the text that is shown, with a letter for every style.
    private func spans(_ text: String) -> [String] {
        Markdown(text).lines.flatMap(\.spans).map { span in
            let styles = [(Markdown.Style.bold, "b"), (.italic, "i"), (.struck, "s"), (.code, "c")].filter { span.style.contains($0.0) }.map(\.1).joined()
            return (styles.isEmpty ? "" : styles + ":") + text[span.range] + (span.link.map { " <\($0.absoluteString)>" } ?? "")
        }
    }

    @Test(arguments: [
        ("Allergic to **nuts**, not *seeds*", ["Allergic to ", "b:nuts", ", not ", "i:seeds"]),
        ("__Bold__ and _italic_", ["b:Bold", " and ", "i:italic"]),
        ("***Both***", ["bi:Both"]),
        ("**a *b***", ["b:a ", "bi:b"]),
        ("*a **b***", ["i:a ", "bi:b"]),
        ("*a **b** c*", ["i:a ", "bi:b", "i: c"]),
        ("**un**believable", ["b:un", "believable"]),
        ("~~Tuesday~~ `a*b*c`", ["s:Tuesday", " ", "c:a*b*c"]),
        ("[The *flat*](https://example.com/flat).", ["The  <https://example.com/flat>", "i:flat <https://example.com/flat>", "."]),
        ("See https://example.com/a_b_c, then", ["See ", "https://example.com/a_b_c <https://example.com/a_b_c>", ", then"]),
        ("\\*Not\\*", ["*Not", "*"]),
    ] as [(String, [String])]) func readsFormats(text: String, expected: [String]) { #expect(spans(text) == expected) }

    /// Notes from before have these, and they mean nothing by them.
    @Test(arguments: ["2 * 3 * 4", "5*3*2", "a_name_like_this", "*", "**", "****", "** a **", "~ 5 ~ 6", "[ ]", "[x](y)", "`", "``", "<3 #1", "#1 fan", "-5 degrees", "1.5 km", "24. December: party", "3. Mai",
                      "[a](javascript:alert)", "https://", "*open", "_", "a ** b", "\\"])
    func leavesOtherTextAlone(text: String) {
        #expect(Markdown.plain(text) == text)
        #expect(Markdown(text).lines.map(\.kind) == [.text])
    }

    @Test func readsLines() {
        let text = "# Moving\nTo *Turku*\n\n- Boxes\n  * Books\n1. Keys\n2) Van\n- [ ] Call\n- [x] Pack\n> So she says"
        let lines = Markdown(text).lines
        #expect(lines.map(\.kind) == [.heading(1), .text, .text, .bullet, .bullet, .numbered("1."), .numbered("2)"), .task(isDone: false), .task(isDone: true), .quote])
        #expect(lines.map(\.level) == [0, 0, 0, 0, 1, 0, 0, 0, 0, 0])
        #expect(Markdown.plain(text) == "Moving\nTo Turku\n\n• Boxes\n  • Books\n1. Keys\n2) Van\n☐ Call\n☑ Pack\nSo she says")
    }

    /// "|" is the cursor, and two are the ends of the selection.
    private func edit(_ marked: String) -> MarkdownEdit {
        let parts = marked.split(separator: "|", omittingEmptySubsequences: false).map(String.init), text = parts.joined()
        let start = text.index(text.startIndex, offsetBy: parts[0].count), end = parts.count > 2 ? text.index(start, offsetBy: parts[1].count) : start
        return MarkdownEdit(text, start..<end)
    }

    private func marked(_ edit: MarkdownEdit) -> String {
        let (text, selection) = (edit.text, edit.selection)
        return text[..<selection.lowerBound] + "|" + (selection.isEmpty ? "" : text[selection] + "|") + text[selection.upperBound...]
    }

    @Test(arguments: [
        (.bold, "Allergic to |nuts|.", "Allergic to **|nuts|**."), (.bold, "Allergic to **|nuts|**.", "Allergic to |nuts|."),
        (.bold, "Allergic to |**nuts**|.", "Allergic to |nuts|."), (.bold, "Allergic to| nuts |.", "Allergic to **|nuts|** ."),
        (.italic, "|nuts|", "*|nuts|*"), (.italic, "**|nuts|**", "***|nuts|***"), (.bold, "***|nuts|***", "*|nuts|*"), (.italic, "*|nuts|*", "|nuts|"),
        (.bold, "To |", "To **|**"), (.bold, "To **|**", "To |"), (.italic, "|", "*|*"),
        (.bold, "|- a\n\n- b|", "- **|a**\n\n- **b|**"), (.bold, "- **|a**\n\n- **b|**", "- |a\n\n- b|"),
        (.list, "|", "- |"), (.list, "- |", "|"), (.list, "Bo|oks", "- Bo|oks"), (.list, "- Bo|oks", "Bo|oks"), (.list, "-| Books", "|Books"),
        (.list, "|a\n\nb|\nc", "- |a\n\n- b|\nc"), (.list, "1. a|", "- a|"), (.heading, "Moving|\nTo Turku", "# Moving|\nTo Turku"), (.heading, "## Moving|", "Moving|"),
        (.list, "# Moving|", "- Moving|"),
    ] as [(MarkdownEdit.Format, String, String)]) func buttonsFormat(format: MarkdownEdit.Format, before: String, after: String) {
        #expect(marked(edit(before).toggling(format)) == after)
    }

    @Test(arguments: [
        ("- a|", "- a\n- |"), ("  * a|", "  * a\n  * |"), ("1. a|", "1. a\n2. |"), ("9) a|", "9) a\n10) |"), ("- [x] a|", "- [x] a\n- [ ] |"), ("- a|b", "- a\n- |b"),
        ("- |a", "- \n- |a"), ("- a|b|c", "- a\n- |c"), ("- a|\n- b", "- a\n- |\n- b"),
        // An item without text ends the list.
        ("- a\n- |", "- a\n|"), ("- a\n- |\nb", "- a\n|\nb"),
        ("a|", nil), ("# a|", nil), ("24. December|", nil), ("|- a", nil), ("|", nil), ("- a\n|", nil),
    ] as [(String, String?)]) func returnContinuesAList(before: String, after: String?) { #expect(edit(before).returning().map(marked) == after) }

    /// A text view gets one part to replace, and counts in UTF-16.
    @Test(arguments: ["one |two| three", "😀 café |two|", "😀 cafe\u{301} |👨‍👩‍👧|", "|\u{301}a|", "- a\n- |b|\n\nc", "**|a|** *b*", "aa|a|aa", "|", "- a|"])
    func textViewsGetOneChange(before: String) {
        let old = edit(before), view = MarkdownEdit(old.text, old.selected)
        #expect(view == old)
        for format in MarkdownEdit.Format.allCases {
            var now = view
            for _ in 0..<2 {
                let next = now.toggling(format), (range, new) = next.change(from: now.text)
                #expect((now.text as NSString).replacingCharacters(in: range, with: new) == next.text)
                now = MarkdownEdit(next.text, next.selected)
                #expect(now == next)
            }
            if format == .bold || format == .italic { #expect(now.text == old.text) }
        }
        if let next = view.returning() {
            let (range, new) = next.change(from: view.text)
            #expect((view.text as NSString).replacingCharacters(in: range, with: new) == next.text)
        }
    }

    /// Whatever is typed and pressed, nothing but the marks changes.
    @Test func buttonsKeepTheWords() {
        var random = SeededGenerator(seed: 7)
        let pieces = ["a", "bc", " ", "*", "**", "\n", "- ", "1. ", "# ", "_", "`", "é", "👩‍👩‍👧", "[ ] "]
        func words(_ text: String) -> String { text.filter { $0.isLetter || $0 == "👩‍👩‍👧" } }
        for _ in 0..<3000 {
            let text = (0..<Int.random(in: 0...9, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            let ends = [0, 1].map { _ in Int.random(in: 0...text.count, using: &random) }.sorted().map { text.index(text.startIndex, offsetBy: $0) }
            let edit = MarkdownEdit(text, ends[0]..<ends[1])
            for format in MarkdownEdit.Format.allCases { #expect(words(edit.toggling(format).text) == words(text)) }
            _ = edit.returning()
        }
    }
}

struct ReminderTests {
    private let now = date(2026, 12, 22, 14), store: PeopleStore, ines: EntityID

    init() throws {
        store = try makeStore()
        ines = try store.addPerson(named: "Ines Cardoso")
    }

    private func reminder() throws -> Reminder { try #require(try store.graph().reminders[ines]?.first) }
    private func due(_ day: Date) throws -> [String] { try store.nudges(ines, now: day, calendar: berlin).current.map(\.title) }
    /// As if it was made then, and not while the test runs.
    private func made(_ id: EntityID, _ day: Date) throws { try store.edit(id) { $0.set(Field.createdAt, day) } }

    @Test func withoutATitleItIsAboutTalking() throws {
        try made(store.remind(of: ines, " ", on: date(2027, 1, 12, 15), calendar: berlin), now)
        #expect(try reminder().title == "Talk to Ines" && reminder().date == date(2027, 1, 12, 0))
        #expect(try due(date(2027, 1, 11)).isEmpty)
        #expect(try due(date(2027, 1, 12, 9)) == ["Talk to Ines"])
        let person = try #require(try store.graph().person(ines))
        #expect(try !reminder().isSettled(for: person, by: now))
        try store.addNote("Long call", about: ines, on: date(2027, 1, 10), channel: .phone)
        #expect(try due(date(2027, 1, 12, 9)).isEmpty)
        #expect(try reminder().isSettled(for: person, by: date(2027, 1, 10)))
    }

    @Test func withATitleItStaysUntilItIsDone() throws {
        let id = try store.remind(of: ines, "Ask about the contract", on: date(2027, 1, 12), calendar: berlin)
        try made(id, now)
        try store.addNote("Long call", about: ines, on: date(2027, 1, 10), channel: .phone)
        #expect(try due(date(2027, 1, 12, 9)) == ["Ask about the contract"])
        try store.finish(id, at: date(2027, 1, 12, 9))
        #expect(try due(date(2027, 1, 12, 10)).isEmpty)
    }

    /// Nobody can talk to them, but a day to think of them still comes.
    @Test func someoneWhoDied() throws {
        try made(store.remind(of: ines, on: date(2027, 1, 12), calendar: berlin), now)
        try store.edit(ines) { $0.set(Field.deathday, "2026-12-30") }
        #expect(try due(date(2027, 1, 12, 9)).isEmpty)
        try made(store.remind(of: ines, on: date(2027, 1, 14), calendar: berlin), now)
        #expect(try due(date(2027, 1, 14, 9)) == ["Think of Ines"])
    }

    @Test func itCanChange() throws {
        try made(store.remind(of: ines, on: date(2027, 1, 12), calendar: berlin), now)
        try store.setReminder(reminder(), "Ask about the contract", on: date(2027, 1, 12), calendar: berlin)
        #expect(try reminder().title == "Ask about the contract" && reminder().source == nil)
        try store.setReminder(reminder(), "", on: date(2027, 1, 14, 9), calendar: berlin)
        #expect(try reminder().title == "Talk to Ines" && reminder().source == Reminder.talk && reminder().date == date(2027, 1, 14, 0))
        #expect(try store.entities.records(.reminder).count == 1)
    }

    /// Put off for good from one day, it still comes on another.
    @Test func anotherDayIsANewStart() throws {
        try made(store.remind(of: ines, "Ask about the contract", on: date(2027, 1, 12), calendar: berlin), now)
        let nudge = try #require(try store.nudges(ines, now: date(2027, 1, 12, 9), calendar: berlin).current.first)
        try store.dismiss(nudge)
        #expect(try due(date(2027, 1, 20)).isEmpty)
        try store.setReminder(reminder(), "Ask about the lease", on: date(2027, 1, 12), calendar: berlin)
        #expect(try due(date(2027, 1, 20)).isEmpty)
        try store.setReminder(reminder(), "Ask about the lease", on: date(2027, 1, 18), calendar: berlin)
        #expect(try due(date(2027, 1, 20)) == ["Ask about the lease"])
    }

    @Test func listsShowNotesWithoutTheirMarks() throws {
        let text = "Lunch with **Ines**\n- Pick up the *sea chart* tomorrow"
        try store.addNote(text, about: ines, on: now, channel: .inPerson)
        let plain = "Lunch with Ines\n• Pick up the sea chart tomorrow"
        #expect(try store.graph().allNotes.map(\.text) == [text])
        #expect(try store.timeline(.person(ines), now: now).entries.map(\.detail) == [plain])
        #expect(try store.lastContact(ines, now: now)?.headline == plain)
        #expect(try store.search("the sea chart", now: now).notes.map(\.text) == [plain])
        #expect(try store.timeline(.person(ines), matching: "the sea chart", now: now).entries.count == 1)
        let reading = try store.noteReader(now: now, calendar: berlin).read(text)
        #expect(reading.mentions.map(\.people) == [[ines]] && reading.channel == .inPerson)
        #expect(reading.days.map(\.title) == ["Pick up the sea chart"])
    }
}
