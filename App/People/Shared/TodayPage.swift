import PeopleKit
import SwiftUI

/// Whom to get in touch with today, and whom you see.
struct TodayPage: View {
    #if os(macOS)
    var body: some View { TodayBoard().background(Theme.page) }
    #else
    /// Whether someone's page fits beside the list.
    @State private var isWide = false

    var body: some View {
        Group { if isWide { TodayColumns() } else { TodayCards() } }
            .background(Theme.page)
            .onGeometryChange(for: Bool.self) { $0.size.width >= 900 } action: { isWide = $0 }
    }
    #endif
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
    func putOff(_ nudge: Nudge, until day: Date) { perform { try store.putOff(nudge, until: day, at: now) } }

    /// "Back tomorrow", "Back 8 Jan"
    func back(_ nudge: Nudge) -> String {
        guard let day = graph.hidden(nudge, at: now), day != .distantFuture else { return "Another day" }
        return "Back \(day <= tomorrow ? "tomorrow" : phrases.short(day))"
    }

    /// What there is to talk about with someone.
    func topics(_ person: Person) -> [Topic] {
        var topics: [Topic] = []
        let last = summary(person.id)?.lastContact
        if let last {
            // What it was, unless that says no more.
            let day = phrases.longDated(last.date)
            switch TimelineEntry.Kind(last.channel) {
            case .call: topics.append(Topic(kind: .last, title: nil, text: "Last call, \(day)"))
            case .met, .note: topics.append(Topic(kind: .last, title: "You met, \(day)", text: last.headline))
            case .messages: topics.append(Topic(kind: .last, title: "Last message, \(day)", text: last.headline))
            case .email: topics.append(Topic(kind: .last, title: "Last email, \(day)", text: last.headline))
            }
        }
        if let known = person.goodToKnow { topics.append(Topic(kind: .known, title: "Good to know", text: known)) }
        if let note = graph.notes[person.id]?.filter({ !$0.text.isEmpty }).max(by: { $0.date < $1.date }), note.plain != last?.headline {
            topics.append(Topic(kind: .note, title: "Your note, \(phrases.longDated(note.date))", text: note.plain))
        }
        if let draft = drafts[person.id], !draft.isEmpty { topics.append(Topic(kind: .draft, title: "Unfinished note", text: draft.text)) }
        return topics
    }

    /// Brings back someone who was ticked off or put off, where a press did it.
    func undo(_ pick: Daily.Pick) -> (() -> Void)? {
        let nudge = pick.nudge
        if graph.hidden(nudge, at: now) != nil { return { self.perform { try self.store.undismiss(nudge) } } }
        if let reminder = nudge.reminder { return { self.perform { try self.store.finish(reminder, at: nil) } } }
        return nil
    }
}

/// Something to talk about with someone.
struct Topic: Identifiable {
    enum Kind {
        case last, known, note
        /// It is being written on their page.
        case draft
    }
    let kind: Kind
    let title: String?
    let text: String
    var id: Kind { kind }
    /// The text in one paragraph.
    var line: String { text.replacingOccurrences(of: "\n", with: " ") }
}

/// The two ways to do what a nudge asks for, the main one first.
struct NudgeButtons: View {
    let nudge: Nudge
    let person: Person
    @Binding var sheet: PersonSheet?
    /// Whether they share the card's width.
    var fills = true
    /// Whether they are on a card in the person's color, and not on a white one.
    var isOnColor = true
    /// Whether there is only room for the main one.
    var isOnlyMain = false
    var padding: CGFloat = 10
    let height: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        switch nudge.kind {
        case .promise:
            button("Done", "checkmark", isFirst: true) { model.perform { if let reminder = nudge.reminder { try model.store.finish(reminder, at: model.now) } } }
            if !isOnlyMain { message() }
        case .plan:
            button("Pick a day", "calendar", isFirst: true) { sheet = .plan(nudge) }
            if !isOnlyMain { message() }
        case .keepInTouch, .afterMeeting:
            call(isFirst: true)
            if !isOnlyMain { message() }
        case .remembrance: button("Done", "checkmark", isFirst: true) { model.dismiss(nudge) }
        case .birthday, .replyOwed:
            message(isFirst: true)
            if !isOnlyMain { call() }
        }
    }

    private func message(isFirst: Bool = false) -> some View {
        button("Message", "bubble.left", isFirst: isFirst) { sheet = .message }.reachPopover(.message, person: person, sheet: $sheet)
    }

    private func call(isFirst: Bool = false) -> some View {
        button("Call", "phone", isFirst: isFirst) { sheet = .call }.reachPopover(.call, person: person, sheet: $sheet)
    }

    private func button(_ title: String, _ symbol: String, isFirst: Bool = false, action: @escaping () -> Void) -> some View {
        let hue = Theme.hue(person.id)
        return Button(title, systemImage: symbol, action: action).buttonStyle(PillStyle(weight: isFirst ? .filled(hue) : isOnColor ? .raised(hue) : .tinted(hue), fills: fills, padding: padding, height: height))
    }
}

