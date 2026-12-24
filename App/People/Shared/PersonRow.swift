import PeopleKit
import SwiftUI

/// Someone in a list: when you were last in touch, and an icon for every app
/// that reaches them.
struct PersonRow: View {
    let person: PersonSummary
    var style = Style.twoLines
    var isSelected = false
    let open: () -> Void
    @Environment(AppModel.self) private var model

    enum Style {
        /// The icons are below the name.
        case twoLines
        /// Everything on one line, with the latest message.
        case full
        /// One line without the message.
        case line
        /// One line without the icons.
        case short

        /// What a list this wide has room for. The icons are larger where
        /// fingers tap them.
        static func fitting(_ width: CGFloat) -> Style {
            if width >= Theme.fit(900, iPad: 800, mac: 700) { return .full }
            guard Theme.isDense else { return .twoLines }
            return width >= Theme.fit(580, iPad: 580, mac: 480) ? .line : .short
        }
    }

    var body: some View {
        if style == .twoLines { twoLines } else { oneLine }
    }

    private var ways: [Reaching.Option] { model.ways(for: person) }
    private var ago: String { person.lastContact.map { model.phrases.ago($0.date) } ?? "Never" }
    private var headline: String { person.lastContact?.headline.replacingOccurrences(of: "\n", with: " ") ?? "" }

    /// As wide as "23 months ago".
    private static let agoWidth: CGFloat = Theme.fit(110, iPad: 108, mac: 94)

    private var oneLine: some View {
        let ways = style == .short ? [] : ways
        let icons = WayIcons.width * CGFloat(ways.count), mostIcons = WayIcons.width * CGFloat(WayIcons.most)
        return Button(action: open) {
            HStack(spacing: 10) {
                Avatar(person, size: Theme.fit(36, iPad: 30, mac: 24))
                Text(person.name).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
                if style == .full {
                    // Up to the first icon. The messages start below each other.
                    Text(headline).foregroundStyle(Theme.muted).padding(.trailing, icons - mostIcons).frame(maxWidth: .infinity, alignment: .leading)
                }
                if style != .short { Color.clear.frame(width: style == .full ? mostIcons : icons, height: 1) }
                Text(ago).foregroundStyle(Theme.muted).frame(width: Self.agoWidth, alignment: .trailing)
            }
            .font(.system(size: Theme.fit(14, iPad: 15, mac: 13))).lineLimit(1)
            .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, Theme.fit(6, iPad: 6, mac: 3))
            .background(isSelected ? Theme.hue(person).tint : .clear, in: .rect(cornerRadius: Theme.fit(18, iPad: 12, mac: 9)))
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) { WayIcons(name: person.name, ways: ways).padding(.trailing, 20 + Self.agoWidth) }
        .padding(.horizontal, 6)
    }

    /// The icons lie on top of the button, because a button can't hold others.
    private var twoLines: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Avatar(person, size: 44)
                VStack(spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(person.name).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
                        Text(ago).font(.system(size: 14)).foregroundStyle(Theme.muted).fixedSize()
                    }
                    if !ways.isEmpty { Color.clear.frame(height: WayIcons.height) }
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, ways.isEmpty ? 10 : 6)
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomLeading) {
            WayIcons(name: person.name, ways: ways).padding(.leading, 70 - (WayIcons.width - WayIcons.circle) / 2).padding(.bottom, 6)
        }
        .background { if isSelected { RoundedRectangle(cornerRadius: 18).fill(Theme.hue(person).tint).padding(.horizontal, 6) } }
    }
}

/// Each icon opens the conversation, call or profile in another app.
struct WayIcons: View {
    let name: String
    let ways: [Reaching.Option]
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    /// The rows in a list keep room for this many.
    static let most = 6
    /// The circles are smaller than what can be tapped.
    static var width: CGFloat { Theme.fit(42, iPad: 38, mac: 26) }
    static var height: CGFloat { Theme.fit(42, iPad: 42, mac: 28) }
    static var circle: CGFloat { Theme.fit(34, iPad: 30, mac: 22) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ways) { way in
                Button { model.open(way, with: openURL) } label: {
                    ChannelIcon(channel: way.channel, size: Self.circle * 0.46)
                        .foregroundStyle(Hue.plum.ink)
                        .frame(width: Self.circle, height: Self.circle)
                        .background(Hue.plum.tint, in: .circle)
                        .frame(width: Self.width, height: Self.height)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("\(way.channel.name): \(way.identity.formatted)")
                .accessibilityLabel("\(way.channel.name), \(name)")
            }
        }
    }
}

/// The sign of an app or a kind of contact.
struct ChannelIcon: View {
    let channel: Channel
    let size: CGFloat

    var body: some View {
        switch channel {
        case .signal: Image("Signal").resizable().scaledToFit().frame(width: size * 1.15, height: size * 1.15)
        case .linkedin: Text(verbatim: "in").font(.system(size: size * 1.1, weight: .heavy))
        default: Image(systemName: symbol).font(.system(size: size, weight: .semibold))
        }
    }

    private var symbol: String {
        switch channel {
        case .message: "bubble.left"
        case .email: "envelope"
        case .facetime: "video"
        case .facetimeAudio: "headphones"
        default: "phone"
        }
    }
}
