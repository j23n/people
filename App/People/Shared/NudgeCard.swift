import PeopleKit
import SwiftUI

/// The one nudge that matters most, in the person's colour.
struct NudgeCard: View {
    let nudge: Nudge
    let person: Person
    @Binding var sheet: PersonSheet?
    /// On the person's own page, where the header already has their colour.
    var isInline = false
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                if !isInline { Avatar(initials: person.initials, colour: .white, size: 56) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(nudge.title).font(.system(size: isInline ? 19 : 23, weight: .bold)).tracking(-0.4)
                    Text(nudge.detail).font(.system(size: 15))
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button(nudge.actionTitle) { nudge.act(model, sheet: $sheet) }.buttonStyle(.pill(isInline ? .primary : .onColour, fills: true))
                Button("Later") { model.perform { try model.store.dismiss(nudge, until: model.tomorrow) } }.buttonStyle(.pill(isInline ? .quiet : .whiteOnColour, fills: true))
            }
        }
        .foregroundStyle(isInline ? Theme.ink : Theme.onColour)
        .padding(18)
        .background(isInline ? Theme.card : Theme.colour(person.id), in: .rect(cornerRadius: isInline ? 18 : 22))
        .contextMenu { Button("Don’t show this again") { model.perform { try model.store.dismiss(nudge) } } }
    }
}

extension AppModel {
    var tomorrow: Date { Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now }
}

extension Nudge {
    var actionTitle: String {
        switch action {
        case .pickDate: "Pick a date"
        case .write: "Write"
        case .call: "Call"
        case .addNote: "Add note"
        case .markDone: "Done"
        }
    }

    func act(_ model: AppModel, sheet: Binding<PersonSheet?>) {
        switch action {
        case .pickDate: sheet.wrappedValue = .plan(self)
        case .write: sheet.wrappedValue = .message
        case .call: sheet.wrappedValue = .call
        case .addNote: sheet.wrappedValue = .note(nil)
        case .markDone: if let reminder { model.perform { try model.store.finish(reminder) } }
        }
    }
}
