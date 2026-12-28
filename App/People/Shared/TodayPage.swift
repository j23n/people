import PeopleKit
import SwiftUI

/// Whom to get in touch with today, one after the other, and whom you see.
struct TodayPage: View {
    @Environment(AppModel.self) private var model
    /// Whether someone's page fits beside the list.
    @State private var isWide = AppModel.isMac

    var body: some View {
        Group { if isWide { TodayColumns() } else { TodayCards() } }
            .background(Theme.page)
            .onGeometryChange(for: Bool.self) { AppModel.isMac || $0.size.width >= 900 } action: { isWide = $0 }
    }
}

extension AppModel {
    /// "Lunch" for "Lunch with Ines", because the name is beside it.
    func shortTitle(of event: Event) -> String {
        let names = event.people.compactMap { graph.person($0) }
        guard let with = event.title.range(of: " with ", options: .caseInsensitive), !names.isEmpty else { return event.title }
        let who = event.title[with.upperBound...].split { !$0.isLetter }.map(String.init)
        let known = names.flatMap { $0.name.split(separator: " ").map(String.init) } + ["and"]
        return who.allSatisfy { word in known.contains { $0.localizedCaseInsensitiveCompare(word) == .orderedSame } } ? String(event.title[..<with.lowerBound]) : event.title
    }

    /// "Lunch, 12:30 PM"
    func detail(of event: Event) -> String { shortTitle(of: event) + (event.isAllDay ? "" : ", \(phrases.time(event.date))") }

    /// "Ines", "Mara and Jonas"
    func firstNames(of event: Event) -> String { event.people.compactMap { graph.person($0)?.firstName }.formatted(.list(type: .and, width: .narrow)) }

    func dismiss(_ nudge: Nudge) { perform { try store.dismiss(nudge, at: now) } }
}

// MARK: One at a time

/// One of the cards side by side.
private enum DeckPage: Hashable {
    case person(EntityID)
    /// After the last one, once everyone is done.
    case done
}

/// The cards of whom to get in touch with, side by side. A swipe leads to the
/// one before or after, and changes nothing about anyone.
private struct CardDeck: View {
    let daily: Daily
    let pages: [DeckPage]
    @Binding var page: DeckPage
    /// Where the cards are scrolled to.
    @State private var position: DeckPage?
    @State private var width: CGFloat = 0

    /// How wide a card gets.
    private static let widest: CGFloat = 640 - 2 * Theme.margin
    /// Left and right of the card.
    private var margin: CGFloat { max(Theme.margin, (width - Self.widest) / 2) }

    init(daily: Daily, pages: [DeckPage], page: Binding<DeckPage>) {
        (self.daily, self.pages, _page) = (daily, pages, page)
        _position = State(initialValue: page.wrappedValue)
    }

    var body: some View {
        ScrollViewReader { scroll in
            // As wide as there is room, so that a swipe can also start on what
            // shows of the cards beside it.
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(pages, id: \.self) { one in
                        card(one)
                            // What shows of the cards beside it presses nothing on
                            // them. On iOS, a tap leads there.
                            .overlay { if one != page { Color.clear.contentShape(.rect).onTapGesture { page = one } } }
                            .containerRelativeFrame(.horizontal)
                            .scrollTransition { card, phase in card.opacity(phase.isIdentity ? 1 : 0.5) }
                    }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, margin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
            .scrollPosition(id: $position)
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollClipDisabled()
            .onChange(of: position) { _, now in if let now, now != page { page = now } }
            .onChange(of: page) { _, now in if now != position { withAnimation(.snappy) { position = now } } }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            // The Mac and the iPad start at the first card, and a new width can
            // leave them at another one.
            .onChange(of: width) { scroll.scrollTo(page, anchor: .center) }
        }
        // For a mouse, which can't swipe.
        .overlay(alignment: .leading) { arrow("Previous", "chevron.left", -1) }
        .overlay(alignment: .trailing) { arrow("Next", "chevron.right", 1) }
    }

