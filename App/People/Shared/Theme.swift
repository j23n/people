import PeopleKit
import SwiftUI

extension Color {
    /// The system may ask for either version from any thread.
    nonisolated init(light: UInt32, dark: UInt32, lightOpacity: Double = 1, darkOpacity: Double = 1) {
        @Sendable func parts(_ hex: UInt32) -> (Double, Double, Double) {
            (Double(hex >> 16 & 0xFF) / 255, Double(hex >> 8 & 0xFF) / 255, Double(hex & 0xFF) / 255)
        }
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { @Sendable appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let (r, g, b) = parts(isDark ? dark : light)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: isDark ? darkOpacity : lightOpacity)
        })
        #else
        self.init(uiColor: UIColor { @Sendable traits in
            let isDark = traits.userInterfaceStyle == .dark
            let (r, g, b) = parts(isDark ? dark : light)
            return UIColor(red: r, green: g, blue: b, alpha: isDark ? darkOpacity : lightOpacity)
        })
        #endif
    }

    nonisolated init(hex: UInt32) { self.init(light: hex, dark: hex) }
}

/// One colour in three strengths. The ink is readable on the other two.
struct Hue {
    /// Fills cards and headers.
    let tint: Color
    /// Fills small things, such as avatars.
    let mid: Color
    /// Text and icons.
    let ink: Color

    static let orange = Hue(tint: Color(light: 0xFFE9DC, dark: 0x44241B), mid: Color(light: 0xFFCFB3, dark: 0x743414), ink: Color(light: 0x85380F, dark: 0xFFDBC6))
    static let green = Hue(tint: Color(light: 0xDDF4E8, dark: 0x17312E), mid: Color(light: 0xB5E6CF, dark: 0x134F3D), ink: Color(light: 0x0F5A41, dark: 0xC8ECDB))
    static let yellow = Hue(tint: Color(light: 0xFFF1C9, dark: 0x392B15), mid: Color(light: 0xFBDF90, dark: 0x5D4208), ink: Color(light: 0x694A00, dark: 0xFCE7AC))
    static let blue = Hue(tint: Color(light: 0xE0EBFF, dark: 0x1F2B4A), mid: Color(light: 0xBFD5FF, dark: 0x234179), ink: Color(light: 0x23498A, dark: 0xCFE0FF))
    static let pink = Hue(tint: Color(light: 0xFFE4EC, dark: 0x471C33), mid: Color(light: 0xFFC5D7, dark: 0x792248), ink: Color(light: 0x8C234E, dark: 0xFFD4E1))
    static let lime = Hue(tint: Color(light: 0xEDF5CF, dark: 0x2D3019), mid: Color(light: 0xD5E699, dark: 0x424D11), ink: Color(light: 0x48570B, dark: 0xE0ECB2))
    static let violet = Hue(tint: Color(light: 0xEBE5FF, dark: 0x2F244E), mid: Color(light: 0xD4C8FF, dark: 0x463484), ink: Color(light: 0x4D3897, dark: 0xDFD6FF))
    static let sky = Hue(tint: Color(light: 0xDBF1F8, dark: 0x182F3D), mid: Color(light: 0xB1E0EF, dark: 0x144A5D), ink: Color(light: 0x115468, dark: 0xC4E8F3))
    static let plum = Hue(tint: Color(light: 0xECE6F6, dark: 0x372E4A), mid: Color(light: 0xD9CCEF, dark: 0x55447A), ink: Color(light: 0x5F4A8C, dark: 0xDCCFF8))
    static let grey = Hue(tint: Color(light: 0xECEAF0, dark: 0x2A2533), mid: Color(light: 0xDEDAE6, dark: 0x443D50), ink: Color(light: 0x4F475D, dark: 0xDDD7E6))
}

/// The app itself is white, lavender and plum. Other colours come from people.
enum Theme {
    static let ink = Color(light: 0x322B3D, dark: 0xF1EDF6)
    static let muted = Color(light: 0x6B6478, dark: 0xAEA6BB)
    static let page = Color(light: 0xF6F4F9, dark: 0x17141C)
    static let card = Color(light: 0xFFFFFF, dark: 0x241F2C)
    /// A box inside a card.
    static let quiet = Color(light: 0xF4F1F8, dark: 0x2F2939)
    static let accent = Color(light: 0x5F4A8C, dark: 0xCDBDF2)
    /// Behind the sidebar's selected row, whose text macOS makes white.
    static let selection = Color(light: 0x5F4A8C, dark: 0x7560AB)
    static let danger = Color(light: 0xB5382F, dark: 0xFF9D90)
    /// Text on the accent, a hue's ink or the danger colour, which are dark in
    /// light mode and light in dark mode.
    static let onInk = Color(light: 0xFFFFFF, dark: 0x241F2C)
    /// Buttons and boxes on a tinted card.
    static let raised = Color(light: 0xFFFFFF, dark: 0xFFFFFF, darkOpacity: 0.12)
    /// Between the sections of a column, and beside it.
    static let line = Color(light: 0xE9E4F0, dark: 0x3A3345)
    static let shadow = Color(light: 0x3E2C60, dark: 0x000000, lightOpacity: 0.07, darkOpacity: 0)
    /// Text on a white box that stays white in dark mode, for codes to scan.
    static let onWhite = Color(hex: 0x322B3D)

