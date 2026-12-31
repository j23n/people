import PeopleKit
import SwiftUI

/// The event whose people are being changed.
struct OpenedEvent: Identifiable, Hashable {
    let id: String
}

extension AppModel {
    /// Says who is at an event. `names` are people to add to the app first.
    func setPeople(_ people: [EntityID], adding names: [String] = [], at event: Event, everyTime: Bool, isSettled: Bool = true) {
        let store = store
        perform {
            var added: [EntityID] = []
            for name in names { added.append(try store.addPerson(named: name)) }
            let before = try store.setPeople(people + added, at: event.id, everyTime: everyTime, isSettled: isSettled)
            let who = people.compactMap { graph.person($0)?.name } + names
            let every = event.recurrence.flatMap { everyTime ? ", \(phrases.every($0, from: event.date))" : nil } ?? ""
            decide(nil, "\(event.title): \(who.isEmpty ? "nobody" : who.formatted(.list(type: .and)))\(every)") {} undo: { [added] in
                try store.restore(before)
                for person in added { try store.delete(person) }
            }
        }
    }

    /// Adds someone the title may mean. It keeps asking about other names in it.
    func confirm(_ person: EntityID, at event: Event) {
        let hasMore = event.suggestions.contains { !$0.contains(person) }
        setPeople(event.people + [person], at: event, everyTime: event.recurrence != nil && !event.isException, isSettled: !hasMore)
    }

    /// Says that nobody else was there.
    func settle(_ events: [Event]) {
        guard let first = events.first else { return }
        if events.count == 1 {
            setPeople(first.people, at: first, everyTime: first.recurrence != nil && !first.isException)
        } else {
            let store = store
            perform {
                let before = try store.settle(events)
                decide(nil, "Nobody at \(events.count) events") {} undo: { try store.restore(before) }
            }
        }
    }

    /// "Which Hanna?", or "With Elise?" if there is only one.
    func question(about people: [EntityID]) -> String {
        let name = graph.person(people.first)?.firstName ?? ""
        return people.count > 1 ? "Which \(name)?" : "With \(name)?"
    }
}

/// The people a title may mean, to add with one tap.
struct EventSuggestions: View {
    let event: Event
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        ForEach(event.suggestions.first ?? [], id: \.self) { id in
            if let person = model.graph.person(id) {
                Button(person.name) { model.confirm(id, at: event) }.buttonStyle(.pill(.marked(Theme.hue(id)))).accessibilityLabel("Add \(person.name)")
            }
        }
        Button("Someone else", systemImage: "plus") { navigator.event = OpenedEvent(id: event.id) }.labelStyle(.iconOnly).buttonStyle(.pill(.quiet))
    }
}

/// Asks who a title means, under the event.
struct EventQuestion: View {
    let event: Event
    @Environment(AppModel.self) private var model

    var body: some View {
        if let people = event.suggestions.first {
            VStack(alignment: .leading, spacing: Theme.fit(8, iPad: 6, mac: 5)) {
                Text(model.question(about: people)).font(.system(size: Theme.text, weight: .semibold))
                Flow(spacing: 6) { EventSuggestions(event: event) }
            }
        }
    }
}

/// Takes the place of someone's initials until an event has people.
struct NobodyYet: View {
    var size: CGFloat = Avatar.normal

    var body: some View {
        Image(systemName: "person.badge.plus").font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(Theme.muted)
            .frame(width: size, height: size)
            .overlay { Circle().strokeBorder(Theme.muted, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) }
            .accessibilityHidden(true)
    }
}

/// Events that are over and that nobody has been linked to.
struct EventQuestions: View {
    let events: [Event]
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        SectionTitle("Who was there?")
        Card {
            ForEach(events) { event in
                // The buttons go below the event where they don't fit beside it.
                ViewThatFits(in: .horizontal) {
                    if Theme.isDense {
                        HStack(spacing: 12) {
                            facts(event)
                            Spacer(minLength: 0)
                            answers(event).fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        facts(event)
                        answers(event)
                    }
                }.padding(.horizontal, 16).padding(.vertical, Theme.row(11))
            }
            if events.count > 1 {
                Button { model.settle(events) } label: {
                    Text("Nobody for the rest").fontWeight(.semibold).foregroundStyle(Theme.accent).frame(maxWidth: .infinity, minHeight: Theme.fit(44, iPad: 40, mac: 30)).contentShape(.rect)
                }.buttonStyle(.plain)
            }
        }
    }