    /// Leads to the card on one side, over the edge that shows of it.
    @ViewBuilder private func arrow(_ title: String, _ symbol: String, _ step: Int) -> some View {
        if AppModel.isMac, let index = pages.firstIndex(of: page), pages.indices.contains(index + step) {
            Button { page = pages[index + step] } label: {
                Image(systemName: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(Hue.plum.ink)
                    .frame(width: 30, height: 30).background(Hue.plum.tint, in: .circle).contentShape(.circle)
            }
            .buttonStyle(.plain).help(title).accessibilityLabel(title)
            .frame(width: max(30, margin))
        }
    }

    @ViewBuilder private func card(_ page: DeckPage) -> some View {
        switch page {
        case let .person(id): if let pick = daily.picks.first(where: { $0.id == id }) { TodayCard(pick: pick) }
        case .done: TodayDone(daily: daily)
        }
    }
}

/// On the iPhone, one person fills the screen.
private struct TodayCards: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    /// Whoever was swiped to or picked from the faces, and not who is next.
    @State private var picked: DeckPage?

    var body: some View {
        let daily = model.daily, pages = pages(daily), page = page(daily, pages)
        GeometryReader { space in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    header(daily, page)
                    SyncOfferView(model: model.syncModel)
                    SyncProgressView(model: model.syncModel)
                    if !daily.seeing.isEmpty { SeeingPills(events: daily.seeing) }
                    CardDeck(daily: daily, pages: pages, page: .init(get: { page }, set: { picked = $0 })).padding(.horizontal, -Theme.margin)
                    // The last card has them otherwise.
                    if daily.current != nil { more(daily) }
                }
                .padding(.horizontal, Theme.margin).padding(.top, Theme.fit(8, iPad: 8, mac: 16)).padding(.bottom, 12)
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
            }
            // The card takes what is left of the screen.
            .environment(\.cardHeight, max(420, space.size.height - (daily.seeing.isEmpty ? 90 : 150)))
            .refreshable { await model.sync() }
        }
        .onChange(of: daily) { before, now in
            if case let .person(id) = picked, now.hasSettled(id, since: before) { picked = now.next(after: id).map { .person($0.id) } ?? .done }
        }
        #if DEBUG
        // For Scripts/screenshots.sh.
        .onAppear { if let name = UserDefaults.standard.string(forKey: "pick") { picked = .person(EntityID(.person, name)) } }
        #endif
    }

    private func pages(_ daily: Daily) -> [DeckPage] { daily.picks.map { .person($0.id) } + (daily.current == nil ? [.done] : []) }

    private func page(_ daily: Daily, _ pages: [DeckPage]) -> DeckPage {
        if let picked, pages.contains(picked) { return picked }
        return daily.current.map { .person($0.id) } ?? .done
    }

    private func header(_ daily: Daily, _ page: DeckPage) -> some View {
        HStack(spacing: 8) {
            PageTitle(title: "Today", subtitle: model.phrases.full(model.now))
            ForEach(daily.picks) { one in
                if let person = model.graph.person(one.id) {
                    let isShown = page == .person(one.id)
                    Button { picked = .person(one.id) } label: {
                        Avatar(person, size: 32).padding(3)
                            .overlay { if isShown { Circle().stroke(Theme.accent, lineWidth: 2) } }
                            .opacity(one.state == .open || isShown ? 1 : 0.4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(person.name + (one.state == .open ? "" : ", done"))
                    .accessibilityAddTraits(isShown ? .isSelected : [])
                }
            }
            // The iPad has a tab for them, and room for the pen here.
            if Theme.isDense { PenButton() } else {
                Button { model.showsSettings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 18, weight: .medium)).foregroundStyle(Hue.plum.ink).frame(width: 40, height: 44).contentShape(.rect)
                        .overlay(alignment: .topTrailing) { if model.syncDecisions > 0 { Circle().fill(Theme.danger).frame(width: 9, height: 9).padding(.top, 8).padding(.trailing, 5) } }
                }.buttonStyle(.plain).accessibilityLabel("Settings").accessibilityValue(model.syncDecisions > 0 ? "\(model.syncDecisions) to review" : "")
            }
        }
    }

    private func hasMore(_ daily: Daily) -> Bool { !daily.waiting.isEmpty || !model.missingNotes.isEmpty || !daily.next.isEmpty }

    /// Below the card, for whoever scrolls.
    @ViewBuilder private func more(_ daily: Daily) -> some View {
        if hasMore(daily) {
            VStack(alignment: .leading, spacing: 0) { DayLists(daily: daily) }.padding(18).onCard()
        }
    }
}

