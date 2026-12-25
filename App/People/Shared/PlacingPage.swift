import PeopleKit
import SwiftUI

/// Asks how close people are, one after the other, once.
struct PlacingPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// As it was when this opened, so that the count stays.
    @State private var people: [Placing]?
    @State private var index = 0
    @State private var answers: [EntityID: SocialCircle?] = [:]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                RoundButton("Back", symbol: "chevron.left") { index -= 1 }.opacity(index > 0 ? 1 : 0).disabled(index == 0)
                Spacer()
                if let people, index < people.count { Text("\(index + 1) of \(people.count)").foregroundStyle(Theme.muted) }
                Spacer()
                Button(index < people?.count ?? 1 ? "Later" : "Done") { dismiss() }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.accent)
                    .frame(minWidth: RoundButton.size, minHeight: RoundButton.size).contentShape(.rect).keyboardShortcut(.cancelAction)
            }
            if let people {
                if index < people.count, let person = model.graph.person(people[index].person) {
                    question(people[index], person).id(person.id).transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)).combined(with: .opacity))
                } else { done(people) }
            } else { Spacer() }
        }
        .font(.system(size: Theme.text))
        .padding(20).foregroundStyle(Theme.ink)
        .frame(maxWidth: 520, maxHeight: Theme.isDense ? 640 : .infinity).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
        #if os(macOS)
        .frame(width: 440, height: 530)
        #endif
        .animation(.snappy, value: index)
        .task {
            let store = model.store, now = model.now
            let found = await Task.detached { (try? store.toPlace(now: now)) ?? [] }.value
            if people == nil { people = found }
        }
    }

    private func question(_ placing: Placing, _ person: Person) -> some View {
        VStack(spacing: Theme.fit(14, iPad: 12, mac: 10)) {
            Spacer(minLength: 0)
            Avatar(person, size: Theme.fit(112, iPad: 104, mac: 84))
            VStack(spacing: 3) {
                Text("How close is \(person.firstName)?").font(.system(size: Theme.fit(26, iPad: 24, mac: 20), weight: .bold)).tracking(-0.3).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                // The question has only their first name.
                Text(person.about ?? person.name).foregroundStyle(Theme.muted)
            }
            facts(placing)
            Spacer(minLength: 0)
            VStack(spacing: Theme.fit(8, iPad: 7, mac: 6)) {
                CircleRows(selected: answers[person.id], suggested: placing.suggestion) { circle in
                    model.perform {
                        try model.store.setCircle(circle, of: person.id)
                        answers[person.id] = .some(circle)
                        index += 1
                    }
                }
            }
        }
    }

    private func facts(_ placing: Placing) -> some View {
        VStack(alignment: .leading, spacing: Theme.fit(10, iPad: 9, mac: 7)) {
            if let days = placing.everyDays { fact("clock", "In touch about \(model.phrases.about(every: days))") }
            if let meeting = placing.meeting { fact("person.2", "\(model.phrases.headline(meeting)), \(model.phrases.short(meeting.date))") }
            if let note = placing.note { fact("note.text", "“\(note.plain)”") }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(Theme.fit(16, iPad: 14, mac: 12)).onCard()
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 22).accessibilityHidden(true)
            Text(text.replacingOccurrences(of: "\n", with: " ")).lineLimit(2)
        }
    }

    private func done(_ people: [Placing]) -> some View {
        VStack(spacing: 12) {
            Spacer()
            HStack(spacing: -10) {
                ForEach(people.prefix(5)) { one in if let person = model.graph.person(one.person) { Avatar(person, size: 56).padding(3).background(Theme.page, in: .circle) } }
            }
            Text(people.isEmpty ? "Nobody left to ask about" : "That’s everyone").font(.system(size: Theme.fit(26, iPad: 24, mac: 20), weight: .bold)).tracking(-0.3)
            Text("You can change it on their page").foregroundStyle(Theme.muted)
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(.pill(fills: true)).keyboardShortcut(.defaultAction)
        }
    }
}

extension Phrases {
    /// "every 5 months", from a rough number of days.
    func about(every days: Int) -> String {
        switch days {
        case ..<2: "every day"
        case ..<7: "every \(days) days"
        case ..<11: "every week"
        case ..<25: "every \(max(2, Int((Double(days) / 7).rounded()))) weeks"
        case ..<46: "every month"
        default: "every \(max(2, Int((Double(days) / 30.4).rounded()))) months"
        }
    }
}
