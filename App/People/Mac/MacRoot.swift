#if os(macOS)
import PeopleImport
import PeopleKit
import SwiftUI

struct MacRoot: View {
    @Environment(AppModel.self) private var model
    @State private var place: Place? = .people(.everyone)
    @State private var selected: PersonSummary.Subject?

    enum Place: Hashable { case people(PeopleFilter), review, sync }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $place) {
                Section {
                    ForEach(PeopleFilter.allCases) { filter in
                        Text(filter.title).badge(filter.apply(to: model.people).count).tag(Place.people(filter))
                    }
                }
                Section {
                    Text("To review").badge(model.review.count).tag(Place.review)
                    Text("Sync").tag(Place.sync)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            switch place {
            case let .people(filter): LastSpokePage(filter: filter, selected: $selected)
            case .review: ReviewPage()
            case .sync, nil: SyncPage()
            }
        }
        .navigationTitle("People")
        .toolbar(removing: .title)
        .problemAlert($model.problem)
        #if DEBUG
        .onAppear {
            switch UserDefaults.standard.string(forKey: "tab") {
            case "review": place = .review
            case "sync": place = .sync
            default: break
            }
            if let name = UserDefaults.standard.string(forKey: "person") { selected = .person(EntityID(.person, name)) }
        }
        #endif
    }
}

/// Everyone you know, by when you last spoke, with one of them open beside it.
private struct LastSpokePage: View {
    let filter: PeopleFilter
    @Binding var selected: PersonSummary.Subject?
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results = SearchResults()
    @State private var isAdding = false
    @State private var newName = ""
    @FocusState private var isListFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    PageTitle(title: filter == .everyone ? "Last spoke" : filter.title, subtitle: subtitle)
                    Button("New person", systemImage: "plus") { isAdding = true }.labelStyle(.iconOnly).keyboardShortcut("n").help("Add someone who isn’t in Contacts")
                    SearchField(prompt: "Search people and chats", text: $query).frame(width: 220)
                }.padding(.bottom, 16)
                ImportProblems()
                if query.isEmpty { list } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            SearchResultList(query: query, results: results) { subject, content in
                                Button { selected = subject } label: { content }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 28).padding(.top, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(query.isEmpty ? Theme.card : Theme.page)
            if let selected {
                Group {
                    switch selected {
                    case let .person(id): PersonPage(id: id).id(id)
                    case let .unnamed(identity): UnnamedPage(identity: identity) { self.selected = .person($0) }.id(identity)
                    }
                }.frame(width: 340)
            }
        }
        .searchTask(query, results: $results)
        .alert("New person", isPresented: $isAdding) {
            TextField("Name", text: $newName)
            Button("Add") {
                model.perform { selected = .person(try model.store.addPerson(named: newName)) }
                newName = ""
            }.disabled(newName.isEmpty)
            Button("Cancel", role: .cancel) { newName = "" }
        }
    }

    private var people: [PersonSummary] { filter.apply(to: model.people) }

    private var subtitle: String {
        if let count = model.importedSoFar { return count > 0 ? "Reading from this Mac, \(count) new so far." : "Reading from this Mac…" }
        let read = model.importedAt.map { "Read from this Mac \(model.phrases.moment($0))." } ?? "Not read from this Mac yet."
        return read + (model.syncStatus.isJoined ? " Encrypted before it syncs." : " Nothing leaves this Mac.")
    }

    private var list: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("Person").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Last spoke").frame(width: 130, alignment: .leading)
                    Text("Latest").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted).padding(.horizontal, 12).padding(.bottom, 8)
                Theme.line.frame(height: 1)
                if people.isEmpty {
                    ContentUnavailableView(model.importedSoFar == nil ? "No one here yet" : "Reading your contacts and chats…", systemImage: "person.2")
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(people) { person in
                            Button { selected = person.id; isListFocused = true } label: { row(person) }.buttonStyle(.plain).id(person.id)
                            Theme.line.frame(height: 1)
                        }
                    }.padding(.bottom, 24)
                }
                .focusable().focused($isListFocused).focusEffectDisabled()
                .onMoveCommand { direction in
                    guard direction == .up || direction == .down else { return }
                    let current = people.firstIndex { $0.id == selected }
                    let next = current.map { $0 + (direction == .down ? 1 : -1) } ?? 0
                    guard people.indices.contains(next) else { return }
                    selected = people[next].id
                    proxy.scrollTo(people[next].id)
                }
            }
        }
    }

    private func row(_ person: PersonSummary) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Avatar(person, size: 36)
                Text(person.name).fontWeight(.semibold).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(person.lastContact.map { model.phrases.ago($0.date) } ?? "Not yet").frame(width: 130, alignment: .leading)
            Text(person.lastContact?.headline ?? "").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 14)).foregroundStyle(Theme.ink)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(person.id == selected ? Theme.colour(person).opacity(0.16) : .clear)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(person.id == selected ? .isSelected : [])
    }
}

/// What couldn't be read, and where to allow it.
private struct ImportProblems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let problems = model.importReport?.problems ?? [:]
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if problems[.messages] == .notAllowed || problems[.calls] == .notAllowed {
                    line("Messages and calls need Full Disk Access", "macOS only lets you turn this on yourself. The app reads them and never changes anything. Reopen it afterwards.", pane: "Privacy_AllFiles")
                }
                if problems[.contacts] == .notAllowed { line("Contacts aren’t allowed", "Names come from there.", pane: "Privacy_Contacts") }
                if problems[.calendar] == .notAllowed { line("Calendar isn’t allowed", "Meetings won’t show up in timelines.", pane: "Privacy_Calendars") }
                let broken = ImportSource.allCases.filter { if case .unreadable = problems[$0] { true } else { false } }
                if !broken.isEmpty {
                    Text("\(sentence(broken.map(\.rawValue).formatted())) couldn’t be read. This version of macOS may store them differently. What was read before is still here.")
                }
            }.colourCard(Theme.yellow, padding: 16).padding(.bottom, 16)
        }
    }

    private func line(_ title: String, _ detail: String, pane: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.bold)
                Text(detail).font(.system(size: 13))
            }
            Spacer()
            Button("Open Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
            }.buttonStyle(.pill(.onColour))
        }
    }
}
#endif
