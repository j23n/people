#if os(macOS)
import PeopleKit
import SwiftUI

/// Today on the Mac: everyone to get in touch with side by side, and the rest
/// of the day below them.
struct TodayBoard: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    private static let gap: CGFloat = 16
    /// How wide the page gets.
    private static let widest: CGFloat = 1400
    /// What a card needs beside another one.
    private static let narrowest: CGFloat = 280

    var body: some View {
        let daily = model.daily
        if model.people.isEmpty, daily.seeing.isEmpty, daily.next.isEmpty {
            VStack(spacing: 10) {
                sync
                NobodyToday()
            }.padding(Theme.margin).frame(maxWidth: .infinity)
        } else {
            GeometryReader { space in
                let width = min(space.size.width, Self.widest) - 2 * Theme.margin
                ScrollView {
                    VStack(alignment: .leading, spacing: Self.gap) {
                        header(daily)
                        sync
                        if daily.picks.isEmpty { nobody } else { cards(daily, width: width) }
                        lists(daily, width: width)
                    }
                    .frame(width: max(0, width), alignment: .leading)
                    .pagePadding().frame(maxWidth: .infinity)
                    .animation(.snappy, value: daily.picks.map(\.state))
                }
            }
        }
    }

    private func header(_ daily: Daily) -> some View {
        let open = daily.picks.count { $0.state == .open }
        let left: String? = open == daily.picks.count ? nil : open == 0 ? "That’s everyone for today" : "\(open) to go"
        return HStack(spacing: 14) {
            PageTitle(title: "Today", subtitle: model.phrases.full(model.now), isOnOneLine: true).padding(.leading, -4)
            if let left { Text(left).foregroundStyle(Theme.muted) }
            PenButton()
        }
    }

    @ViewBuilder private var sync: some View {
        SyncOfferView(model: model.syncModel)
        SyncProgressView(model: model.syncModel)
    }

    /// No one to get in touch with.
    private var nobody: some View {
        let isUnplaced = model.toPlace > 0 && !model.graph.people.values.contains { $0.intervalDays != nil }
        return HStack(spacing: 14) {
            TwoLines(title: "Nobody to get in touch with today", detail: isUnplaced ? "Say how close people are, and the app reminds you" : "").frame(maxWidth: .infinity, alignment: .leading)
            if isUnplaced { Button("Start with \(model.toPlace) people") { model.isPlacing = true }.buttonStyle(.pill()) }
        }.font(.system(size: Theme.text)).padding(16).onCard()
    }

    /// One of three.
    private static func column(of width: CGFloat) -> CGFloat { (width - 2 * gap) / 3 }

    // MARK: Whom to get in touch with

    @ViewBuilder private func cards(_ daily: Daily, width: CGFloat) -> some View {
        let count = CGFloat(daily.picks.count), open = CGFloat(daily.picks.count { $0.state == .open })
        // Two of someone who was ticked off or put off are as wide as the lists
        // below them.
        let settledWidth = max(150, (Self.column(of: width) - Self.gap) / 2)
        let room = width - Self.gap * (count - 1) - settledWidth * (count - open)
        // Once everyone is done, nobody needs the height of a card.
        let isBesideEachOther = open == 0 ? width >= 260 * count : room >= Self.narrowest * open
        let layout = isBesideEachOther ? AnyLayout(HStackLayout(spacing: Self.gap)) : AnyLayout(VStackLayout(spacing: 12))
        layout {
            ForEach(daily.picks) { pick in
                if let person = model.graph.person(pick.id) {
                    let isUpright = isBesideEachOther && open > 0
                    PickCard(pick: pick, person: person, isUpright: isUpright, width: isUpright ? room / max(1, open) : width)
                        .frame(maxWidth: isUpright && pick.state != .open ? settledWidth : .infinity, maxHeight: isBesideEachOther ? .infinity : nil)
                }
            }
        }
        // As high as the one that needs the most.
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: The rest of the day

    @ViewBuilder private func lists(_ daily: Daily, width: CGFloat) -> some View {
        let hasToday = !daily.waiting.isEmpty || !daily.seeing.isEmpty || !model.missingNotes.isEmpty
        if width >= 860, hasToday, !daily.next.isEmpty {
            HStack(alignment: .top, spacing: Self.gap) {
                VStack(spacing: Self.gap) { today(daily) }.frame(width: Self.column(of: width))
                next(daily, inTwo: true)
            }
        } else {
            today(daily)
            if !daily.next.isEmpty { next(daily, inTwo: width >= 620) }
        }
    }

    @ViewBuilder private func today(_ daily: Daily) -> some View {
        if !daily.waiting.isEmpty {
            section("Also today") { ForEach(daily.waiting) { nudge in WaitingRow(nudge: nudge) { navigator.open(.person(nudge.person)) } } }
        }
        if !daily.seeing.isEmpty {
            section("Seeing today") { ForEach(daily.seeing) { event in SeeingRow(event: event) { navigator.open(.person($0)) } } }
        }
        if !model.missingNotes.isEmpty {
            section("Missing a note") {
                ForEach(model.missingNotes) { nudge in
                    HStack(spacing: 10) {
                        DayRow(person: nudge.person, detail: nudge.detail) { navigator.open(.person(nudge.person)) }
                        Button("Write") { model.write(about: nudge) }.buttonStyle(.pill(.quiet))
                    }.contextMenu { Button("Nothing to write", systemImage: "xmark") { model.dismiss(meeting: nudge) } }
                }
            }
        }
    }

    private func next(_ daily: Daily, inTwo: Bool) -> some View {
        let days = Array(daily.next.prefix(inTwo ? 12 : 8)), half = inTwo ? (days.count + 1) / 2 : days.count
        return section("Next days") {
            HStack(alignment: .top, spacing: 40) {
                rows(days.prefix(half))
                if inTwo { rows(days.dropFirst(half)) }
            }
        }
    }

    private func rows(_ days: ArraySlice<UpcomingNudge>) -> some View {
        VStack(spacing: 0) {
            ForEach(days) { next in
                DayRow(person: next.person, detail: next.text, day: model.phrases.days(from: model.now, to: next.date) < 7 ? model.phrases.weekday(next.date) : model.phrases.short(next.date)) {
                    navigator.open(.person(next.person))
                }
            }
        }.frame(maxWidth: .infinity)
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10).onCard()
    }
}