private extension EnvironmentValues {
    /// How high someone's card is, to fill the screen.
    @Entry var cardHeight: CGFloat = 520
}

/// Makes a card as high as what is on it, or as `least`, whatever the ones
/// beside it need. Its buttons are then at the bottom of the screen.
private struct CardHeight: ViewModifier {
    let least: CGFloat
    func body(content: Content) -> some View { OwnHeight(least: least) { content } }

    private struct OwnHeight: Layout {
        let least: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let card = subviews.first else { return .zero }
            let size = card.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            return CGSize(width: proposal.width ?? size.width, height: max(least, size.height))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// The people you see today, above the card.
private struct SeeingPills: View {
    let events: [Event]
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        if events.count <= 2 { HStack(spacing: 8) { pills(fills: true) } } else {
            ScrollView(.horizontal) { HStack(spacing: 8) { pills(fills: false) } }.scrollIndicators(.never).scrollClipDisabled()
        }
    }

    private func pills(fills: Bool) -> some View {
        ForEach(events) { event in
            let person = model.graph.person(event.people.first)
            Button {
                if let person { navigator.open(.person(person.id)) } else { navigator.event = OpenedEvent(id: event.id) }
            } label: {
                HStack(spacing: 9) {
                    if let person { Avatar(person, size: 34) } else { NobodyYet(size: 34) }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(person == nil ? model.shortTitle(of: event) : model.firstNames(of: event)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                        Text(person == nil ? (event.isAllDay ? "All day" : model.phrases.time(event.date)) : model.detail(of: event)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }.lineLimit(1)
                }
                .padding(.leading, 7).padding(.trailing, 14).padding(.vertical, 7)
                .frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
                .background { Capsule().fill(Theme.card).shadow(color: Theme.shadow, radius: 8, y: 4) }.contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .contextMenu { Button("Who is there", systemImage: "person.2") { navigator.event = OpenedEvent(id: event.id) } }
        }
    }
}

/// Someone to get in touch with: why, what was last, and how.
private struct TodayCard: View {
    let pick: Daily.Pick
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @Environment(\.cardHeight) private var height
    @State private var sheet: PersonSheet?

    private var nudge: Nudge { pick.nudge }
    private var hue: Hue { Theme.hue(pick.id) }

    private static let text: CGFloat = Theme.fit(16, iPad: 16, mac: 13)

    var body: some View { if let person = model.graph.person(pick.id) { card(person) } }

    private func card(_ person: Person) -> some View {
        VStack(alignment: .leading, spacing: Theme.fit(12, iPad: 12, mac: 10)) {
            HStack(spacing: 8) {
                Button { navigator.open(.page(person.id)) } label: {
                    HStack(spacing: 14) {
                        RingAvatar(person, in: model, size: Theme.fit(94, iPad: 94, mac: 80), track: Theme.raised)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(person.name).font(.system(size: Theme.fit(27, iPad: 27, mac: 23), weight: .bold)).tracking(-0.3).lineLimit(2).minimumScaleFactor(0.7)
                            if let about = person.about { Text(about).font(.system(size: Theme.text)).lineLimit(2) }
                        }.multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityHint("Opens their page")
                if AppModel.isMac { Button("Open page") { navigator.open(.page(person.id)) }.buttonStyle(.pill(.raised(hue))).fixedSize() }
            }
            Text(model.phrases.reason(nudge, person)).font(.system(size: Theme.fit(20, iPad: 20, mac: 16), weight: .semibold)).tracking(-0.2).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4).padding(.vertical, 4)
            let last = model.summary(person.id)?.lastContact
            if let last { lastTime(last) }
            if let known = person.goodToKnow { box("Good to know", known) }
            if let note = model.graph.notes[person.id]?.filter({ !$0.text.isEmpty }).max(by: { $0.date < $1.date }), note.plain != last?.headline { box("Your note, \(model.phrases.longDated(note.date))", note.plain) }
            // It is being written on their page.
            if let draft = model.drafts[person.id], !draft.isEmpty {
                Button { navigator.open(.page(person.id)) } label: { box("Unfinished note", draft.text) }.buttonStyle(.plain).accessibilityHint("Opens their page")
            }
            OthersToWriteTo(nudge: nudge, isOnColor: true)
            Spacer(minLength: 8)
            if model.opened.flatMap({ model.graph.resolve($0.person) }) == person.id { ReachOutcome(person: person) }
            if pick.state == .open { actions(person) } else { settled }
        }
        .foregroundStyle(hue.ink)
        .padding(Theme.fit(18, iPad: 18, mac: 16))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onCard(hue.tint, radius: Theme.fit(32, iPad: 32, mac: 20), hasShadow: false)
        .modifier(PersonSheets(sheet: $sheet, person: person))
        .modifier(CardHeight(least: height))
    }

    /// "Last call, May 12", and what it was, unless that says no more.
    @ViewBuilder private func lastTime(_ last: LastContact) -> some View {
        let kind = TimelineEntry.Kind(last.channel), day = model.phrases.longDated(last.date)
        switch kind {
        case .call: box(nil, "Last call, \(day)")
        case .met, .note: box("You met, \(day)", last.headline)
        case .messages: box("Last message, \(day)", last.headline)
        case .email: box("Last email, \(day)", last.headline)
        }
    }

    private func box(_ title: String?, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.system(size: Theme.fit(13, iPad: 13, mac: 12), weight: .semibold)) }
            Text(text.replacingOccurrences(of: "\n", with: " ")).font(.system(size: Self.text, weight: title == nil ? .semibold : .regular)).lineLimit(3).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.fit(15, iPad: 15, mac: 12)).padding(.vertical, Theme.fit(12, iPad: 12, mac: 9))
        .background(Theme.raised.opacity(0.75), in: .rect(cornerRadius: Theme.fit(18, iPad: 18, mac: 11)))
    }