    /// `PersonSummary.colour(of:)` picks from these, so their order stays.
    static let people: [Hue] = [.orange, .green, .yellow, .blue, .pink, .lime, .violet, .sky]

    // MARK: Sizes

    /// The Mac and the iPad fit more on the screen than the iPhone.
    static func fit<Value>(_ iPhone: Value, iPad: Value, mac: Value) -> Value {
        switch AppModel.device { case "Mac": mac; case "iPad": iPad; default: iPhone }
    }

    /// Whether the app is on a Mac or an iPad.
    static let isDense = AppModel.device != "iPhone"

    /// Most text, and the text below or beside it.
    static let text: CGFloat = fit(15, iPad: 15, mac: 13)
    static let small: CGFloat = fit(14, iPad: 13, mac: 12)
    static let sectionTitle: CGFloat = fit(17, iPad: 16, mac: 14)
    /// Left and right of a page.
    static let margin: CGFloat = fit(16, iPad: 16, mac: 20)
    /// The corners of a card, and of a box inside one.
    static let radius: CGFloat = fit(24, iPad: 18, mac: 14)
    static let innerRadius: CGFloat = fit(16, iPad: 12, mac: 9)
    /// Above and below a row in a card, from what the iPhone has there.
    static func row(_ iPhone: CGFloat) -> CGFloat { fit(iPhone, iPad: iPhone - 2, mac: iPhone - 4) }

    static func hue(_ person: EntityID) -> Hue { people[PersonSummary.colour(of: person)] }
    /// Groups next to each other never have the same one.
    static func hue(ofGroup group: String, in groups: [String]) -> Hue { people[(groups.firstIndex(of: group) ?? 0) % people.count] }
    static func hue(_ summary: PersonSummary) -> Hue { summary.colour.map { people[$0] } ?? .grey }
}

/// Someone's photo, or their initials where there is none.
struct Avatar: View {
    let initials: String
    let hue: Hue
    var size: CGFloat = Self.normal
    var photo: Photo?
    @Environment(AppModel.self) private var model
    @State private var loaded: (photo: Photo, image: CGImage)?

    static let normal: CGFloat = Theme.fit(44, iPad: 38, mac: 32)

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.36, weight: .bold))
            .foregroundStyle(hue.ink)
            .frame(width: size, height: size)
            .background(hue.mid, in: .circle)
            .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill().clipShape(.circle) } }
            .accessibilityHidden(true)
            .task(id: photo) {
                // Another avatar may have loaded it since this one was drawn, and
                // only `loaded` draws it again.
                guard let photo, loaded?.photo != photo, let found = await PhotoCache.load(photo, from: model.store.photos) else { return }
                if !Task.isCancelled { loaded = (photo, found) }
            }
    }

    private var image: CGImage? {
        guard let photo else { return nil }
        return loaded?.photo == photo ? loaded?.image : PhotoCache.image(photo)
    }
}

extension Avatar {
    init(_ person: Person, size: CGFloat = Avatar.normal) { self.init(initials: person.initials, hue: Theme.hue(person.id), size: size, photo: person.photo) }
    init(_ summary: PersonSummary, size: CGFloat = Avatar.normal) { self.init(initials: summary.initials, hue: Theme.hue(summary), size: size, photo: summary.photo) }
}

/// Photos that were shown lately, in memory only.
enum PhotoCache {
    /// Pixels, which is enough for the largest avatar.
    private static let side = 240
    private static let images = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 200
        return cache
    }()

    private static func key(_ photo: Photo) -> NSString { "\(photo.id) \(photo.version)" as NSString }
    static func image(_ photo: Photo) -> CGImage? { images.object(forKey: key(photo)) }

    /// Reads it in the background, because an import can hold up the database.
    static func load(_ photo: Photo, from store: PhotoStore) async -> CGImage? {
        if let image = image(photo) { return image }
        let side = side
        guard let image = await Task.detached(operation: { (try? store.data(photo)).flatMap { PhotoImage.read($0, side: side) } }).value else { return nil }
        images.setObject(image, forKey: key(photo))
        return image
    }
}

