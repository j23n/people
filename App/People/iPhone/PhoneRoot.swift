#if os(iOS)
import PeopleKit
import SwiftUI

struct PhoneRoot: View {
    @Environment(AppModel.self) private var model
    @State private var tab = Tabs.today
    @State private var putsOffJoining = false
    @State private var isJoining = false

    enum Tabs: String { case today, people, search, sync }

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            Tab("Today", systemImage: "calendar", value: Tabs.today) { Pages { TodayPage() } }
            Tab("People", systemImage: "person", value: Tabs.people) { Pages { PeoplePage() } }
            Tab("Search", systemImage: "magnifyingglass", value: Tabs.search) { Pages { SearchPage() } }
            Tab("Sync", systemImage: "lock", value: Tabs.sync) { SyncPage() }.badge(model.conflicts.count)
        }
        .tint(Theme.ink)
        .problemAlert($model.problem)
        .fullScreenCover(isPresented: $isJoining) {
            JoinFlow {
                isJoining = false
                tab = .today
            }
            .problemAlert($model.problem)
            .overlay(alignment: .topTrailing) {
                if model.syncStatus == .found { Button("Not now") { isJoining = false }.fontWeight(.semibold).foregroundStyle(Theme.onColour).padding(20) }
            }
        }
        .onChange(of: model.syncStatus, initial: true) { _, status in
            // Offer it once, and leave it on the Sync tab after that.
            if status == .found, !putsOffJoining { (isJoining, putsOffJoining) = (true, true) }
        }
        #if DEBUG
        .onAppear { if let name = UserDefaults.standard.string(forKey: "tab"), let start = Tabs(rawValue: name) { tab = start } }
        #endif
    }
}

/// A tab whose pages can lead to anyone.
private struct Pages<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var path: [PersonSummary.Subject] = []

    var body: some View {
        NavigationStack(path: $path) {
            content
                .toolbarVisibility(.hidden, for: .navigationBar)
                .navigationDestination(for: PersonSummary.Subject.self) { subject in
                    switch subject {
                    case let .person(id): PersonPage(id: id).toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                    case let .unnamed(identity):
                        UnnamedPage(identity: identity) { person in path = path.dropLast() + [.person(person)] }.toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                    }
                }
        }
        #if DEBUG
        .onAppear {
            if path.isEmpty, let name = UserDefaults.standard.string(forKey: "person") { path = [.person(EntityID(.person, name))] }
        }
        #endif
    }
}