    @ViewBuilder private func actions(_ person: Person) -> some View {
        HStack(spacing: 8) {
            switch nudge.kind {
            case .promise:
                button("Done", "checkmark", isFirst: true) { model.perform { if let reminder = nudge.reminder { try model.store.finish(reminder, at: model.now) } } }
                message(person)
            case .plan:
                button("Pick a day", "calendar", isFirst: true) { sheet = .plan(nudge) }
                message(person)
            case .keepInTouch, .afterMeeting:
                call(person, isFirst: true)
                message(person)
            case .remembrance: button("Done", "checkmark", isFirst: true) { model.dismiss(nudge) }
            case .birthday, .replyOwed:
                message(person, isFirst: true)
                call(person)
            }
        }
        Button { model.perform { try model.store.dismiss(nudge, until: model.tomorrow, at: model.now) } } label: {
            Text("Not today").font(.system(size: Self.text, weight: .semibold)).frame(maxWidth: .infinity, minHeight: Theme.fit(44, iPad: 44, mac: 28)).contentShape(.rect)
        }
        .buttonStyle(.plain).padding(.vertical, -4)
        .contextMenu { Button("Dismiss", systemImage: "bell.slash") { model.dismiss(nudge) } }
    }

    private func message(_ person: Person, isFirst: Bool = false) -> some View {
        button("Message", "bubble.left", isFirst: isFirst) { sheet = .message }.reachPopover(.message, person: person, sheet: $sheet)
    }

    private func call(_ person: Person, isFirst: Bool = false) -> some View {
        button("Call", "phone", isFirst: isFirst) { sheet = .call }.reachPopover(.call, person: person, sheet: $sheet)
    }

    private static let buttonHeight: CGFloat = Theme.fit(54, iPad: 54, mac: 36)

    private func button(_ title: String, _ symbol: String, isFirst: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action).buttonStyle(PillStyle(weight: isFirst ? .filled(hue) : .raised(hue), fills: true, padding: 10, height: Self.buttonHeight))
    }

    /// For someone who was picked from the faces again.
    private var settled: some View {
        HStack {
            Label(pick.state == .done ? "Done today" : "Another day", systemImage: pick.state == .done ? "checkmark" : "clock").font(.system(size: Theme.sectionTitle, weight: .semibold))
            Spacer()
            if model.graph.dismissals[nudge.id] != nil {
                Button("Undo") { model.perform { try model.store.undismiss(nudge) } }.buttonStyle(.pill(.raised(hue)))
            } else if let reminder = nudge.reminder {
                Button("Undo") { model.perform { try model.store.finish(reminder, at: nil) } }.buttonStyle(.pill(.raised(hue)))
            }
        }.padding(.horizontal, 6).frame(minHeight: Self.buttonHeight)
    }
}

