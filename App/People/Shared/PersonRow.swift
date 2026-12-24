import PeopleKit
import SwiftUI

/// Someone in a list: when you were last in touch, and an icon for every app
/// that reaches them.
struct PersonRow: View {
    let person: PersonSummary
    /// Whether everything fits on one line, which it does on the Mac and on a wide iPad.
    var isWide = false
    var isSelected = false
    let open: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        if isWide { wide } else { narrow }
    }

    private var ways: [Reaching.Option] { model.ways(for: person) }
    private var ago: String { person.lastContact.map { model.phrases.ago($0.date) } ?? "Never" }
    private var headline: String { person.lastContact?.headline.replacingOccurrences(of: "\n", with: " ") ?? "" }

    private var wide: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Avatar(person, size: 36)
                        Text(person.name).fontWeight(.semibold)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(ago).frame(width: 110, alignment: .leading)
                    Text(headline).foregroundStyle(Theme.muted)
                        // Up to the first icon.
                        .padding(.trailing, -WayIcons.width * CGFloat(max(0, WayIcons.most - ways.count)))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 14)).lineLimit(1)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }.buttonStyle(.plain)
            WayIcons(name: person.name, ways: ways).frame(width: WayIcons.width * CGFloat(WayIcons.most), alignment: .trailing)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(isSelected ? Theme.hue(person).tint : .clear, in: .rect(cornerRadius: 18))
        .padding(.horizontal, 6)
    }

    /// The icons lie on top of the button, because a button can't hold others.
    private var narrow: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Avatar(person)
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
    static var width: CGFloat { AppModel.isMac ? 30 : 42 }
    static var height: CGFloat { AppModel.isMac ? 32 : 42 }
    static var circle: CGFloat { AppModel.isMac ? 26 : 34 }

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