/// Someone to get in touch with: why, what to talk about, and how. Smaller once
/// they were ticked off or put off.
private struct PickCard: View {
    let pick: Daily.Pick
    let person: Person
    /// Whether it stands beside other cards, and not above them.
    let isUpright: Bool
    let width: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var sheet: PersonSheet?

    private var hue: Hue { Theme.hue(person.id) }
    private static let radius: CGFloat = 18
    /// What "Pick a day" and the buttons beside it need with their icons. In a
    /// narrower card, no button has one, so that the cards look alike.
    private static let iconsWidth: CGFloat = 336

    var body: some View {
        Group {
            if pick.state == .open { open } else if isUpright { settledUpright } else { settled }
        }.modifier(PersonSheets(sheet: $sheet, person: person))
    }

    private func openPage() { navigator.open(.page(person.id)) }

    // MARK: Still to do

    private var open: some View {
        // What there is to talk about goes beside the reason where there is room.
        let isWide = width >= 520
        let layout = isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: 24)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
        return VStack(alignment: .leading, spacing: 0) {
            layout {
                VStack(alignment: .leading, spacing: isUpright ? 18 : 12) {
                    who
                    why
                }.frame(maxWidth: .infinity, alignment: .leading)
                topics.frame(maxWidth: .infinity, alignment: .leading).padding(.top, isWide ? 4 : 0)
            }
            OthersToWriteTo(nudge: pick.nudge, isOnColor: true).padding(.top, 14)
            Spacer(minLength: isUpright ? 20 : 14)
            if model.opened.flatMap({ model.graph.resolve($0.person) }) == person.id { ReachOutcome(person: person).frame(maxWidth: 360).padding(.bottom, 12) }
            if width >= Self.iconsWidth { buttons } else { buttons.labelStyle(.titleOnly) }
        }
        .foregroundStyle(hue.ink)
        .padding(isUpright ? 20 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onCard(hue.tint, radius: Self.radius, hasShadow: false)
    }

