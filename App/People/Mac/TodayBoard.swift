#if os(macOS)
import PeopleKit
import SwiftUI

/// Today on the Mac: whom you see, with what you wrote about them, and beside
/// that whom to get in touch with and what is coming up for everyone.
struct TodayBoard: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var showsAllNews = false

    /// How wide the page gets.
    private static let widest: CGFloat = 1240
    private static let newsAtFirst = 8

    var body: some View {
        let daily = model.daily, plan = model.plan
        if model.people.isEmpty, daily.seeing.isEmpty, daily.next.isEmpty {
            VStack(spacing: 10) {
                sync
                NobodyToday()
            }.padding(Theme.margin).frame(maxWidth: .infinity)
        } else {
            GeometryReader { space in
                let width = min(space.size.width, Self.widest) - 2 * Theme.margin, isWide = width >= 900
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header(isWide: isWide)
                        sync
                        if width >= 620 {
                            HStack(alignment: .top, spacing: isWide ? 32 : 22) {
                                day(daily, plan, isNarrow: !isWide).frame(maxWidth: .infinity)
                                beside(daily, plan, isNarrow: !isWide).frame(width: isWide ? 320 : 240)
                            }
                        } else {
                            day(daily, plan, isNarrow: true)
                            beside(daily, plan, isNarrow: false)
                        }
                    }
                    .frame(width: max(0, width), alignment: .leading)
                    .pagePadding().frame(maxWidth: .infinity)
                    .animation(.snappy, value: daily.picks.map(\.state))
                }
            }
        }
    }

    private func header(isWide: Bool) -> some View {
        HStack(spacing: 14) {
            PageTitle(title: model.phrases.weekdayName(model.now), subtitle: model.phrases.long(model.now), isOnOneLine: true)
            if isWide {
                Button { model.write() } label: {
                    Label { Text("Write a note").foregroundStyle(Theme.muted) } icon: { Image(systemName: "pencil").foregroundStyle(Hue.plum.ink) }
                        .font(.system(size: Theme.text)).padding(.horizontal, 14).frame(width: 190, height: 32, alignment: .leading)
                        .background(Theme.card, in: .capsule).overlay { Capsule().strokeBorder(Theme.line) }.contentShape(.capsule)
                }.buttonStyle(.plain)
            } else { PenButton() }
        }
    }

    @ViewBuilder private var sync: some View {
        SyncOfferView(model: model.syncModel)
        SyncProgressView(model: model.syncModel)
    }

    // MARK: The day

    private func day(_ daily: Daily, _ plan: DayPlan, isNarrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.missingNotes.reversed()) { nudge in
                let (day, time) = when(nudge.date)
                Slot(title: day, detail: time, isOnCard: false) { MissingNote(nudge: nudge, isNarrow: isNarrow) }
            }
            ForEach(plan.meetings) { meeting in slot(meeting) }
            if plan.isFree {
                ForEach(daily.picks) { pick in
                    if let person = model.graph.person(pick.id) {
                        Slot(title: pick.id == daily.picks.first?.id ? "Any time" : "") { PickCard(pick: pick, person: person, lines: plan.lines[pick.id] ?? []) }
                    }
                }
                if daily.picks.isEmpty { Slot(title: "Any time") { nobody } }
            } else if plan.meetings.isEmpty {
                Slot(title: "Today", isOnCard: false) { Text("Nobody else to see").foregroundStyle(Theme.muted) }
            }
            ForEach(plan.next) { meeting in
                slot(meeting, day: meeting.id == plan.next.first?.id ? model.phrases.ahead(meeting.event.date) : nil)
            }
        }
    }

    private func slot(_ meeting: DayPlan.Meeting, day: String? = nil) -> some View {
        let event = meeting.event, time = event.isAllDay ? "All day" : model.phrases.time(event.date)
        return Slot(title: day ?? time, detail: day == nil ? model.phrases.length(of: event) : time) { MeetingCard(meeting: meeting) }
    }

    /// "Yesterday" and "2:00 PM", or only the time for today.
    private func when(_ date: Date) -> (String, String?) {
        let time = model.phrases.time(date)
        return switch model.phrases.days(from: date, to: model.now) {
        case ..<1: (time, nil)
        case 1: ("Yesterday", time)
        default: (model.phrases.weekdayName(date), time)
        }
    }

    /// No one to get in touch with.
    private var nobody: some View {
        let isUnplaced = model.toPlace > 0 && !model.graph.people.values.contains { $0.intervalDays != nil }
        return HStack(spacing: 14) {
            TwoLines(title: "Nobody to get in touch with today", detail: isUnplaced ? "Say how close people are, and the app reminds you" : "").frame(maxWidth: .infinity, alignment: .leading)
            if isUnplaced { Button("Start with \(model.toPlace) people") { model.isPlacing = true }.buttonStyle(.pill()) }
        }.font(.system(size: Theme.text))
    }

    // MARK: Beside it

    private func beside(_ daily: Daily, _ plan: DayPlan, isNarrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            if !plan.isFree, !daily.picks.isEmpty {
                section("Get in touch", count(daily)) {
                    ForEach(daily.picks) { pick in
                        if let person = model.graph.person(pick.id) {
                            PickRow(pick: pick, person: person, lines: plan.lines[pick.id] ?? [], isNarrow: isNarrow)
                            if pick.id != daily.picks.last?.id { Theme.line.frame(height: 1) }
                        }
                    }
                }
            }
            if !daily.waiting.isEmpty {
                section("Also today") { ForEach(daily.waiting) { nudge in WaitingRow(nudge: nudge) { navigator.open(.person(nudge.person)) } } }
            }
            if !plan.news.isEmpty {
                let shown = showsAllNews ? plan.news : Array(plan.news.prefix(Self.newsAtFirst)), more = plan.news.count - shown.count
                section("Coming up for them") {
                    ForEach(shown) { NewsRow(news: $0) }
                    if plan.news.count > Self.newsAtFirst {
                        Button(showsAllNews ? "Show less" : "\(more) more") { showsAllNews.toggle() }.buttonStyle(.plain).font(.system(size: Theme.small, weight: .semibold)).foregroundStyle(Theme.accent).padding(.top, 5)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func count(_ daily: Daily) -> String {
        daily.doneCount > 0 ? "\(daily.doneCount) of \(daily.picks.count) done" : "\(daily.picks.count) \(daily.picks.count == 1 ? "person" : "people")"
    }

    private func section(_ title: String, _ detail: String = "", @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                if !detail.isEmpty { Text(detail).font(.system(size: Theme.small)).foregroundStyle(Theme.muted) }
            }.lineLimit(1).padding(.bottom, 4)
            content()
        }
    }
}

/// A part of the day, with its time beside it.
private struct Slot<Content: View>: View {
    let title: String
    var detail: String?
    var isOnCard = true
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .trailing, spacing: 1) {
                Text(title).font(.system(size: Theme.text, weight: .bold)).foregroundStyle(Theme.ink)
                if let detail { Text(detail).font(.system(size: Theme.small)).foregroundStyle(Theme.muted) }
            }.lineLimit(1).minimumScaleFactor(0.8).frame(width: 72, alignment: .trailing).padding(.top, isOnCard ? 15 : 3)
            if isOnCard {
                content.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 14).onCard(radius: 16)
            } else {
                content.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 16).padding(.vertical, 3)
            }
        }.accessibilityElement(children: .contain)
    }
}

