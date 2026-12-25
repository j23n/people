import PeopleKit
import SwiftUI

/// A reminder that isn't saved yet, such as one of a note that is being written.
nonisolated struct NewReminder: Identifiable, Codable, Sendable, Equatable {
    var id = UUID()
    /// Empty to talk to someone, whatever it is about.
    var title: String
    var date: Date
    /// Nil for whoever the note is about first.
    var person: EntityID?
}

/// Sets a reminder on a day, or changes one.
struct ReminderEditor: View {
    let heading: String
    /// Whom it can be about.
    let people: [EntityID]
    let save: (NewReminder) -> Void
    var delete: (() -> Void)?
    /// The first day that can be picked.
    private let earliest: Date?
    @State private var reminder: NewReminder
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// A new one about one of `people`, or about nobody yet.
    init(about people: [EntityID], save: @escaping (NewReminder) -> Void) {
        (heading, self.people, self.save, earliest) = ("Remind me", people, save, nil)
        _reminder = State(initialValue: NewReminder(title: "", date: .distantPast, person: nil))
    }

    init(changing reminder: NewReminder, about people: [EntityID], save: @escaping (NewReminder) -> Void, delete: @escaping () -> Void) {
        (heading, self.people, self.save, self.delete, earliest) = ("Reminder", people, save, delete, reminder.date)
        _reminder = State(initialValue: reminder)
    }

    var body: some View {
        FormSheet(title: heading, action: delete == nil ? "Add" : "Save", save: { save(reminder) }) {
            Section {
                TextField("What about", text: $reminder.title, prompt: Text(Reminder.untitled(about: person).title), axis: .vertical).labelsHidden()
                if people.count > 1 {
                    Picker("About", selection: .init(get: { reminder.person ?? people.first }, set: { reminder.person = $0 })) {
                        ForEach(people.compactMap { model.graph.person($0) }) { Text($0.name).tag(EntityID?.some($0.id)) }
                    }
                }
            } footer: { if isEmpty, person?.hasDied != true { Text("Without words, it’s done once you have been in touch") } }
            Section {
                Flow(spacing: 6) { ForEach(days, id: \.title) { day($0.title, $0.date) } }
                DatePicker("Day", selection: $reminder.date, in: min(earliest ?? model.tomorrow, model.tomorrow)..., displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
            }
            if let delete {
                Section {
                    Button("Delete reminder", role: .destructive) {
                        delete()
                        dismiss()
                    }
                }
            }
        }
        .onAppear { if delete == nil { reminder.date = days[1].date } }
        .environment(\.isInColumn, false)
    }

    private var isEmpty: Bool { reminder.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var person: Person? { model.graph.person(reminder.person ?? people.first) }

    private var days: [(title: String, date: Date)] {
        let calendar = Calendar.current, today = calendar.startOfDay(for: model.now)
        func after(_ unit: Calendar.Component, _ count: Int) -> Date { calendar.date(byAdding: unit, value: count, to: today) ?? model.tomorrow }
        return [("Tomorrow", model.tomorrow), ("In a week", after(.day, 7)), ("In a month", after(.month, 1)), ("In 3 months", after(.month, 3))]
    }

    private func day(_ title: String, _ date: Date) -> some View {
        let isPicked = Calendar.current.isDate(date, inSameDayAs: reminder.date)
        return Button(title) { reminder.date = date }.buttonStyle(.pill(isPicked ? .primary : .quiet)).accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

extension AppModel {
    func remind(_ new: NewReminder, of person: EntityID) { perform { try store.remind(of: new.person ?? person, new.title, on: new.date) } }

    /// Someone's reminders that are still to be done, soonest first.
    func reminders(of person: EntityID) -> [Reminder] {
        guard let person = graph.person(person) else { return [] }
        let last = summary(person.id)?.lastContact?.date
        return (graph.reminders[person.id] ?? []).filter { $0.doneAt == nil && !$0.isSettled(for: person, by: last) }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    /// Those for a later day. The others are what to do now.
    func coming(for person: EntityID) -> [Reminder] { reminders(of: person).filter { phrases.days(from: now, to: $0.date) > 0 } }
}
