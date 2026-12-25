import PeopleKit
import SwiftUI

/// A reason to get in touch, on the person's own page.
struct NudgeCard: View {
    let nudge: Nudge
    /// Whether it's in the person's color, to stand out in a white column.
    var isTinted = false
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model

    private var hue: Hue { Theme.hue(model.graph.resolve(nudge.person) ?? nudge.person) }

    var body: some View {
        Group {
            if isTinted {
                VStack(alignment: .leading, spacing: Theme.fit(12, iPad: 10, mac: 8)) {
                    text
                    HStack(spacing: 8) {
                        Button(title, action: act).buttonStyle(.pill(.filled(hue), fills: true))
                        Button("Later", action: putOff).buttonStyle(.pill(.raised(hue), fills: true))
                    }
                }.foregroundStyle(hue.ink).padding(Theme.fit(16, iPad: 14, mac: 12)).onCard(hue.tint, radius: Theme.innerRadius + 4)
            } else {
                HStack(spacing: 8) {
                    text.foregroundStyle(Theme.ink)
                    Button(title, action: act).buttonStyle(.pill(.tinted(hue)))
                    Button("Later", systemImage: "clock", action: putOff).labelStyle(.iconOnly).buttonStyle(.pill(.quiet, padding: Theme.fit(13, iPad: 11, mac: 7))).help("Later")
                }.padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12).onCard()
            }
        }.contextMenu {
            if let reminder = model.reminders(of: nudge.person).first(where: { $0.id == nudge.reminder }) { Button("Change", systemImage: "pencil") { sheet = .reminder(reminder) } }
            Button("Dismiss", systemImage: "bell.slash") { model.perform { try model.store.dismiss(nudge, at: model.now) } }
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(nudge.title).font(.system(size: Theme.fit(16, iPad: 15, mac: 13), weight: .bold))
            Text(nudge.detail).font(.system(size: Theme.small)).foregroundStyle(isTinted ? hue.ink : Theme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: String { nudge.action.title }
    private func putOff() { model.perform { try model.store.dismiss(nudge, until: model.tomorrow, at: model.now) } }
    private func act() { if let next = model.act(on: nudge) { sheet = next } }
}

extension Nudge.Action {
    var title: String {
        switch self {
        case .pickDate: "Pick a day"
        case .write: "Message"
        case .call: "Call"
        case .addNote: "Write"
        case .markDone: "Done"
        }
    }
}

extension AppModel {
    var tomorrow: Date { Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now }

    /// Does what a nudge asks for, or returns what to open for it.
    func act(on nudge: Nudge) -> PersonSheet? {
        switch nudge.action {
        case .pickDate: return .plan(nudge)
        case .write: return .message
        case .call: return .call
        case .addNote: write(about: nudge)
        case .markDone: if let reminder = nudge.reminder { perform { try store.finish(reminder, at: now) } }
        }
        return nil
    }
}