// MARK: Whom you see

private struct MeetingCard: View {
    let meeting: DayPlan.Meeting
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    private var event: Event { meeting.event }
    private var people: [Person] { event.people.compactMap { model.graph.person($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if people.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        who
                        Spacer(minLength: 0)
                        HStack(spacing: 6) {
                            choices
                            someoneElse
                        }
                    }
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 10) {
                            who
                            Spacer(minLength: 0)
                            someoneElse
                        }
                        Flow(spacing: 6) { choices }
                    }
                }
            } else {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 11) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 14) {
                                who
                                Spacer(minLength: 0)
                                birthday
                            }
                            VStack(alignment: .leading, spacing: 9) {
                                who
                                birthday
                            }
                        }
                        Lines(lines: meeting.lines, about: people)
                    }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityHint("Opens their page")
                if !event.suggestions.isEmpty { EventQuestion(event: event) }
            }
        }.contextMenu { Button("Who is there", systemImage: "person.2") { navigator.event = OpenedEvent(id: event.id) } }
    }

    private func open() { if let first = people.first { navigator.open(.person(first.id)) } else { navigator.event = OpenedEvent(id: event.id) } }

    private var who: some View {
        HStack(spacing: 14) {
            if people.isEmpty { NobodyYet(size: 46) } else {
                HStack(spacing: -12) {
                    ForEach(people.prefix(3)) { RingAvatar($0, in: model, size: 46, track: Theme.line).background(Theme.card, in: .circle) }
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(.system(size: 16, weight: .bold)).tracking(-0.2).foregroundStyle(Theme.ink).lineLimit(2)
                if !detail.isEmpty { Text(detail).font(.system(size: Theme.text)).foregroundStyle(Theme.muted).lineLimit(1) }
            }.multilineTextAlignment(.leading)
        }
    }

    private var detail: String {
        // The title has the name of a single one, or their picture says it.
        let names = people.count > 1 ? people.map(\.firstName).formatted(.list(type: .and)) : nil
        let question = people.isEmpty ? event.suggestions.first.map(model.question) : nil
        return [names, event.place.map { question == nil ? $0 : "\($0)." }].compactMap { $0 }.joined(separator: ", ") + (question.map { (event.place == nil ? "" : " ") + $0 } ?? "")
    }

    @ViewBuilder private var birthday: some View {
        if let birthday = meeting.birthday {
            let hue = Theme.hue(birthday.person)
            Text(model.phrases.soon(birthday)).font(.system(size: Theme.small, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(hue.ink).padding(.horizontal, 10).frame(height: 24).background(hue.tint, in: .capsule)
        }
    }

    /// The people the title may mean.
    @ViewBuilder private var choices: some View {
        ForEach(event.suggestions.first ?? [], id: \.self) { id in
            if let person = model.graph.person(id) {
                Button { model.confirm(id, at: event) } label: {
                    HStack(spacing: 7) {
                        Avatar(person, size: 22)
                        Text(person.name)
                    }
                }.buttonStyle(PillStyle(weight: .tinted(Theme.hue(id)), padding: 9, height: 32)).fixedSize().accessibilityLabel("Add \(person.name)")
            }
        }
    }

    private var someoneElse: some View {
        Button("Someone else", systemImage: "plus") { navigator.event = OpenedEvent(id: event.id) }.labelStyle(.iconOnly)
            .buttonStyle(PillStyle(weight: .quiet, padding: 10, height: 32)).help("Someone else")
    }
}

/// What to have in mind, in the words it was written in.
private struct Lines: View {
    let lines: [DayPlan.Line]
    /// Whose lines they are. One about someone else, or about one of several
    /// people, says so.
    let about: [Person]
    @Environment(AppModel.self) private var model

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Theme.line.frame(height: 1).padding(.bottom, 3)
                ForEach(lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        text(line).font(.system(size: 14)).foregroundStyle(Theme.ink).lineLimit(3).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        Text(when(line)).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
                    }.accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func text(_ line: DayPlan.Line) -> Text {
        let said = Text(line.kind == .message ? "“\(line.words)”" : line.words)
        guard about.count > 1 || line.person != about.first?.id, let person = model.graph.person(line.person) else { return said }
        return Text("\(Text(person.firstName).fontWeight(.semibold))  \(said)")
    }

    private func when(_ line: DayPlan.Line) -> String {
        guard let date = line.date else { return "Good to know" }
        return switch model.phrases.days(from: date, to: model.now) {
        case ..<1: line.kind == .message ? model.phrases.time(date) : "Today"
        case 1: "Yesterday"
        case ..<7: model.phrases.weekdayName(date)
        default: model.phrases.longDated(date)
        }
    }
}

private extension DayPlan.Line {
    /// The text in one paragraph.
    var words: String { text.replacingOccurrences(of: "\n", with: " ") }
}

/// A meeting that nothing was written about, with a field for it.
private struct MissingNote: View {
    let nudge: Nudge
    let isNarrow: Bool
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        if let person = model.graph.person(nudge.person) {
            let names = model.draft(about: nudge).pinned.compactMap { model.graph.person($0)?.name }.formatted(.list(type: .and))
            HStack(spacing: 12) {
                Button { navigator.open(.person(person.id)) } label: {
                    HStack(spacing: 11) {
                        RingAvatar(person, in: model, size: 34)
                        TwoLines(title: model.title(of: nudge), detail: names).lineLimit(1).font(.system(size: Theme.text))
                    }.contentShape(.rect)
                }.buttonStyle(.plain).layoutPriority(1).accessibilityHint("Opens their page")
                if isWritingSomethingElse { Button("Write") { model.write(about: nudge) }.buttonStyle(.pill(.quiet)) } else { field }
            }
            .contextMenu { Button("Nothing to write", systemImage: "xmark") { model.dismiss(meeting: nudge) } }
            .task(id: draft?.changedAt) {
                guard draft != nil else { return }
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { model.keepDrafts() }
            }
            .onDisappear { if draft != nil { model.keepDrafts() } }
        }
    }

    /// What is being written here. Their own page shows it as well.
    private var draft: NoteDraft? {
        model.drafts[nudge.person].flatMap { $0.occasion == .meeting(model.title(of: nudge)) && $0.date == nudge.date ? $0 : nil }
    }

    private var isWritingSomethingElse: Bool { model.drafts[nudge.person] != nil && draft == nil }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil").font(.system(size: 12, weight: .semibold)).foregroundStyle(Hue.plum.ink).accessibilityHidden(true)
            TextField(isNarrow ? "Write a note" : "What do you want to remember?", text: .init(get: { draft?.text ?? "" }, set: { write($0) }), axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...5).font(.system(size: Theme.text)).foregroundStyle(Theme.ink).onSubmit(save)
            if draft?.isReady == true { Button("Save", action: save).buttonStyle(PillStyle(padding: 10, height: 22)) }
        }
        .padding(.leading, 13).padding(.trailing, 6).padding(.vertical, 5).frame(minHeight: 32)
        .background(Theme.card, in: .rect(cornerRadius: 16)).overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line) }
    }

    private func write(_ text: String) {
        if let draft {
            draft.text = text
            draft.read(with: model.noteReader)
            if !draft.hasSomethingToKeep { model.forget(draft) }
        } else if !text.isEmpty {
            let draft = model.draft(about: nudge)
            draft.text = text
            draft.read(with: model.noteReader)
            model.drafts[nudge.person] = draft
        }
    }

    private func save() { if let draft, draft.isReady { model.save(draft) } }
}