    private func facts(_ event: Event) -> some View {
        VStack(alignment: .leading, spacing: Theme.fit(10, iPad: 4, mac: 3)) {
            EventFacts(event: event, titleSize: Theme.fit(17, iPad: 16, mac: 14))
            if !event.people.isEmpty { Text(event.people.compactMap { model.graph.person($0)?.name }.formatted(.list(type: .and))).fontWeight(.medium).foregroundStyle(Theme.ink) }
        }
    }

    private func answers(_ event: Event) -> some View {
        Flow(spacing: 6) {
            if event.suggestions.isEmpty {
                Button("Add people") { navigator.event = OpenedEvent(id: event.id) }.buttonStyle(.pill())
            } else { EventSuggestions(event: event) }
            Button(event.people.isEmpty ? "Nobody" : "Nobody else") { model.settle([event]) }.buttonStyle(.pill(.quiet))
        }
    }
}

/// What it is, when, where, how often and who else is invited.
private struct EventFacts: View {
    let event: Event
    let titleSize: CGFloat
    @Environment(AppModel.self) private var model

    private static let most = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(event.title).font(.system(size: titleSize, weight: .bold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.phrases.when(event) + (event.recurrence.flatMap { $0 == .other ? nil : ", \(model.phrases.every($0, from: event.date))" } ?? ""))
                if let place = event.place { Text(place).lineLimit(2) }
                if !event.unknown.isEmpty { Text("\(label): \(unknown)").lineLimit(3) }
            }.font(.system(size: Theme.text)).foregroundStyle(Theme.muted)
        }
    }

    private var label: String { !event.isFromDays ? "Invited" : event.unknown.count == 1 ? "Guest" : "Guests" }

    private var unknown: String {
        let names = event.unknown.map { model.graph.givenName(of: $0) ?? model.graph.name(of: $0) }
        let more = names.count - Self.most
        return (names.prefix(Self.most) + (more > 0 ? ["\(more) more"] : [])).formatted(.list(type: .and))
    }
}