    private var who: some View {
        Button(action: openPage) {
            HStack(spacing: 14) {
                RingAvatar(person, in: model, size: isUpright ? 72 : 60, track: Theme.raised)
                VStack(alignment: .leading, spacing: 1) {
                    Text(person.name).font(.system(size: 19, weight: .bold)).tracking(-0.3).lineLimit(2)
                    if let about = person.about { Text(about).font(.system(size: Theme.small)).lineLimit(2) }
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.contentShape(.rect)
        }.buttonStyle(.plain).help("Open \(person.firstName)’s page").accessibilityHint("Opens their page")
    }

    private var why: some View {
        let (why, more) = model.phrases.reasons(pick.nudge, person)
        return VStack(alignment: .leading, spacing: 2) {
            Text(why).font(.system(size: 19, weight: .bold)).tracking(-0.2)
            if !more.isEmpty { Text(more).font(.system(size: 14)) }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var topics: some View {
        VStack(alignment: .leading, spacing: 12) { ForEach(model.topics(person)) { topic($0) } }
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            NudgeButtons(nudge: pick.nudge, person: person, sheet: $sheet, fills: false, padding: 11, height: 30)
            Spacer(minLength: 0)
            Button { model.putOff(pick.nudge) } label: { Text("Not today").font(.system(size: Theme.text, weight: .semibold)).lineLimit(1).fixedSize().frame(minHeight: 30).contentShape(.rect) }
                .buttonStyle(.plain)
                .contextMenu { Button("Dismiss", systemImage: "bell.slash") { model.dismiss(pick.nudge) } }
        }
    }

    @ViewBuilder private func topic(_ topic: Topic) -> some View {
        let text = VStack(alignment: .leading, spacing: 1) {
            if let title = topic.title { Text(title).font(.system(size: Theme.small, weight: .semibold)) }
            Text(topic.line).font(.system(size: 14)).lineLimit(4).fixedSize(horizontal: false, vertical: true)
        }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        if topic.kind == .draft {
            Button(action: openPage) { text.contentShape(.rect) }.buttonStyle(.plain).accessibilityHint("Opens their page")
        } else { text }
    }

    // MARK: Ticked off or put off

    /// Beside someone who is still to do.
    private var settledUpright: some View {
        VStack(spacing: 0) {
            Button(action: openPage) {
                VStack(spacing: 0) {
                    RingAvatar(person, in: model, size: 72)
                    Text(person.firstName).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.ink).lineLimit(1).padding(.top, 12)
                }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel(person.name).accessibilityHint("Opens their page")
            outcome.padding(.top, 3)
            if let detail { Text(detail).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).padding(.top, 2) }
            Spacer(minLength: 14)
            undo
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 14).padding(.top, 20).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onCard(radius: Self.radius)
    }

    /// In a row of its own, or once everyone is done.
    private var settled: some View {
        HStack(spacing: 12) {
            Button(action: openPage) {
                HStack(spacing: 12) {
                    RingAvatar(person, in: model, size: 44)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(person.name).font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.ink)
                        outcome
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityHint("Opens their page")
            undo
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onCard(radius: Self.radius)
    }

    private var outcome: some View {
        HStack(spacing: 5) {
            Image(systemName: pick.state == .done ? "checkmark" : "clock").font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
            Text(done).fontWeight(.semibold)
        }.font(.system(size: Theme.text)).foregroundStyle(hue.ink)
    }

    /// Being in touch today, if that is what ticked them off.
    private var contact: LastContact? {
        guard pick.state == .done, model.graph.dismissals[pick.nudge.id] == nil, let last = model.summary(person.id)?.lastContact, Calendar.current.isDate(last.date, inSameDayAs: model.now) else { return nil }
        return last
    }

    private var done: String {
        guard pick.state == .done else { return "Not today" }
        return switch contact.map({ TimelineEntry.Kind($0.channel) }) {
        case .call: "You called"
        case .messages, .email: "You wrote"
        case .met: "You met"
        case .note, nil: "Done"
        }
    }

    private var detail: String? {
        if let contact { return model.phrases.time(contact.date) }
        guard pick.state == .later, let until = model.graph.dismissals[pick.nudge.id] else { return nil }
        return "Back \(until <= model.tomorrow ? "tomorrow" : model.phrases.short(until))"
    }

    /// What was marked here as being in touch, and not read from a log.
    private var marked: EntityID? {
        guard let contact else { return nil }
        return model.graph.outreach[person.id]?.first { $0.date == contact.date && $0.channel == contact.channel }?.id
    }

    private func undoButton(_ action: @escaping () -> Void) -> some View { Button("Undo", action: action).buttonStyle(.pill(.tinted(hue))) }

    @ViewBuilder private var undo: some View {
        if let undo = model.undo(pick) { undoButton(undo) } else if let marked { undoButton { model.perform { try model.store.delete(marked) } } }
    }
}
#endif