// MARK: Whom to get in touch with

/// On a day without meetings, as a part of it.
private struct PickCard: View {
    let pick: Daily.Pick
    let person: Person
    let lines: [DayPlan.Line]
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var sheet: PersonSheet?

    var body: some View {
        if pick.state == .open {
            VStack(alignment: .leading, spacing: 11) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        who
                        Spacer(minLength: 0)
                        buttons
                    }
                    VStack(alignment: .leading, spacing: 11) {
                        who
                        buttons
                    }
                }
                Lines(lines: lines, about: [person])
                OthersToWriteTo(nudge: pick.nudge)
                if model.opened.flatMap({ model.graph.resolve($0.person) }) == person.id { ReachOutcome(person: person).environment(\.isInColumn, true).frame(maxWidth: 360) }
            }.modifier(PersonSheets(sheet: $sheet, person: person))
        } else { SettledPick(pick: pick, person: person, size: 46) }
    }

    private var who: some View {
        Button { navigator.open(.person(person.id)) } label: {
            HStack(spacing: 14) {
                RingAvatar(person, in: model, size: 46)
                VStack(alignment: .leading, spacing: 1) {
                    Text(person.name).font(.system(size: 16, weight: .bold)).tracking(-0.2).foregroundStyle(Theme.ink)
                    Text(model.phrases.reasons(pick.nudge, person).why).font(.system(size: Theme.text)).foregroundStyle(Theme.muted)
                }.lineLimit(1)
            }.contentShape(.rect)
        }.buttonStyle(.plain).accessibilityHint("Opens their page")
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            NudgeButtons(nudge: pick.nudge, person: person, sheet: $sheet, fills: false, isOnColor: false, padding: 11, height: 28)
            NotToday(nudge: pick.nudge).padding(.leading, 6)
        }.fixedSize()
    }
}

