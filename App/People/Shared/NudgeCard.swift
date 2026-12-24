import PeopleKit
import SwiftUI

/// A reason to get in touch, on the person's own page.
struct NudgeCard: View {
    let nudge: Nudge
    @Binding var sheet: PersonSheet?
    @Environment(AppModel.self) private var model
    @Environment(\.isInColumn) private var isInColumn

    var body: some View {
        // A column is white, so there the card has the person's color.
        let hue = isInColumn ? Theme.hue(model.graph.resolve(nudge.person) ?? nudge.person) : nil
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(nudge.title).font(.system(size: 19, weight: .bold)).tracking(-0.2)
                Text(nudge.detail).font(.system(size: 15))
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button(title, action: act).buttonStyle(.pill(hue.map(PillStyle.Weight.filled) ?? .primary, fills: true))
                Button("Tomorrow") { model.perform { try model.store.dismiss(nudge, until: model.tomorrow) } }.buttonStyle(.pill(hue.map(PillStyle.Weight.raised) ?? .quiet, fills: true))
            }
        }
        .foregroundStyle(hue?.ink ?? Theme.ink)
        .padding(18)
        .onCard(hue?.tint)
        .contextMenu { Button("Dismiss") { model.perform { try model.store.dismiss(nudge) } } }
    }

    private var title: String {
        switch nudge.action {
        case .pickDate: "Pick a date"
        case .write: "Message"
        case .call: "Call"
        case .addNote: "Add note"
        case .markDone: "Done"
        }
    }

    private func act() {
        switch nudge.action {
        case .pickDate: sheet = .plan(nudge)
        case .write: sheet = .message
        case .call: sheet = .call
        case .addNote: sheet = .note(nil)
        case .markDone: if let reminder = nudge.reminder { model.perform { try model.store.finish(reminder) } }
        }
    }
}

extension AppModel {
    var tomorrow: Date { Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now }
}
