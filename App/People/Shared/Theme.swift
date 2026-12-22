import PeopleKit
import SwiftUI

extension Color {
    /// The system may ask for either version from any thread.
    nonisolated init(light: UInt32, dark: UInt32) {
        @Sendable func parts(_ hex: UInt32) -> (Double, Double, Double) {
            (Double(hex >> 16 & 0xFF) / 255, Double(hex >> 8 & 0xFF) / 255, Double(hex & 0xFF) / 255)
        }
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { @Sendable appearance in
            let (r, g, b) = parts(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        })
        #else
        self.init(uiColor: UIColor { @Sendable traits in
            let (r, g, b) = parts(traits.userInterfaceStyle == .dark ? dark : light)
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        })
        #endif
    }

    nonisolated init(hex: UInt32) { self.init(light: hex, dark: hex) }
}

/// The app itself is grey and white. Colour comes from people.
enum Theme {
    static let ink = Color(light: 0x16181D, dark: 0xF2F3F5)
    static let muted = Color(light: 0x5A606C, dark: 0xA3A9B5)
    static let line = Color(light: 0xE3E5EA, dark: 0x2E3138)
    static let page = Color(light: 0xF1F2F5, dark: 0x0F1013)
    static let card = Color(light: 0xFFFFFF, dark: 0x1C1E23)
    static let quiet = Color(light: 0xF1F2F5, dark: 0x2A2D34)
    static let danger = Color(hex: 0xC4231C)
    static let unnamed = Color(light: 0xD6DAE2, dark: 0x3A3E47)

    /// Text on top of a person's colour, which is bright in both appearances.
    static let onColour = Color(hex: 0x16181D)
    static let sky = Color(hex: 0x45C4EA)
    static let green = Color(hex: 0x2CC295)
    static let yellow = Color(hex: 0xFFC21F)
    static let orange = Color(hex: 0xFF7A45)

    static let people: [Color] = [
        orange, green, yellow, Color(hex: 0x5B9BFF), Color(hex: 0xFF6FA8), Color(hex: 0xB6D938), Color(hex: 0xA78BFF), sky,
    ]

    static func colour(_ person: EntityID) -> Color { people[PersonSummary.colour(of: person)] }
    static func colour(_ summary: PersonSummary) -> Color { summary.colour.map { people[$0] } ?? unnamed }
}

struct Avatar: View {
    let initials: String
    let colour: Color
    var size: CGFloat = 44

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.36, weight: .bold))
            .foregroundStyle(colour == Theme.unnamed ? Theme.ink : Theme.onColour)
            .frame(width: size, height: size)
            .background(colour, in: .circle)
            .accessibilityHidden(true)
    }
}

extension Avatar {
    init(_ person: Person, size: CGFloat = 44) { self.init(initials: person.initials, colour: Theme.colour(person.id), size: size) }
    init(_ summary: PersonSummary, size: CGFloat = 44) { self.init(initials: summary.initials, colour: Theme.colour(summary), size: size) }
}

/// Rounded buttons in the three weights the design uses.
struct PillStyle: ButtonStyle {
    enum Weight { case primary, plain, quiet, danger, onColour, whiteOnColour }
    var weight: Weight = .primary
    var fills = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let (background, text): (Color, Color) = switch weight {
        case .primary: (Theme.ink, Theme.page)
        case .plain: (Theme.card, Theme.ink)
        case .quiet: (Theme.quiet, Theme.ink)
        case .danger: (Theme.danger, .white)
        case .onColour: (Theme.onColour, .white)
        case .whiteOnColour: (.white, Theme.onColour)
        }
        configuration.label
            .font(.system(size: AppModel.isMac ? 14 : 15, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(text)
            .padding(.horizontal, 16)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: AppModel.isMac ? 34 : 44)
            .background(background, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

extension ButtonStyle where Self == PillStyle {
    static func pill(_ weight: PillStyle.Weight = .primary, fills: Bool = false) -> PillStyle { PillStyle(weight: weight, fills: fills) }
}

/// A white rounded box with lines between its rows.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Theme.line.frame(height: 1) }
                    row.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(Theme.card)
        .clipShape(.rect(cornerRadius: 18))
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4).padding(.top, 22).padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct PageTitle: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: AppModel.isMac ? 28 : 34, weight: .bold)).tracking(-0.8).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).foregroundStyle(Theme.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

/// A label on the left and a value on the right.
struct FactRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer(minLength: 16)
            Text(value).foregroundStyle(Theme.ink).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.system(size: 15))
        .padding(.horizontal, 16).padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }
}

struct TwoLines: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.semibold).foregroundStyle(Theme.ink)
            Text(detail).font(.system(size: 14)).foregroundStyle(Theme.muted)
        }
    }
}

extension View {
    func problemAlert(_ problem: Binding<String?>) -> some View {
        alert("Something went wrong", isPresented: .init(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK") {}
        } message: { Text(problem.wrappedValue ?? "") }
    }
}