/// Beside the day.
private struct PickRow: View {
    let pick: Daily.Pick
    let person: Person
    let lines: [DayPlan.Line]
    let isNarrow: Bool
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var sheet: PersonSheet?

    var body: some View {
        Group { if pick.state == .open { open } else { SettledPick(pick: pick, person: person, size: 40) } }.padding(.vertical, 12)
    }

    private var open: some View {
        let (first, second) = words
        return HStack(alignment: .top, spacing: 12) {
            RingAvatar(person, in: model, size: 40).onTapGesture(perform: openPage)
            VStack(alignment: .leading, spacing: 9) {
                Button(action: openPage) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(person.name).font(.system(size: 14, weight: .bold)).lineLimit(1)
                        Text(first).font(.system(size: 14)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        if !second.isEmpty { Text(second).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).lineLimit(2) }
                    }.foregroundStyle(Theme.ink).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityHint("Opens their page")
                OthersToWriteTo(nudge: pick.nudge)
                HStack(spacing: 6) {
                    NudgeButtons(nudge: pick.nudge, person: person, sheet: $sheet, fills: false, isOnColor: false, isOnlyMain: isNarrow, padding: 11, height: 28)
                        // There is no room for three and their icons.
                        .labelStyle(.titleOnly)
                    Spacer(minLength: 0)
                    NotToday(nudge: pick.nudge)
                }
                if model.opened.flatMap({ model.graph.resolve($0.person) }) == person.id { ReachOutcome(person: person) }
            }
        }.modifier(PersonSheets(sheet: $sheet, person: person))
    }

    private func openPage() { navigator.open(.person(person.id)) }

    /// What you wrote about someone you haven't talked to in a while is a
    /// better start than how long it has been.
    private var words: (String, String) {
        let (why, more) = model.phrases.reasons(pick.nudge, person)
        guard pick.nudge.kind == .keepInTouch, let line = lines.first(where: { $0.person == person.id }) else { return (why, more) }
        return (line.kind == .message ? "“\(line.words)”" : line.words, why)
    }
}