/// Once everyone is done, what comes next.
private struct TodayDone: View {
    let daily: Daily
    @Environment(AppModel.self) private var model
    @Environment(\.cardHeight) private var height

    var body: some View {
        VStack(spacing: 18) {
            if model.people.isEmpty { nobodyYet } else {
                if !daily.picks.isEmpty {
                    HStack(spacing: -10) {
                        ForEach(daily.picks) { pick in
                            if let person = model.graph.person(pick.id) { Avatar(person, size: 62).padding(3).background(Theme.card, in: .circle) }
                        }
                    }.padding(.top, 16)
                }
                Text(daily.picks.isEmpty ? "Nobody to get\nin touch with today" : "That’s everyone\nfor today").font(.system(size: 25, weight: .bold)).tracking(-0.3).multilineTextAlignment(.center).foregroundStyle(Theme.ink)
                    .padding(.top, daily.picks.isEmpty ? 20 : 0).accessibilityAddTraits(.isHeader)
                if model.toPlace > 0, !model.graph.people.values.contains(where: { $0.intervalDays != nil }) {
                    Text("Say how close people are, and the app reminds you").foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    Button("Start with \(model.toPlace) people") { model.isPlacing = true }.buttonStyle(.pill())
                }
                VStack(alignment: .leading, spacing: 0) { DayLists(daily: daily) }.frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .top)
        .onCard(radius: 32)
    }

    private var nobodyYet: some View {
        VStack(spacing: 8) {
            Text("No people yet").font(.system(size: 25, weight: .bold)).foregroundStyle(Theme.ink)
            if !AppModel.isMac { Text("Turn on sync on your Mac, then add this \(AppModel.device).").foregroundStyle(Theme.muted).multilineTextAlignment(.center) }
        }.padding(.vertical, 40)
    }
}

/// What else there is: today, meetings without a note, and the next days.
private struct DayLists: View {
    let daily: Daily
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    private static let most = 8

    var body: some View {
        if !daily.waiting.isEmpty {
            title("Also today")
            ForEach(daily.waiting) { nudge in WaitingRow(nudge: nudge) { navigator.open(.person(nudge.person)) } }
        }
        if !model.missingNotes.isEmpty {
            title("Missing a note")
            ForEach(model.missingNotes) { nudge in
                DayRow(person: nudge.person, detail: nudge.detail) { model.write(about: nudge) }
                    .contextMenu { Button("Nothing to write", systemImage: "xmark") { model.dismiss(meeting: nudge) } }
            }
        }
        if !daily.next.isEmpty {
            title("Next days")
            ForEach(daily.next.prefix(Self.most)) { next in
                DayRow(person: next.person, detail: next.text, day: model.phrases.ahead(next.date)) {
                    if let event = next.event { navigator.event = OpenedEvent(id: event) } else { navigator.open(.person(next.person)) }
                }
            }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink).padding(.top, 8).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
    }
}

/// Someone in today's lists, with one line about why.
private struct DayRow: View {
    let person: EntityID
    let detail: String
    var day: String?
    var isSelected = false
    var isDone = false
    let open: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        if let person = model.graph.person(person) {
            Button(action: open) {
                HStack(spacing: Theme.fit(12, iPad: 11, mac: 9)) {
                    RingAvatar(person, in: model, size: Theme.fit(46, iPad: 44, mac: 36))
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(person.name).fontWeight(.semibold).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
                            if let day { Text(day).font(.system(size: Theme.small)).foregroundStyle(Theme.muted).fixedSize() }
                            if isDone { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.accent).accessibilityLabel("Done") }
                        }
                        Text(detail).font(.system(size: Theme.small)).foregroundStyle(Theme.muted)
                    }.lineLimit(1).font(.system(size: Theme.text))
                }
                .opacity(isDone ? 0.55 : 1)
                .modifier(DayRowShape(hue: isSelected ? Theme.hue(person.id) : nil))
            }.buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

private struct DayRowShape: ViewModifier {
    let hue: Hue?