/// Rounded buttons in the weights the design uses.
struct PillStyle: ButtonStyle {
    enum Weight {
        case primary, plain, quiet, danger
        /// Beside another button on a page, before a question that asks again.
        case plainDanger
        /// On a card in this hue: the main button, the one beside it, and one that is on.
        case filled(Hue), raised(Hue), marked(Hue)
        /// On a column, beside a main button in this hue.
        case tinted(Hue)
        /// Without a background, for something that is on already.
        case clear
    }
    var weight: Weight = .primary
    var fills = false
    /// Left and right of the text.
    var padding: CGFloat = Self.normalPadding
    var height: CGFloat = Theme.fit(44, iPad: 38, mac: 28)
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isInColumn) private var isInColumn

    static let normalPadding: CGFloat = Theme.fit(16, iPad: 14, mac: 12)

    func makeBody(configuration: Configuration) -> some View {
        let (background, text): (Color, Color) = switch weight {
        case .primary: (Theme.accent, Theme.onInk)
        case .plain: (isInColumn ? Theme.quiet : Theme.card, Theme.ink)
        case .quiet: (Hue.plum.tint, Hue.plum.ink)
        case .danger: (Theme.danger, Theme.onInk)
        case .plainDanger: (Theme.card, Theme.danger)
        case let .filled(hue): (hue.ink, Theme.onInk)
        case let .raised(hue): (Theme.raised, hue.ink)
        case let .marked(hue): (hue.mid, hue.ink)
        case let .tinted(hue): (hue.tint, hue.ink)
        case .clear: (.clear, Theme.accent)
        }
        configuration.label
            .font(.system(size: Theme.text, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(text)
            .padding(.horizontal, padding)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: height)
            .background(background, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

extension ButtonStyle where Self == PillStyle {
    static func pill(_ weight: PillStyle.Weight = .primary, fills: Bool = false, padding: CGFloat = PillStyle.normalPadding) -> PillStyle {
        PillStyle(weight: weight, fills: fills, padding: padding)
    }
}

extension EnvironmentValues {
    /// Whether the view is in the white column beside a list. Its sections have
    /// lines between them, not cards around them.
    @Entry var isInColumn = false
}

extension View {
    /// Puts the view on a rounded card. A long list goes without the shadow,
    /// which is slow to draw around thousands of rows.
    func onCard(_ colour: Color? = nil, radius: CGFloat = Theme.radius, hasShadow: Bool = true) -> some View {
        background { CardShape(colour: colour, radius: radius, hasShadow: hasShadow) }.contentShape(.rect(cornerRadius: radius))
    }
}

extension View {
    /// Puts a row of a long list on its part of one card. The rows stay direct
    /// parts of the page's lazy stack: one lazy stack inside another can leave
    /// the page blank after a jump to its end.
    func onCard(isFirst: Bool, isLast: Bool) -> some View {
        let edge: CGFloat = Theme.fit(6, iPad: 5, mac: 4), top = isFirst ? Theme.radius : 0, bottom = isLast ? Theme.radius : 0
        return padding(.top, isFirst ? edge : 0).padding(.bottom, isLast ? edge : 0)
            .background(Theme.card, in: .rect(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top))
    }
}

private struct CardShape: View {
    let colour: Color?
    let radius: CGFloat
    let hasShadow: Bool
    @Environment(\.isInColumn) private var isInColumn

    var body: some View {
        // A white card wouldn't show on a white column.
        RoundedRectangle(cornerRadius: radius).fill(colour ?? (isInColumn ? Theme.quiet : Theme.card))
            .shadow(color: hasShadow && !isInColumn ? Theme.shadow : .clear, radius: 12, y: 6)
    }
}

/// A white rounded box with rows in it. In a column, only the rows.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.isInColumn) private var isInColumn

    var body: some View {
        if isInColumn {
            // The rows keep 16 points from the card's edge, which isn't there.
            rows.padding(.horizontal, -16)
        } else {
            rows.padding(.vertical, Theme.fit(6, iPad: 5, mac: 4)).onCard()
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { $0.frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
    }
}

struct SectionTitle: View {
    let text: String
    /// Whether it goes without a line above it in a column.
    let isFirst: Bool
    @Environment(\.isInColumn) private var isInColumn
    init(_ text: String, isFirst: Bool = false) { (self.text, self.isFirst) = (text, isFirst) }

    var body: some View {
        Text(text).font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, isInColumn ? 0 : 4)
            .padding(.top, hasLine ? Theme.fit(20, iPad: 16, mac: 14) : Theme.fit(22, iPad: 18, mac: 16))
            .padding(.bottom, Self.bottom)
            .accessibilityAddTraits(.isHeader)
            .overlay(alignment: .top) { if hasLine { Theme.line.frame(height: 1) } }
            .padding(.top, hasLine ? Theme.fit(24, iPad: 18, mac: 14) : 0)
    }

    static let bottom: CGFloat = Theme.fit(8, iPad: 6, mac: 5)
    private var hasLine: Bool { isInColumn && !isFirst }
}

struct PageTitle: View {
    let title: String
    var subtitle: String?
    /// Puts the subtitle beside the title, not below it.
    var isOnOneLine = false

    var body: some View {
        let layout = isOnOneLine ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
        layout {
            Text(title).font(.system(size: Theme.fit(34, iPad: 28, mac: 22), weight: .bold)).tracking(-0.3).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).foregroundStyle(Theme.muted).lineLimit(isOnOneLine ? 1 : nil) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

/// A label on the left and a value on the right. In a column, the values start
/// below each other.
struct FactRow: View {
    let label: String
    let value: String
    var url: URL?
    /// For an address or a number, which can't be broken.
    var isOneLine = false
    @Environment(\.isInColumn) private var isInColumn

    /// Where the values start in a column.
    static let labelWidth: CGFloat = 96

    var body: some View {
        if isInColumn { inColumn } else { acrossCard }
    }

    private var inColumn: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label).font(.system(size: Theme.fit(14, iPad: 14, mac: 13))).foregroundStyle(Theme.muted).padding(.trailing, 12).frame(width: Self.labelWidth, alignment: .leading)
            Group {
                if let url { Link(value, destination: url).foregroundStyle(Theme.accent) } else { Text(value).foregroundStyle(Theme.ink).textSelection(.enabled) }
            }.lineLimit(isOneLine ? 1 : nil).truncationMode(.middle).minimumScaleFactor(0.75).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: Theme.text))
        .padding(.horizontal, 16).padding(.vertical, Theme.row(11))
        .accessibilityElement(children: .combine)
    }

    private var acrossCard: some View {
        HStack(alignment: .firstTextBaseline) {
            // Otherwise the row cuts a value that would fit, because its text
            // can be selected.
            Text(label).foregroundStyle(Theme.muted).fixedSize()
            Spacer(minLength: 16)
            if let url { Link(value, destination: url).foregroundStyle(Theme.accent).multilineTextAlignment(.trailing) } else {
                Text(value).foregroundStyle(Theme.ink).multilineTextAlignment(.trailing).textSelection(.enabled)
            }
        }
        .font(.system(size: Theme.text))
        .padding(.horizontal, 16).padding(.vertical, Theme.row(10))
        .accessibilityElement(children: .combine)
    }
}

/// A row that leads to another page.
struct LinkRow: View {
    let title: String
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).fontWeight(.semibold).foregroundStyle(Theme.ink).fixedSize()
                Spacer(minLength: 0)
                Text(value).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            }.padding(.horizontal, 16).padding(.vertical, Theme.row(12)).contentShape(.rect)
        }.buttonStyle(.plain)
    }
}

