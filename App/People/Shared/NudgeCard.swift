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
                    OthersToWriteTo(nudge: nudge, isOnColor: true)
                    HStack(spacing: 8) {
                        Button(title, action: act).buttonStyle(.pill(.filled(hue), fills: true))
                        PutOffMenu(nudge: nudge) { Text("Later") }.buttonStyle(.pill(.raised(hue), fills: true))
                    }
                }.foregroundStyle(hue.ink).padding(Theme.fit(16, iPad: 14, mac: 12)).onCard(hue.tint, radius: Theme.innerRadius + 4)
            } else {
                VStack(alignment: .leading, spacing: Theme.fit(12, iPad: 10, mac: 8)) {
                    HStack(spacing: 8) {
                        text.foregroundStyle(Theme.ink)
                        Button(title, action: act).buttonStyle(.pill(.tinted(hue)))
                        PutOffMenu(nudge: nudge) { Label("Later", systemImage: "clock").labelStyle(.iconOnly) }.buttonStyle(.pill(.quiet, padding: Theme.fit(13, iPad: 11, mac: 7))).help("Later")
                    }
                    OthersToWriteTo(nudge: nudge)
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
    private func act() { if let next = model.act(on: nudge) { sheet = next } }
}

/// Brings someone back tomorrow, or on a later day that you choose.
struct PutOffMenu<Label: View>: View {
    let nudge: Nudge
    @ViewBuilder let label: Label
    @State private var isPickingDay = false
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            PutOffButtons(nudge: nudge, isPickingDay: $isPickingDay)
            Divider()
            Button("Dismiss", systemImage: "bell.slash") { model.dismiss(nudge) }
        } label: { label }
            .menuStyle(.button).menuIndicator(.hidden).menuOrder(.fixed)
            .popover(isPresented: $isPickingDay) { PutOffDay(nudge: nudge, isShown: $isPickingDay) }
            #if DEBUG
            // For Scripts/screenshots.sh.
            .onAppear { if UserDefaults.standard.string(forKey: "putOff") == nudge.person.name { isPickingDay = true } }
            #endif
    }
}

/// The days to choose from, in a menu.
struct PutOffButtons: View {
    let nudge: Nudge
    @Binding var isPickingDay: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(model.soon, id: \.title) { day in Button(day.title) { model.putOff(nudge, until: day.date) } }
        Button("Pick a day…", systemImage: "calendar") { isPickingDay = true }
    }
}

/// Any other day.
struct PutOffDay: View {
    let nudge: Nudge
    @Binding var isShown: Bool
    @State private var picked: Date?
    @Environment(AppModel.self) private var model

    var body: some View {
        let day = picked ?? model.tomorrow
        VStack(spacing: 12) {
            DatePicker("Day", selection: .init(get: { day }, set: { picked = $0 }), in: model.tomorrow..., displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
                // Not the one of the menu that it opens from.
                .buttonStyle(.automatic).frame(minWidth: Theme.fit(320, iPad: 320, mac: 220))
            Button("Remind me") {
                isShown = false
                model.putOff(nudge, until: day)
            }.buttonStyle(.pill(fills: true)).keyboardShortcut(.defaultAction)
        }.padding(12).presentationCompactAdaptation(.popover)
    }
}

/// The people who knew someone who died. Each opens their own page.
struct OthersToWriteTo: View {
    let nudge: Nudge
    /// Whether they are on a card in someone's color, and not on a white one.
    var isOnColor = false
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        if !nudge.others.isEmpty {
            Flow(spacing: 6) {
                ForEach(nudge.others, id: \.self) { id in
                    if let person = model.graph.person(id) {
                        let hue = Theme.hue(person.id)
                        Button { navigator.open(.page(person.id)) } label: {
                            HStack(spacing: 6) {
                                Avatar(person, size: Theme.fit(26, iPad: 24, mac: 18))
                                Text(person.firstName)
                            }
                        }
                        .buttonStyle(.pill(isOnColor ? .raised(hue) : .tinted(hue))).accessibilityLabel(person.name).accessibilityHint("Opens their page")
                    }
                }
            }
        }
    }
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

    /// The days to be reminded on that are one tap away.
    var soon: [(title: String, date: Date)] {
        let calendar = Calendar.current, today = calendar.startOfDay(for: now)
        func after(_ unit: Calendar.Component, _ count: Int) -> Date { calendar.date(byAdding: unit, value: count, to: today) ?? tomorrow }
        return [("Tomorrow", tomorrow), ("In a week", after(.day, 7)), ("In a month", after(.month, 1)), ("In 3 months", after(.month, 3))]
    }

    /// Does what a nudge asks for, or returns what to open for it.
    func act(on nudge: Nudge) -> PersonSheet? {
        switch nudge.action {
        case .pickDate: return .plan(nudge)
        case .write: return .message
        case .call: return .call
        case .addNote: write(about: nudge)
        case .markDone: if let reminder = nudge.reminder { perform { try store.finish(reminder, at: now) } } else { dismiss(nudge) }
        }
        return nil
    }
}