private struct NotToday: View {
    let nudge: Nudge
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.putOff(nudge) } label: { Text("Not today").font(.system(size: Theme.small, weight: .semibold)).foregroundStyle(Theme.muted).lineLimit(1).fixedSize().frame(minHeight: 28).contentShape(.rect) }
            .buttonStyle(.plain)
            .contextMenu { Button("Dismiss", systemImage: "bell.slash") { model.dismiss(nudge) } }
    }
}

/// Someone who was ticked off or put off.
private struct SettledPick: View {
    let pick: Daily.Pick
    let person: Person
    let size: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    private var hue: Hue { Theme.hue(person.id) }

    var body: some View {
        HStack(spacing: 12) {
            Button { navigator.open(.person(person.id)) } label: {
                HStack(spacing: 12) {
                    RingAvatar(person, in: model, size: size)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(person.name).font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.ink)
                        HStack(spacing: 5) {
                            Image(systemName: pick.state == .done ? "checkmark" : "clock").font(.system(size: 10, weight: .bold)).accessibilityHidden(true)
                            Text(outcome)
                        }.font(.system(size: Theme.small)).foregroundStyle(Theme.muted)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityHint("Opens their page")
            if let undo = model.undo(pick) { undoButton(undo) } else if let marked { undoButton { model.perform { try model.store.delete(marked) } } }
        }
    }

    private func undoButton(_ action: @escaping () -> Void) -> some View { Button("Undo", action: action).buttonStyle(.pill(.tinted(hue))) }

    /// Being in touch today, if that is what ticked them off.
    private var contact: LastContact? {
        guard pick.state == .done, model.graph.dismissals[pick.nudge.id] == nil, let last = model.summary(person.id)?.lastContact, Calendar.current.isDate(last.date, inSameDayAs: model.now) else { return nil }
        return last
    }

    /// "You called at 10:06", "Back tomorrow"
    private var outcome: String {
        guard pick.state == .done else {
            guard let until = model.graph.dismissals[pick.nudge.id] else { return "Not today" }
            return "Back \(until <= model.tomorrow ? "tomorrow" : model.phrases.short(until))"
        }
        let how: String? = switch contact.map({ TimelineEntry.Kind($0.channel) }) {
        case .call: "You called"
        case .messages, .email: "You wrote"
        case .met: "You met"
        case .note, nil: nil
        }
        guard let how, let contact else { return "Done" }
        return "\(how) at \(model.phrases.time(contact.date))"
    }

    /// What was marked here as being in touch, and not read from a log.
    private var marked: EntityID? {
        guard let contact else { return nil }
        return model.graph.outreach[person.id]?.first { $0.date == contact.date && $0.channel == contact.channel }?.id
    }
}

// MARK: What is coming up

private struct NewsRow: View {
    let news: DayPlan.News
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        if let person = model.graph.person(news.person) {
            Button { navigator.open(.person(person.id)) } label: {
                HStack(spacing: 10) {
                    Text(model.phrases.when(news)).font(.system(size: Theme.small, weight: .semibold)).foregroundStyle(Theme.hue(person.id).ink).frame(width: 50, alignment: .leading)
                    RingAvatar(person, in: model, size: 26)
                    Text("\(Text(person.firstName).fontWeight(.semibold).foregroundStyle(Theme.ink))  \(Text(news.text).foregroundStyle(Theme.muted))")
                        .font(.system(size: Theme.text)).multilineTextAlignment(.leading).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                }.lineLimit(1).padding(.vertical, 5).contentShape(.rect)
            }
            .buttonStyle(.plain).help(news.text).accessibilityHint("Opens their page")
            .contextMenu {
                Button("Open page", systemImage: "person") { navigator.open(.person(person.id)) }
                if news.note != nil { Button("Don’t show this", systemImage: "eye.slash") { model.perform { try model.store.dismiss(news) } } }
            }
        }
    }
}
#endif