struct TodayPage: View {
    @Environment(AppModel.self) private var model
    @State private var acting: EntityID?
    @State private var filter = PeopleFilter.everyone
    @State private var sheet: PersonSheet?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    PageTitle(title: "Today", subtitle: model.phrases.full(model.now))
                    Menu("Filter", systemImage: "line.3.horizontal.decrease") {
                        Picker("Show", selection: $filter) { ForEach([PeopleFilter.everyone, .personal, .work]) { Text($0.title).tag($0) } }
                    }.labelStyle(.iconOnly).foregroundStyle(filter == .everyone ? Theme.muted : Theme.ink).frame(width: 44, height: 44)
                }
                VStack(spacing: 14) {
                    if let opened = model.opened, let person = model.graph.person(opened.person) { ReachOutcome(person: person) }
                    if let first = nudges.first, let person = model.graph.person(first.person) {
                        NavigationLink(value: PersonSummary.Subject.person(person.id)) {
                            NudgeCard(nudge: first, person: person, sheet: choosing(for: person.id))
                        }.buttonStyle(.plain)
                    } else { empty }
                    let rest = nudges.dropFirst()
                    if !rest.isEmpty { Card { ForEach(rest) { row($0) } } }
                }.padding(.top, 16)
                let upcoming = model.digest.upcoming.filter { includes($0.person) }
                if !upcoming.isEmpty {
                    SectionTitle("Coming up")
                    Card { ForEach(upcoming.prefix(6)) { row($0) } }
                }
            }.padding(16)
        }
        .background(Theme.page)
        .refreshable { await model.sync() }
        .background { if let person = model.graph.person(acting) { Color.clear.modifier(PersonSheets(sheet: $sheet, person: person)) } }
    }

    private var nudges: [Nudge] { model.digest.nudges.filter { includes($0.person) } }

    private func includes(_ person: EntityID) -> Bool {
        guard let person = model.graph.person(person) else { return false }
        return filter == .everyone || (filter == .work ? person.isWork : person.isPersonal)
    }

    private func choosing(for person: EntityID) -> Binding<PersonSheet?> {
        .init(get: { acting == person ? sheet : nil }, set: { (acting, sheet) = (person, $0) })
    }

    private var empty: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.people.isEmpty ? "No one here yet" : "Nothing for today").font(.system(size: 19, weight: .bold)).foregroundStyle(Theme.ink)
                Text(model.people.isEmpty ? "Your people come from your Mac. Install the app there, turn on sync, and add this iPhone."
                    : "Open someone and choose how often you want to keep in touch, and they show up here in time.").foregroundStyle(Theme.muted)
            }.padding(16)
        }
    }

    @ViewBuilder private func row(_ nudge: Nudge) -> some View {
        if let person = model.graph.person(nudge.person) {
            HStack(spacing: 12) {
                NavigationLink(value: PersonSummary.Subject.person(person.id)) {
                    HStack(spacing: 12) {
                        Avatar(person, size: 40)
                        TwoLines(title: nudge.title, detail: nudge.detail)
                        Spacer(minLength: 0)
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
                Button(nudge.actionTitle) { nudge.act(model, sheet: choosing(for: person.id)) }.buttonStyle(.pill(.quiet))
            }
            .padding(12)
            .contextMenu {
                Button("Later", systemImage: "clock") { model.perform { try model.store.dismiss(nudge, until: model.tomorrow) } }
                Button("Don’t show this again", systemImage: "bell.slash") { model.perform { try model.store.dismiss(nudge) } }
            }
        }
    }

    private func row(_ item: UpcomingNudge) -> some View {
        NavigationLink(value: PersonSummary.Subject.person(item.person)) {
            HStack(spacing: 12) {
                Text(model.phrases.short(item.date)).fontWeight(.bold).font(.system(size: 15)).frame(width: 62, alignment: .leading)
                Circle().fill(Theme.colour(item.person)).frame(width: 10, height: 10).accessibilityHidden(true)
                Text(item.text)
                Spacer(minLength: 0)
            }.foregroundStyle(Theme.ink).padding(.horizontal, 14).padding(.vertical, 12).contentShape(.rect)
        }.buttonStyle(.plain)
    }
}

struct PeoplePage: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filter = PeopleFilter.everyone
    @State private var isAdding = false
    @State private var newName = ""

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    PageTitle(title: "People")
                    Button("Add person", systemImage: "plus") { isAdding = true }.labelStyle(.iconOnly).font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
                }
                SearchField(prompt: "Search people", text: $query).padding(.top, 8)
                if query.isEmpty { close }
                HStack {
                    SectionTitle(filter == .everyone ? "Last spoke" : filter.title)
                    Menu("Filter", systemImage: "line.3.horizontal.decrease") {
                        Picker("Show", selection: $filter) { ForEach(PeopleFilter.allCases) { Text($0.title).tag($0) } }
                    }.labelStyle(.iconOnly).frame(width: 44, height: 44).padding(.top, 12)
                }
                if rows.isEmpty {
                    Text(model.people.isEmpty ? "Your people come from your Mac once sync is on." : "No one matches.").foregroundStyle(Theme.muted).padding(4)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { person in
                            if person.id != rows.first?.id { Theme.line.frame(height: 1) }
                            NavigationLink(value: person.id) { row(person) }.buttonStyle(.plain)
                        }
                    }.background(Theme.card).clipShape(.rect(cornerRadius: 18))
                }
            }.padding(16).foregroundStyle(Theme.ink)
        }
        .background(Theme.page)
        .scrollDismissesKeyboard(.immediately)
        .alert("New person", isPresented: $isAdding) {
            TextField("Name", text: $newName)
            Button("Add") {
                model.perform { try model.store.addPerson(named: newName) }
                newName = ""
            }.disabled(newName.isEmpty)
            Button("Cancel", role: .cancel) { newName = "" }
        }
    }

    private var rows: [PersonSummary] { filter.apply(to: model.people, query: query) }

    /// The people you asked to be reminded about.
    @ViewBuilder private var close: some View {
        let people = model.people.compactMap { summary -> Person? in
            guard case let .person(id) = summary.id, let person = model.graph.people[id], person.intervalDays != nil else { return nil }
            return person
        }
        if !people.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 20) {
                    ForEach(people) { person in
                        NavigationLink(value: PersonSummary.Subject.person(person.id)) {
                            VStack(spacing: 8) {
                                Avatar(person, size: 70)
                                Text(person.firstName).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            }.frame(width: 72)
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 4)
            }.scrollIndicators(.hidden).padding(.top, 18)
        }
    }

    private func row(_ person: PersonSummary) -> some View {
        HStack(spacing: 12) {
            Avatar(person)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name).fontWeight(.semibold).lineLimit(1)
                Text(person.lastContact?.headline ?? "No contact yet").font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let last = person.lastContact { Text(model.phrases.ago(last.date)).font(.system(size: 14)).foregroundStyle(Theme.muted) }
        }.padding(.horizontal, 14).padding(.vertical, 9).contentShape(.rect)
    }
}

struct SearchPage: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results = SearchResults()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                PageTitle(title: "Search")
                SearchField(prompt: "Search people, notes and chats", text: $query).padding(.top, 8)
                SearchResultList(query: query, results: results) { subject, content in
                    NavigationLink(value: subject) { content }.buttonStyle(.plain)
                }
            }.padding(16)
        }
        .background(Theme.page)
        .scrollDismissesKeyboard(.immediately)
        .searchTask(query, results: $results)
        #if DEBUG
        .onAppear { if let text = UserDefaults.standard.string(forKey: "query"), query.isEmpty { query = text } }
        #endif
    }
}
#endif