    func body(content: Content) -> some View {
        let inset = Theme.fit(0, iPad: 10, mac: 8) as CGFloat
        content.padding(.horizontal, inset).padding(.vertical, Theme.fit(6, iPad: 6, mac: 4))
            .background(hue?.tint ?? .clear, in: .rect(cornerRadius: Theme.innerRadius)).contentShape(.rect)
            .padding(.horizontal, -inset)
    }
}

/// A reminder that didn't fit into the three, to tick off.
private struct WaitingRow: View {
    let nudge: Nudge
    var isSelected = false
    let open: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            DayRow(person: nudge.person, detail: nudge.title, isSelected: isSelected, open: open)
            Button("Done", systemImage: "circle") {
                if let reminder = nudge.reminder { model.perform { try model.store.finish(reminder, at: model.now) } } else { model.dismiss(nudge) }
            }
            .labelStyle(.iconOnly).font(.system(size: Theme.fit(24, iPad: 21, mac: 16), weight: .light)).buttonStyle(.plain).foregroundStyle(Theme.accent)
            .frame(width: Theme.fit(44, iPad: 40, mac: 26), height: Theme.fit(44, iPad: 40, mac: 26)).contentShape(.rect)
        }
        .contextMenu { Button("Tomorrow", systemImage: "clock") { model.perform { try model.store.dismiss(nudge, until: model.tomorrow, at: model.now) } } }
    }
}

// MARK: A list with someone beside it

