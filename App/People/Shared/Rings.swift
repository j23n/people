import PeopleKit
import SwiftUI

/// Someone's face in a ring that shows how much time is left until you should
/// be in touch again. It's dashed once that is over, and gone without a circle.
struct RingAvatar: View {
    let initials: String
    let hue: Hue
    let photo: Photo?
    let ring: Ring
    /// Of the ring. The face takes the same room without one.
    var size: CGFloat
    /// The part of the ring that is over.
    var track = Theme.line

    private var line: CGFloat { max(2, min(3.5, size * 0.04)) }

    var body: some View {
        Avatar(initials: initials, hue: hue, size: size - 2 * (line + max(1.5, size * 0.035)), photo: photo)
            .frame(width: size, height: size)
            .overlay { circle.padding(line / 2) }
            .accessibilityHidden(true)
    }

    @ViewBuilder private var circle: some View {
        switch ring {
        case .none: EmptyView()
        case let .left(part):
            Circle().stroke(track, lineWidth: line)
            Circle().trim(from: 0, to: part).stroke(hue.ink, style: StrokeStyle(lineWidth: line, lineCap: .round)).rotationEffect(.degrees(-90))
        case .over: Circle().stroke(hue.ink, style: StrokeStyle(lineWidth: line, dash: [line * 1.9, line * 1.5]))
        }
    }
}

extension RingAvatar {
    init(_ summary: PersonSummary, now: Date, size: CGFloat, track: Color = Theme.line) {
        self.init(initials: summary.initials, hue: Theme.hue(summary), photo: summary.photo, ring: summary.ring(at: now), size: size, track: track)
    }

    init(_ person: Person, in model: AppModel, size: CGFloat, track: Color = Theme.line) {
        self.init(initials: person.initials, hue: Theme.hue(person.id), photo: person.photo, ring: model.summary(person.id)?.ring(at: model.now) ?? .none, size: size, track: track)
    }
}

/// Several titles next to each other of which one is on.
struct Segments<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, title in
                let isOn = selection == value
                Button { withAnimation(.snappy(duration: 0.2)) { selection = value } } label: {
                    Text(title).font(.system(size: Theme.small, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                        .padding(.horizontal, Theme.fit(8, iPad: 14, mac: 12))
                        .frame(maxWidth: .infinity, minHeight: Theme.fit(38, iPad: 32, mac: 22))
                        .background { if isOn { Capsule().fill(Theme.card) } }
                        .contentShape(.capsule)
                }.buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(3).background(Hue.plum.tint, in: .capsule)
    }
}

extension AppModel {
    /// "Close, every 2 months"
    func rhythm(of person: Person) -> String {
        guard let circle = person.circle else { return "No circle" }
        return person.intervalDays.map { "\(circle.title), \(phrases.every(days: $0))" } ?? circle.title
    }
}

/// Says how close someone is, and opens the choices.
struct CirclePill: View {
    let person: Person
    var weight = PillStyle.Weight.quiet
    var fills = false
    @Environment(AppModel.self) private var model
    @State private var isChoosing = false

    var body: some View {
        Button { isChoosing = true } label: {
            HStack(spacing: 6) {
                Text(model.rhythm(of: person))
                Image(systemName: "chevron.down").font(.system(size: Theme.fit(12, iPad: 11, mac: 10), weight: .semibold)).accessibilityHidden(true)
            }
        }
        .buttonStyle(.pill(weight, fills: fills))
        .accessibilityHint("Changes how often to be in touch")
        .chooser(isPresented: $isChoosing) { CircleChooser(id: person.id) }
        #if DEBUG
        // For Scripts/screenshots.sh.
        .onAppear { if UserDefaults.standard.bool(forKey: "circle") { isChoosing = true } }
        #endif
    }
}

extension View {
    /// A sheet on the iPhone, and beside the button on the others.
    @ViewBuilder func chooser(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
        if Theme.isDense {
            popover(isPresented: isPresented, arrowEdge: AppModel.isMac ? .bottom : .top) { content().frame(width: Theme.fit(360, iPad: 360, mac: 320)).environment(\.isInColumn, false) }
        } else {
            sheet(isPresented: isPresented) { content().presentationDetents([.fraction(0.72), .large]) }
        }
    }
}

/// How close someone is, which says how often to be in touch, and whether they
/// are there for work.
private struct CircleChooser: View {
    let id: EntityID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let person = model.graph.person(id) {
            let content = VStack(alignment: .leading, spacing: Theme.fit(8, iPad: 6, mac: 5)) {
                HStack {
                    Text("\(possessive(person.firstName)) circle").font(.system(size: Theme.fit(22, iPad: 18, mac: 15), weight: .bold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(.plain).font(.system(size: Theme.text, weight: .semibold)).foregroundStyle(Theme.accent).keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 4).padding(.bottom, Theme.fit(8, iPad: 4, mac: 3))
                CircleRows(selected: person.isPlaced || person.circle != nil ? .some(person.circle) : nil) { circle in model.perform { try model.store.setCircle(circle, of: id) } }
                if let days = person.intervalDays { own(person, days) }
                Segments(options: [(false, "Personal"), (true, "Work")], selection: .init(get: { person.isWork }, set: { value in model.perform { try model.store.setIsWork(value, of: id) } }))
                    .padding(.top, Theme.fit(8, iPad: 4, mac: 3))
            }.padding(Theme.fit(20, iPad: 16, mac: 14))
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }.background(Theme.page)
        }
    }

    private func own(_ person: Person, _ days: Int) -> some View {
        HStack(spacing: 6) {
            TwoLines(title: "Only for \(person.firstName)", detail: sentence(model.phrases.every(days: days))).lineLimit(1)
            Spacer(minLength: 0)
            step("More often", days, true)
            step("Less", days, false)
        }.padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8).onCard(radius: Theme.innerRadius + 4)
    }

    private func step(_ title: String, _ days: Int, _ isMoreOften: Bool) -> some View {
        let next = Phrases.interval(after: days, isMoreOften: isMoreOften)
        return Button(title) { if let next { model.perform { try model.store.setInterval(next, of: id) } } }.buttonStyle(.pill(.quiet)).fixedSize().disabled(next == nil)
    }
}

/// The three circles, and none.
struct CircleRows: View {
    /// Nil when nothing was chosen yet.
    let selected: SocialCircle??
    var suggested: SocialCircle?
    let choose: (SocialCircle?) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(SocialCircle.allCases) { circle in row(circle, circle.title, model.phrases.every(days: circle.intervalDays)) }
        row(nil, "No circle", "no reminders")
    }

    private func row(_ circle: SocialCircle?, _ title: String, _ detail: String) -> some View {
        let isOn = selected == .some(circle), isSuggested = circle != nil && circle == suggested, radius = Theme.innerRadius + 4
        return Button { choose(circle) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: Theme.fit(16, iPad: 15, mac: 13), weight: .semibold))
                    if isSuggested { Text("Suggested").font(.system(size: Theme.fit(13, iPad: 12, mac: 11), weight: .semibold)).foregroundStyle(Theme.accent) }
                }
                Spacer()
                Text(detail).font(.system(size: Theme.small)).foregroundStyle(isOn ? Theme.onInk : Theme.muted)
            }
            .foregroundStyle(isOn ? Theme.onInk : Theme.ink)
            .padding(.horizontal, 18).frame(minHeight: Theme.fit(58, iPad: 46, mac: 36))
            .onCard(isOn ? Theme.accent : nil, radius: radius)
            .overlay { if isSuggested { RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.accent, lineWidth: 2) } }
        }.buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// "Owen’s"
func possessive(_ name: String) -> String { "\(name)’s" }