/// Changes who is at an event. The calendar stays as it is.
struct EventSheet: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var event: Event?
    @State private var guests: [Guest] = []
    @State private var everyTime = true
    /// How many were added in the field.
    @State private var added = 0
    @FocusState private var isNaming: Bool

    /// The part to keep in sight while someone types in it.
    private static let name = "name"

    private enum Guest: Hashable {
        case known(EntityID)
        /// Added to the app when the event is saved.
        case new(String)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                if let event { content(event).padding(20) }
            }
            // At the top, because the names that match appear below it.
            .keepsInSight(isNaming ? Self.name : nil, anchor: .top)
            HStack(spacing: 8) {
                Button("Cancel") { dismiss() }.buttonStyle(.pill(.plain, fills: true)).keyboardShortcut(.cancelAction)
                // Return adds the name in the field, so saving takes more.
                Button(guests.isEmpty ? "Nobody" : "Save", action: save).buttonStyle(.pill(fills: true)).keyboardShortcut(.return, modifiers: .command).disabled(event == nil)
            }.padding(20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.ink)
        .background(Theme.page)
        #if os(macOS)
        .frame(width: 460, height: 560)
        #else
        .formSheet(.medium)
        #endif
        .task(id: model.revision) { await load() }
    }

    /// Follows the calendar while the sheet is open, and closes it when the event
    /// is gone. The guests that were added or removed here stay that way.
    private func load() async {
        let read: Event?
        // What couldn't be read isn't gone.
        do { read = try await model.event(id) } catch { return }
        guard !Task.isCancelled else { return }
        guard let found = read else {
            if event != nil { dismiss() }
            return
        }
        if let event {
            guests.removeAll { if case let .known(id) = $0 { event.people.contains(id) && !found.people.contains(id) } else { false } }
            guests += found.people.filter { !event.people.contains($0) && !known.contains($0) }.map(Guest.known)
        } else { (guests, everyTime) = (found.people.map(Guest.known), found.recurrence != nil && !found.isException) }
        event = found
    }

    @ViewBuilder private func content(_ event: Event) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            EventFacts(event: event, titleSize: 26).padding(.horizontal, 4)
            // Events also come from other devices, and Days may only be there.
            if model.daysEvents != nil, let link = DaysLink.event(event) {
                Button("Open in Days") { openURL(link) }.buttonStyle(.pill(.quiet)).padding(.top, 12)
            }
            SectionTitle("People")
            if !guests.isEmpty || !suggestions.isEmpty {
                Card {
                    ForEach(guests, id: \.self) { row($0, event) }
                    ForEach(suggestions, id: \.self) { suggestion($0) }
                }.padding(.bottom, 10)
            }
            // A new field for the next name, but not when the calendar changes
            // while someone types.
            PersonField(prompt: "Add a name", excluding: Set(known)) { add(.known($0)) } add: { add(.new($0)) }.id(added)
                .focused($isNaming).id(Self.name)
            if let recurrence = event.recurrence {
                let title = "Same \(model.phrases.every(recurrence, from: event.date))"
                HStack {
                    Text(title).fontWeight(.medium).accessibilityHidden(true)
                    Spacer()
                    Toggle(title, isOn: $everyTime).labelsHidden().tint(Theme.accent).toggleStyle(.switch)
                }
                .padding(.horizontal, 16).frame(minHeight: 50).onCard(radius: 16).padding(.top, 14)
            }
        }
    }

    private func add(_ guest: Guest) {
        guests.append(guest)
        added += 1
    }

    private var known: [EntityID] { guests.compactMap { if case let .known(id) = $0 { id } else { nil } } }

    /// Without the names someone in the list already goes by.
    private var suggestions: [EntityID] {
        event?.suggestions.filter { !$0.contains(where: known.contains) }.flatMap { $0 } ?? []
    }

    @ViewBuilder private func row(_ guest: Guest, _ event: Event) -> some View {
        switch guest {
        case let .known(id):
            if let person = model.graph.person(id) {
                HStack(spacing: 0) {
                    Button {
                        dismiss()
                        navigator.open(.person(person.id))
                    } label: { line(Avatar(person, size: 38), person.name, !event.invited.contains(id) ? lastContacted(id) : event.isFromDays ? "Guest" : "Invited") }.buttonStyle(.plain)
                    remove(guest, person.name)
                }.padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5)
            }
        case let .new(name):
            HStack(spacing: 0) {
                line(Avatar(initials: String(name.prefix(1)).uppercased(), hue: .grey, size: 38), name, "New")
                remove(guest, name)
            }.padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5)
        }
    }

    @ViewBuilder private func suggestion(_ id: EntityID) -> some View {
        if let person = model.graph.person(id) {
            HStack(spacing: 8) {
                line(Avatar(person, size: 38), person.name, lastContacted(id))
                Button("Add") { guests.append(.known(id)) }.buttonStyle(.pill(.quiet)).accessibilityLabel("Add \(person.name)")
            }.padding(.horizontal, 14).padding(.vertical, 5)
        }
    }

    private func line(_ avatar: Avatar, _ name: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            avatar
            TwoLines(title: name, detail: detail).lineLimit(1)
            Spacer(minLength: 0)
        }.frame(minHeight: 44).contentShape(.rect)
    }

    private func remove(_ guest: Guest, _ name: String) -> some View {
        Button("Remove \(name)", systemImage: "xmark") { guests.removeAll { $0 == guest } }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted).frame(width: 44, height: 44).contentShape(.rect)
    }

    private func lastContacted(_ id: EntityID) -> String { model.phrases.lastContacted(model.people.first { $0.id == .person(id) }?.lastContact) }

    private func save() {
        guard let event else { return }
        let names = guests.compactMap { if case let .new(name) = $0 { name } else { nil } }
        model.setPeople(known, adding: names, at: event, everyTime: everyTime && event.recurrence != nil)
        dismiss()
    }
}
