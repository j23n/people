import PeopleKit
import SwiftUI

/// What is on today, who has a birthday, and what to do about people.
struct TodayPage: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var acting: EntityID?
    @State private var sheet: PersonSheet?
    @State private var settled: [Settled] = []

    /// A reminder that was just ticked off or put off.
    private struct Settled: Identifiable {
        let id: String
        let text: String
        let undo: () throws -> Void
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageTitle(title: "Today", subtitle: model.phrases.full(model.now))
                #if os(macOS)
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 0) {
                        todaysEvents
                        week
                        catchUp
                        recent
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 0) {
                        reminderList
                        birthdayList
                    }.frame(width: 340)
                }
                #else
                nextEvents
                birthdayTiles
                reminderList
                #endif
            }
            .padding(.horizontal, AppModel.isMac ? 28 : 16).padding(.top, AppModel.isMac ? 24 : 16).padding(.bottom, 28)
        }
        .background(Theme.page)
        #if os(iOS)
        .refreshable { await model.sync() }
        #endif
        .background { if let person = model.graph.person(acting) { Color.clear.modifier(PersonSheets(sheet: $sheet, person: person)) } }
    }

    private func colour(_ event: Event) -> Color? { event.people.first.map(Theme.colour) }
    private func firstName(_ birthday: UpcomingBirthday) -> String { model.graph.person(birthday.person)?.firstName ?? birthday.name }
    private func names(_ event: Event) -> String { event.people.compactMap { model.graph.person($0)?.firstName }.formatted(.list(type: .and, width: .narrow)) }

    // MARK: Mac

    #if os(macOS)
    @ViewBuilder private var todaysEvents: some View {
        let events = model.agenda.events.filter { model.phrases.days(from: model.now, to: $0.date) == 0 && ($0.isAllDay || $0.end ?? $0.date > model.now) }
        if !events.isEmpty {
            SectionTitle("Events")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10, alignment: .top), GridItem(.flexible(), spacing: 10, alignment: .top)], spacing: 10) {
                ForEach(events) { event in
                    if let person = event.people.first {
                        Button { navigator.open(.person(person)) } label: { card(event) }.buttonStyle(.plain)
                    } else { card(event) }
                }
            }
        }
    }

    private func card(_ event: Event) -> some View {
        let ink = colour(event) == nil ? Theme.ink : Theme.onColour
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(event.isAllDay ? "All day" : model.phrases.time(event.date)).font(.system(size: 28, weight: .bold)).tracking(-0.6)
                Spacer()
                if let place = event.place { Text(place).font(.system(size: 14, weight: .medium)).lineLimit(1) }
            }
            Text(event.title).font(.system(size: 19, weight: .bold)).lineLimit(2)
            if let first = model.graph.person(event.people.first) {
                if event.people.count > 1 || !event.title.localizedCaseInsensitiveContains(first.firstName) { Text(names(event)).font(.system(size: 14, weight: .medium)) }
                if event.lastContact != nil || event.note != nil {
                    VStack(alignment: .leading, spacing: 2) {
                        if let last = event.lastContact { Text(model.phrases.contact(last)).fontWeight(.semibold) }
                        if let note = event.note ?? event.lastContact?.headline { Text(note).lineLimit(2) }
                    }
                    .font(.system(size: 14))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(.white, in: .rect(cornerRadius: 12)).padding(.top, 4)
                }
            }
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(colour(event) ?? Theme.card, in: .rect(cornerRadius: 20))
        .contentShape(.rect)
    }

    @ViewBuilder private var week: some View {
        let start = Calendar.current.startOfDay(for: model.now)
        let days = (0..<PeopleStore.agendaDays).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: start) }
        SectionTitle("Next 7 days")
        HStack(alignment: .top, spacing: 0) {
            ForEach(days, id: \.self) { day in
                if day != days.first { Theme.line.frame(width: 1) }
                VStack(alignment: .leading, spacing: 5) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.phrases.weekday(day)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                        Text("\(Calendar.current.component(.day, from: day))").font(.system(size: 19, weight: .bold))
                    }.padding(.horizontal, 6).padding(.bottom, 4).accessibilityElement(children: .combine)
                    ForEach(model.agenda.birthdays.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }) { birthday in
                        chip("Birthday", firstName(birthday) + (birthday.age.map { " \($0)" } ?? ""), Theme.colour(birthday.person), birthday.person)
                    }
                    ForEach(model.agenda.events.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }) { event in
                        chip((event.isAllDay ? "" : model.phrases.time(event.date) + " ") + event.title, names(event), colour(event), event.people.first)
                    }
                }
                .padding(5).padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            }
        }
        .foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.card, in: .rect(cornerRadius: 18))
    }

    private func chip(_ title: String, _ detail: String, _ colour: Color?, _ person: EntityID?) -> some View {
        Button { if let person { navigator.open(.person(person)) } } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.semibold).lineLimit(3)
                if !detail.isEmpty { Text(detail).lineLimit(1) }
            }
            .font(.system(size: 12)).foregroundStyle(colour == nil ? Theme.ink : Theme.onColour)
            .padding(.horizontal, 7).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(colour ?? Theme.quiet, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }.buttonStyle(.plain).help(title)
    }

    @ViewBuilder private var catchUp: some View {
        let nudges = model.digest.nudges.filter { $0.kind == .keepInTouch }
        if !nudges.isEmpty {
            SectionTitle("Time to catch up")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(nudges.prefix(9)) { nudge in
                    if let person = model.graph.person(nudge.person) {
                        Button { navigator.open(.person(person.id)) } label: {
                            HStack(spacing: 12) {
                                Avatar(person, size: 40)
                                TwoLines(title: person.firstName, detail: ago(person.id) ?? "Never")
                                Spacer(minLength: 0)
                            }
                            .lineLimit(1).padding(12).background(Theme.card, in: .rect(cornerRadius: 16)).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Tomorrow", systemImage: "clock") { putOff(nudge) }
                            Button("Dismiss", systemImage: "bell.slash") { model.perform { try model.store.dismiss(nudge) } }
                        }
                    }
                }
            }
        }
    }

    private func ago(_ person: EntityID) -> String? { model.people.first { $0.id == .person(person) }?.lastContact.map { model.phrases.ago($0.date) } }

    @ViewBuilder private var recent: some View {
        if !model.agenda.recent.isEmpty {
            SectionTitle("Since yesterday")
            Card { ForEach(model.agenda.recent.prefix(8)) { LogRow(entry: $0) } }
        }
    }

    @ViewBuilder private var birthdayList: some View {
        let birthdays = model.agenda.birthdays.prefix(7)
        if !birthdays.isEmpty {
            SectionTitle("Birthdays")
            Card {
                ForEach(birthdays) { birthday in
                    let isSoon = model.phrases.days(from: model.now, to: birthday.date) <= 1
                    Button { navigator.open(.person(birthday.person)) } label: {
                        HStack(spacing: 10) {
                            Circle().fill(isSoon ? .white : Theme.colour(birthday.person)).frame(width: 12, height: 12).accessibilityHidden(true)
                            Text(birthday.name + (birthday.age.map { ", \($0)" } ?? "")).fontWeight(.semibold).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(model.phrases.ahead(birthday.date)).fontWeight(isSoon ? .bold : .regular).foregroundStyle(isSoon ? Theme.onColour : Theme.muted)
                        }
                        .foregroundStyle(isSoon ? Theme.onColour : Theme.ink)
                        .padding(.horizontal, 16).padding(.vertical, isSoon ? 13 : 10)
                        .background(isSoon ? Theme.colour(birthday.person) : .clear)
                        .contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
        }
    }
    #endif

    // MARK: iPhone

    #if os(iOS)
    @ViewBuilder private var nextEvents: some View {
        let events = model.agenda.events.filter { $0.isAllDay || $0.end ?? $0.date > model.now }.prefix(5)
        if !events.isEmpty {
            SectionTitle("Events")
            Card {
                ForEach(events) { event in
                    if let person = event.people.first {
                        Button { navigator.open(.person(person)) } label: { row(event) }.buttonStyle(.plain)
                    } else { row(event) }
                }
            }
        }
    }

    private func row(_ event: Event) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(event.isAllDay ? "All day" : model.phrases.time(event.date)).fontWeight(.semibold).foregroundStyle(Theme.ink)
                Text(model.phrases.ahead(event.date)).font(.system(size: 14)).foregroundStyle(Theme.muted)
            }.lineLimit(1).minimumScaleFactor(0.8).frame(width: 74, alignment: .leading)
            if let person = model.graph.person(event.people.first) { Avatar(person, size: 40) } else {
                Image(systemName: "calendar").frame(width: 40, height: 40).background(Theme.quiet, in: .circle).foregroundStyle(Theme.ink).accessibilityHidden(true)
            }
            TwoLines(title: event.title, detail: event.place ?? names(event)).lineLimit(1)
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.vertical, 9).contentShape(.rect)
    }

    @ViewBuilder private var birthdayTiles: some View {
        let birthdays = model.agenda.birthdays.prefix(3)
        if !birthdays.isEmpty {
            SectionTitle("Birthdays")
            HStack(alignment: .top, spacing: 8) {
                ForEach(birthdays) { birthday in
                    Button { navigator.open(.person(birthday.person)) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(firstName(birthday)).font(.system(size: 18, weight: .bold))
                            Text(model.phrases.ahead(birthday.date))
                            Text(birthday.age.map { "turns \($0)" } ?? " ")
                        }
                        .font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(Theme.onColour)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(Theme.colour(birthday.person), in: .rect(cornerRadius: 16))
                        .contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
        }
    }
    #endif

    // MARK: Reminders

    private struct Item: Identifiable {
        let id: String
        let person: EntityID
        let title: String
        let detail: String
        /// Nil for a reminder whose day is still to come.
        let nudge: Nudge?
        let reminder: EntityID?
    }

    private var items: [Item] {
        model.digest.nudges.filter { $0.kind != .birthday && !(AppModel.isMac && $0.kind == .keepInTouch) }.map {
            Item(id: $0.id, person: $0.person, title: $0.title, detail: $0.detail, nudge: $0, reminder: $0.reminder)
        } + model.digest.upcoming.filter { $0.reminder != nil && model.phrases.days(from: model.now, to: $0.date) < PeopleStore.agendaDays }.map {
            Item(id: $0.id, person: $0.person, title: $0.text, detail: "Due \(relative($0.date))", nudge: nil, reminder: $0.reminder)
        }
    }

    private func relative(_ date: Date) -> String {
        let text = model.phrases.ahead(date)
        return text == "Tomorrow" ? "tomorrow" : text
    }

    @ViewBuilder private var reminderList: some View {
        SectionTitle("Reminders")
        VStack(spacing: 10) {
            if let opened = model.opened, let person = model.graph.person(opened.person) { ReachOutcome(person: person) }
            let first = items.first.flatMap { $0.nudge == nil ? nil : $0 }
            if let first, let nudge = first.nudge, let person = model.graph.person(first.person) { main(first, nudge, person) }
            let rest = items.filter { $0.id != first?.id }
            if !rest.isEmpty { Card { ForEach(rest) { row($0) } } }
            if !settled.isEmpty {
                Card {
                    ForEach(settled) { item in
                        HStack {
                            Text(item.text).font(.system(size: 15)).foregroundStyle(Theme.muted).lineLimit(1)
                            Spacer()
                            Button("Undo") {
                                model.perform(item.undo)
                                settled.removeAll { $0.id == item.id }
                            }.buttonStyle(.pill(.quiet))
                        }.padding(.horizontal, 16).padding(.vertical, 6)
                    }
                }
            }
            if items.isEmpty && settled.isEmpty { empty }
        }
    }

    private var empty: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.people.isEmpty ? "No people yet" : "You’re all done!").fontWeight(.semibold).foregroundStyle(Theme.ink)
                if model.people.isEmpty, !AppModel.isMac { Text("Turn on sync on your Mac, then add this iPhone.").foregroundStyle(Theme.muted) }
            }.padding(16)
        }
    }

    private func main(_ item: Item, _ nudge: Nudge, _ person: Person) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Button { navigator.open(.person(person.id)) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.system(size: 20, weight: .bold)).tracking(-0.4)
                        Text(item.detail).font(.system(size: 15))
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }.buttonStyle(.plain)
                tick(item)
            }
            HStack(spacing: 8) {
                let choice = choice(nudge.action)
                Button(choice.title) { open(choice.sheet, for: person.id) }.buttonStyle(.pill(.onColour, fills: true))
                    .reachPopover(choice.sheet == .call ? .call : .message, person: person, sheet: choosing(for: person.id))
                Button("Tomorrow") { putOff(nudge) }.buttonStyle(.pill(.whiteOnColour, fills: true))
            }
        }
        .foregroundStyle(Theme.onColour)
        .padding(16)
        .background(Theme.colour(person.id), in: .rect(cornerRadius: 20))
        .contextMenu { if nudge.action == .pickDate { Button("Pick a date", systemImage: "calendar") { open(.plan(nudge), for: person.id) } } }
    }

    private func choice(_ action: Nudge.Action) -> (title: String, sheet: PersonSheet) {
        switch action {
        case .call: ("Call", .call)
        case .addNote: ("Add note", .note(nil))
        case .pickDate, .write, .markDone: ("Message", .message)
        }
    }

    @ViewBuilder private func row(_ item: Item) -> some View {
        if let person = model.graph.person(item.person) {
            HStack(spacing: 12) {
                Button {
                    if item.nudge?.action == .addNote { open(.note(nil), for: person.id) } else { navigator.open(.person(person.id)) }
                } label: {
                    HStack(spacing: 12) {
                        Avatar(person, size: 38)
                        TwoLines(title: item.title, detail: item.detail).lineLimit(2)
                        Spacer(minLength: 0)
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
                tick(item)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .contextMenu { if let nudge = item.nudge { Button("Tomorrow", systemImage: "clock") { putOff(nudge) } } }
        }
    }

    private func tick(_ item: Item) -> some View {
        Button { finish(item) } label: {
            Image(systemName: "circle").font(.system(size: 26, weight: .medium)).frame(width: AppModel.isMac ? 30 : 44, height: AppModel.isMac ? 30 : 44).contentShape(.rect)
        }.buttonStyle(.plain).foregroundStyle(item.id == items.first?.id && item.nudge != nil ? Theme.onColour : Theme.ink).accessibilityLabel("Done")
    }

    private func open(_ sheet: PersonSheet, for person: EntityID) { (acting, self.sheet) = (person, sheet) }

    private func choosing(for person: EntityID) -> Binding<PersonSheet?> {
        .init(get: { acting == person ? sheet : nil }, set: { (acting, sheet) = (person, $0) })
    }

    private func finish(_ item: Item) {
        let store = model.store
        if let reminder = item.reminder {
            settle(item.id, "\(item.title): done") { try store.finish(reminder) } undo: { try store.finish(reminder, at: nil) }
        } else if let nudge = item.nudge {
            settle(item.id, "\(item.title): done") { try store.dismiss(nudge) } undo: { try store.undismiss(nudge) }
        }
    }

    private func putOff(_ nudge: Nudge) {
        let store = model.store, tomorrow = model.tomorrow
        settle(nudge.id, "\(nudge.title): tomorrow") { try store.dismiss(nudge, until: tomorrow) } undo: { try store.undismiss(nudge) }
    }

    private func settle(_ id: String, _ text: String, _ action: () throws -> Void, undo: @escaping () throws -> Void) {
        model.perform {
            try action()
            settled.append(Settled(id: id, text: text, undo: undo))
        }
    }
}