struct TwoLines: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.fit(2, iPad: 1, mac: 1)) {
            Text(title).fontWeight(.semibold).foregroundStyle(Theme.ink)
            if !detail.isEmpty { Text(detail).font(.system(size: Theme.small)).foregroundStyle(Theme.muted) }
        }
    }
}

struct BackButton: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { (self.title, self.action) = (title, action) }

    var body: some View {
        Button(title, systemImage: "chevron.left", action: action)
            .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, minHeight: Theme.fit(44, iPad: 40, mac: 28), alignment: .leading)
    }
}

extension View {
    /// Makes text without a size of its own smaller on the iPad.
    func denseText() -> some View { font(AppModel.device == "iPad" ? .subheadline : nil) }

    /// The room around a page that the sidebar or a tab opens.
    func pagePadding() -> some View {
        padding(.horizontal, Theme.margin).padding(.top, Theme.fit(16, iPad: 4, mac: 16)).padding(.bottom, Theme.fit(28, iPad: 20, mac: 20))
    }

    /// The room around a page of the Mac's Settings window that starts with a
    /// section's title, which has room above it already.
    func settingsPadding() -> some View { padding(.horizontal, Theme.margin).padding(.bottom, 20) }

    /// The room around a page that starts with a back button.
    func backPagePadding() -> some View {
        padding(.horizontal, Theme.margin).padding(.top, Theme.fit(16, iPad: 16, mac: 8)).padding(.bottom, Theme.fit(16, iPad: 16, mac: 20))
    }

    func colourCard(_ hue: Hue, padding: CGFloat = 20) -> some View {
        self.foregroundStyle(hue.ink).frame(maxWidth: .infinity, alignment: .leading).padding(padding)
            .onCard(hue.tint, hasShadow: false)
    }

    /// `isHere` is false while another window shows it.
    func problemAlert(_ problem: Binding<String?>, isHere: Bool = true) -> some View {
        alert("Something went wrong", isPresented: .init(get: { isHere && problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK") {}
        } message: { Text(problem.wrappedValue ?? "") }
    }
}