/// On the Mac and a wide iPad, the whole day is in a list.
private struct TodayColumns: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        let daily = model.daily, shown = shown(daily)
        HStack(spacing: 0) {
            ListColumn {
                header
                if daily.picks.isEmpty, daily.seeing.isEmpty, daily.waiting.isEmpty, daily.next.isEmpty, model.missingNotes.isEmpty {
                    Text(model.people.isEmpty ? "No people yet" : "Nothing planned").foregroundStyle(Theme.muted).padding(.top, 18)
                }
                if !daily.picks.isEmpty {
                    title("Get in touch", daily.doneCount == 0 ? "\(daily.picks.count) \(daily.picks.count == 1 ? "person" : "people")" : "\(daily.doneCount) of \(daily.picks.count) done")
                    ForEach(daily.picks) { pick in
                        DayRow(person: pick.id, detail: pick.nudge.kind == .keepInTouch ? pick.nudge.detail : pick.nudge.title, isSelected: shown == .card(pick.id), isDone: pick.state != .open) { navigator.picked = .card(pick.id) }
                            .contextMenu { if pick.state != .open, model.graph.dismissals[pick.nudge.id] != nil { Button("Undo") { model.perform { try model.store.undismiss(pick.nudge) } } } }
                    }
                }
                if !daily.waiting.isEmpty {
                    title("Also today")
                    ForEach(daily.waiting) { nudge in WaitingRow(nudge: nudge, isSelected: shown == .page(nudge.person)) { navigator.picked = .page(nudge.person) } }
                }
                if !daily.seeing.isEmpty {
                    title("Seeing")
                    ForEach(daily.seeing) { seeing($0, shown) }
                }
                if !model.missingNotes.isEmpty {
                    title("Missing a note")
                    ForEach(model.missingNotes) { nudge in
                        DayRow(person: nudge.person, detail: nudge.detail, isSelected: shown == .page(nudge.person)) {
                            navigator.picked = .page(nudge.person)
                            if model.drafts[nudge.person] == nil { model.drafts[nudge.person] = model.draft(about: nudge) }
                        }.contextMenu { Button("Nothing to write", systemImage: "xmark") { model.dismiss(meeting: nudge) } }
                    }
                }
                if !daily.next.isEmpty {
                    title("Next days")
                    ForEach(daily.next.prefix(14)) { next in
                        DayRow(person: next.person, detail: next.text, day: model.phrases.days(from: model.now, to: next.date) < 7 ? model.phrases.weekday(next.date) : model.phrases.short(next.date),
                               isSelected: false) { navigator.picked = .page(next.person) }
                    }
                }
            }
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    SyncOfferView(model: model.syncModel)
                    SyncProgressView(model: model.syncModel)
                }.frame(maxWidth: 640).padding(.horizontal, Theme.margin)
                switch shown {
                case let .card(id): cards(daily, id)
                case let .page(id): PersonPage(id: id).id(id)
                case nil: nobody
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: daily) { before, now in
            if case let .card(id) = navigator.picked, now.hasSettled(id, since: before) { navigator.picked = now.next(after: id).map { .card($0.id) } }
        }
        #if DEBUG
        // For Scripts/screenshots.sh.
        .onAppear { if let name = UserDefaults.standard.string(forKey: "pick") { navigator.picked = navigator.picked ?? .card(EntityID(.person, name)) } }
        #endif
    }

    /// Whoever was picked, or else the next one to get in touch with.
    private func shown(_ daily: Daily) -> BesideToday? {
        switch navigator.picked {
        case let .card(id) where daily.picks.contains { $0.id == id }: return .card(id)
        case let .page(id): if let id = model.graph.resolve(id) { return .page(id) }
        default: break
        }
        if let current = daily.current { return .card(current.id) }
        if let person = daily.seeing.compactMap(\.people.first).first ?? daily.next.first?.person { return .page(person) }
        if let pick = daily.picks.first { return .card(pick.id) }
        return model.people.lazy.compactMap { if case let .person(id) = $0.id { .page(id) } else { nil } }.first
    }

    private func cards(_ daily: Daily, _ shown: EntityID) -> some View {
        GeometryReader { space in
            ScrollView {
                CardDeck(daily: daily, pages: daily.picks.map { .person($0.id) }, page: .init(get: { .person(shown) }, set: { if case let .person(id) = $0 { navigator.picked = .card(id) } }))
                    .padding(.vertical, 16)
            }
            .environment(\.cardHeight, min(max(420, space.size.height - 32), Theme.fit(700, iPad: 700, mac: 520)))
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            PageTitle(title: "Today", subtitle: model.phrases.full(model.now)).padding(.leading, -4)
            PenButton()
        }
    }

    private func title(_ text: String, _ detail: String = "") -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            Spacer()
            Text(detail).font(.system(size: Theme.small)).foregroundStyle(Theme.muted)
        }.padding(.top, Theme.fit(18, iPad: 18, mac: 14)).padding(.bottom, Theme.fit(4, iPad: 4, mac: 3))
    }

    @ViewBuilder private func seeing(_ event: Event, _ shown: BesideToday?) -> some View {
        let others = event.people.dropFirst().compactMap { model.graph.person($0)?.firstName }
        if let first = event.people.first {
            DayRow(person: first, detail: model.detail(of: event) + (others.isEmpty ? "" : ", with \(others.formatted(.list(type: .and)))"), isSelected: shown == .page(first)) { navigator.picked = .page(first) }
                .contextMenu { Button("Who is there", systemImage: "person.2") { navigator.event = OpenedEvent(id: event.id) } }
        } else {
            Button { navigator.event = OpenedEvent(id: event.id) } label: {
                HStack(spacing: Theme.fit(12, iPad: 11, mac: 9)) {
                    NobodyYet(size: Theme.fit(44, iPad: 42, mac: 34))
                    TwoLines(title: event.title, detail: (event.isAllDay ? "All day" : model.phrases.time(event.date)) + ", " + (event.suggestions.isEmpty ? "add people" : "with whom?")).font(.system(size: Theme.text)).lineLimit(1)
                    Spacer(minLength: 0)
                }.modifier(DayRowShape(hue: nil))
            }.buttonStyle(.plain)
        }
    }

    private var nobody: some View {
        ContentUnavailableView {
            Label(model.importedSoFar == nil ? "No people yet" : "Loading…", systemImage: "person.2")
        } description: {
            Text(AppModel.isMac ? "Allow Contacts, messages and the calendar in Settings." : "Turn on sync on your Mac, then add this \(AppModel.device).")
        } actions: {
            #if os(macOS)
            SettingsButton(tab: .accounts) { Text("Open Accounts") }.buttonStyle(.pill())
            #endif
        }.frame(maxHeight: .infinity)
    }
}

/// A white list with someone's page beside it.
struct ListColumn<Content: View>: View {
    @ViewBuilder let content: Content
    static var width: CGFloat { Theme.fit(320, iPad: 330, mac: 290) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, Theme.fit(20, iPad: 20, mac: 18)).padding(.top, Theme.fit(16, iPad: 8, mac: 16)).padding(.bottom, 24)
        }
        .frame(width: Self.width)
        .background(Theme.card)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1).ignoresSafeArea() }
    }
}