#if os(iOS)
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
                            // them. A tap leads there.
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
            // The iPad starts at the first card, and a new width can leave it at
            // another one.
            .onChange(of: width) { scroll.scrollTo(page, anchor: .center) }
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
                .padding(.horizontal, Theme.margin).padding(.top, 8).padding(.bottom, 12)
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
            if daily.picks.count <= Daily.limit { faces(daily, page) } else { manyFaces(daily, page) }
            // The iPad has a tab for them, and room for the pen here.
            if Theme.isDense { PenButton() } else {
                Button { model.showsSettings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 18, weight: .medium)).foregroundStyle(Hue.plum.ink).frame(width: 40, height: 44).contentShape(.rect)
                        .overlay(alignment: .topTrailing) { if model.syncDecisions > 0 { Circle().fill(Theme.danger).frame(width: 9, height: 9).padding(.top, 8).padding(.trailing, 5) } }
                }.buttonStyle(.plain).accessibilityLabel("Settings").accessibilityValue(model.syncDecisions > 0 ? "\(model.syncDecisions) to review" : "")
            }
        }
    }

    /// As wide as three, with the edge of a fourth, and scrolls along with the
    /// cards. A row of its own would push the card's buttons off the screen.
    private func manyFaces(_ daily: Daily, _ page: DeckPage) -> some View {
        let count = CGFloat(daily.picks.count), spacing: CGFloat = 2, all = count * Self.faceWidth + (count - 1) * spacing
        return ScrollViewReader { scroll in
            ScrollView(.horizontal) { HStack(spacing: spacing) { faces(daily, page) } }
                .scrollIndicators(.never)
                .frame(width: min(all, Theme.fit(130, iPad: 320, mac: 320)))
                .onChange(of: page) { _, now in withAnimation(.snappy) { scroll.scrollTo(now, anchor: .center) } }
                // Whoever is up first may be further along.
                .onAppear { scroll.scrollTo(page, anchor: .center) }
        }
    }

    private static let faceWidth: CGFloat = 38

    private func faces(_ daily: Daily, _ page: DeckPage) -> some View {
        ForEach(daily.picks) { one in
            if let person = model.graph.person(one.id) {
                let isShown = page == .person(one.id)
                Button { picked = .person(one.id) } label: {
                    Avatar(person, size: 32).frame(width: Self.faceWidth, height: Self.faceWidth)
                        .overlay { if isShown { Circle().strokeBorder(Theme.accent, lineWidth: 2) } }
                        // Or the initials show through the photo.
                        .compositingGroup()
                        .opacity(one.state == .open || isShown ? 1 : 0.4)
                }
                .buttonStyle(.plain).id(DeckPage.person(one.id))
                .accessibilityLabel(person.name + (one.state == .open ? "" : ", done"))
                .accessibilityAddTraits(isShown ? .isSelected : [])
            }
        }
    }

    private func hasMore(_ daily: Daily) -> Bool { !model.missingNotes.isEmpty || !daily.next.isEmpty }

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

    private static let text: CGFloat = 16

    var body: some View { if let person = model.graph.person(pick.id) { card(person) } }

    private func card(_ person: Person) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { navigator.open(.page(person.id)) } label: {
                    HStack(spacing: 14) {
                        RingAvatar(person, in: model, size: 94, track: Theme.raised)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(person.name).font(.system(size: 27, weight: .bold)).tracking(-0.3).lineLimit(2).minimumScaleFactor(0.7)
                            if let about = person.about { Text(about).font(.system(size: Theme.text)).lineLimit(2) }
                        }.multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityHint("Opens their page")
            }
            Text(model.phrases.reason(nudge, person)).font(.system(size: 20, weight: .semibold)).tracking(-0.2).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4).padding(.vertical, 4)
            ForEach(model.topics(person)) { topic in
                if topic.kind == .draft {
                    Button { navigator.open(.page(person.id)) } label: { box(topic) }.buttonStyle(.plain).accessibilityHint("Opens their page")
                } else { box(topic) }
            }
            OthersToWriteTo(nudge: nudge, isOnColor: true)
            Spacer(minLength: 8)
            if model.opened.flatMap({ model.graph.resolve($0.person) }) == person.id { ReachOutcome(person: person) }
            if pick.state == .open { actions(person) } else { settled }
        }
        .foregroundStyle(hue.ink)
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onCard(hue.tint, radius: 32, hasShadow: false)
        .modifier(PersonSheets(sheet: $sheet, person: person))
        .modifier(CardHeight(least: height))
    }

    private func box(_ topic: Topic) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title = topic.title { Text(title).font(.system(size: 13, weight: .semibold)) }
            Text(topic.line).font(.system(size: Self.text, weight: topic.title == nil ? .semibold : .regular)).lineLimit(3).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 15).padding(.vertical, 12)
        .background(Theme.raised.opacity(0.75), in: .rect(cornerRadius: 18))
    }

    @ViewBuilder private func actions(_ person: Person) -> some View {
        HStack(spacing: 8) {
            NudgeButtons(nudge: nudge, person: person, sheet: $sheet, height: Self.buttonHeight)
        }
        PutOffMenu(nudge: nudge) {
            Text("Not today").font(.system(size: Self.text, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
        }.buttonStyle(.plain).padding(.vertical, -4)
    }

    private static let buttonHeight: CGFloat = 54

    /// For someone who was picked from the faces again.
    private var settled: some View {
        HStack {
            Label(pick.state == .done ? "Done today" : model.back(nudge), systemImage: pick.state == .done ? "checkmark" : "clock").font(.system(size: Theme.sectionTitle, weight: .semibold))
            Spacer()
            if let undo = model.undo(pick) { Button("Undo", action: undo).buttonStyle(.pill(.raised(hue))) }
        }.padding(.horizontal, 6).frame(minHeight: Self.buttonHeight)
    }
}

/// Once everyone is done, what comes next.
private struct TodayDone: View {
    let daily: Daily
    @Environment(AppModel.self) private var model
    @Environment(\.cardHeight) private var height

    /// How many fit side by side on an iPhone.
    private static let mostFaces = 5

    var body: some View {
        VStack(spacing: 18) {
            if model.people.isEmpty { nobodyYet } else {
                if !daily.picks.isEmpty {
                    HStack(spacing: -10) {
                        let shown = daily.picks.count > Self.mostFaces ? Self.mostFaces - 1 : daily.picks.count
                        ForEach(daily.picks.prefix(shown)) { pick in
                            if let person = model.graph.person(pick.id) { Avatar(person, size: 62).padding(3).background(Theme.card, in: .circle) }
                        }
                        if shown < daily.picks.count {
                            Text("+\(daily.picks.count - shown)").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.muted)
                                .frame(width: 62, height: 62).background(Theme.line, in: .circle).padding(3).background(Theme.card, in: .circle)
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
            Text("Turn on sync on your Mac, then add this \(AppModel.device).").foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }.padding(.vertical, 40)
    }
}

/// What else there is: meetings without a note, and the next days.
private struct DayLists: View {
    let daily: Daily
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    private static let most = 8

    var body: some View {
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
#endif

// MARK: The rows of a list

/// Someone in today's lists, with one line about why.
struct DayRow: View {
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

/// An event of today, with whoever is there.
struct SeeingRow: View {
    let event: Event
    var isSelected = false
    let open: (EntityID) -> Void
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        let others = event.people.dropFirst().compactMap { model.graph.person($0)?.firstName }
        if let first = event.people.first {
            DayRow(person: first, detail: model.detail(of: event) + (others.isEmpty ? "" : ", with \(others.formatted(.list(type: .and)))"), isSelected: isSelected) { open(first) }
                .contextMenu { Button("Who is there", systemImage: "person.2") { navigator.event = OpenedEvent(id: event.id) } }
        } else {
            Button { navigator.event = OpenedEvent(id: event.id) } label: {
                HStack(spacing: Theme.fit(12, iPad: 11, mac: 9)) {
                    NobodyYet(size: Theme.fit(46, iPad: 44, mac: 36))
                    TwoLines(title: event.title, detail: (event.isAllDay ? "All day" : model.phrases.time(event.date)) + ", " + (event.suggestions.isEmpty ? "add people" : "with whom?")).font(.system(size: Theme.text)).lineLimit(1)
                    Spacer(minLength: 0)
                }.modifier(DayRowShape(hue: nil))
            }.buttonStyle(.plain)
        }
    }
}

#if os(iOS)
// MARK: A list with someone beside it

/// On a wide iPad, the whole day is in a list.
private struct TodayColumns: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        let daily = model.daily, shown = shown(daily)
        HStack(spacing: 0) {
            ListColumn {
                header
                if daily.picks.isEmpty, daily.seeing.isEmpty, daily.next.isEmpty, model.missingNotes.isEmpty {
                    Text(model.people.isEmpty ? "No people yet" : "Nothing planned").foregroundStyle(Theme.muted).padding(.top, 18)
                }
                if !daily.picks.isEmpty {
                    title("Get in touch", daily.doneCount == 0 ? "\(daily.picks.count) \(daily.picks.count == 1 ? "person" : "people")" : "\(daily.doneCount) of \(daily.picks.count) done")
                    ForEach(daily.picks) { pick in
                        DayRow(person: pick.id, detail: pick.nudge.kind == .keepInTouch ? pick.nudge.detail : pick.nudge.title, isSelected: shown == .card(pick.id), isDone: pick.state != .open) { navigator.picked = .card(pick.id) }
                            .contextMenu { if pick.state != .open, model.graph.hidden(pick.nudge, at: model.now) != nil { Button("Undo") { model.perform { try model.store.undismiss(pick.nudge) } } } }
                    }
                }
                if !daily.seeing.isEmpty {
                    title("Seeing")
                    ForEach(daily.seeing) { event in SeeingRow(event: event, isSelected: shown == event.people.first.map(BesideToday.page)) { navigator.picked = .page($0) } }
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
                case nil: NobodyToday()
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
            .environment(\.cardHeight, min(max(420, space.size.height - 32), 700))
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
        }.padding(.top, 18).padding(.bottom, 4)
    }
}
#endif

/// Before there is anyone.
struct NobodyToday: View {
    @Environment(AppModel.self) private var model

    var body: some View {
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
