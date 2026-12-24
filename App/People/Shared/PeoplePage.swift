import PeopleKit
import SwiftUI

/// Everyone from A to Z, with the apps that reach them.
struct PeoplePage: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var query = ""
    @State private var results: SearchResults?
    @State private var group: String?
    /// Whether a row fits on one line, which it does on the Mac and on a wide iPad.
    @State private var isWide = false
    @State private var isAdding = false
    @State private var newName = ""
    @State private var editing: EditedGroup?
    #if os(macOS)
    @FocusState private var isListFocused: Bool
    #endif

    private struct EditedGroup: Identifiable {
        var name: String?
        var id: String { name ?? "" }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        filters
                        list
                    } else if let results { SearchResultList(query: query, results: results, isWide: isWide) }
                }
                .padding(.horizontal, AppModel.isMac ? 28 : 16).padding(.top, AppModel.isMac ? 24 : 16).padding(.bottom, 28)
                .foregroundStyle(Theme.ink)
            }
            // The icons are larger where fingers tap them.
            .onGeometryChange(for: Bool.self) { $0.size.width >= (AppModel.isMac ? 740 : 900) } action: { isWide = $0 }
            #if os(macOS)
            .focusable().focused($isListFocused).focusEffectDisabled()
            .onMoveCommand { direction in move(direction, proxy) }
            #else
            .scrollDismissesKeyboard(.immediately)
            #endif
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { outcome }
        .background(Theme.page)
        .searchTask(query, results: $results)
        .onChange(of: model.revision) {
            // Its last member may have left.
            if let group, !model.graph.groups.contains(group) { self.group = nil }
        }
        .sheet(item: $editing) { edited in
            GroupEditor(group: edited.name) { group = $0 }
        }
        .alert("New person", isPresented: $isAdding) {
            TextField("Name", text: $newName)
            let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            Button("Add") {
                model.perform { navigator.open(.person(try model.store.addPerson(named: name))) }
                newName = ""
            }.disabled(name.isEmpty)
            Button("Cancel", role: .cancel) { newName = "" }
        }
        #if DEBUG
        .onAppear { if let text = UserDefaults.standard.string(forKey: "query"), query.isEmpty { query = text } }
        #endif
    }

    @ViewBuilder private var header: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: 12) {
            PageTitle(title: "People", subtitle: updated).fixedSize()
            Spacer(minLength: 0)
            // Gives way to the title in a narrow window.
            SearchField(prompt: "Search", text: $query).frame(minWidth: 110, maxWidth: 220).layoutPriority(1)
            RoundButton("New person", symbol: "plus") { isAdding = true }.keyboardShortcut("n").help("New person")
        }
        ImportProblems()
        #else
        HStack(spacing: 8) {
            PageTitle(title: "People")
            Menu("Add", systemImage: "plus") {
                Button("New person", systemImage: "person") { isAdding = true }
                Button("New group", systemImage: "person.2") { editing = EditedGroup() }
            }.labelStyle(.iconOnly).font(.system(size: 20, weight: .semibold)).foregroundStyle(Hue.plum.ink).frame(width: 46, height: 46).background(Hue.plum.tint, in: .circle)
        }
        SearchField(prompt: "Search", text: $query).padding(.top, 8)
        #endif
    }

    private var updated: String {
        if let count = model.importedSoFar { return count > 0 ? "Updating, \(count) new" : "Updating…" }
        return model.lastUpdated(model.importedAt)
    }

    @ViewBuilder private var filters: some View {
        HStack(spacing: 6) {
            Chips(options: groups, selection: $group)
            #if os(macOS)
            groupButton
            #endif
        }.padding(.top, 14)
        #if os(iOS)
        if model.toReview > 0 {
            Button { navigator.open(.review) } label: {
                HStack {
                    Text("To review")
                    Spacer()
                    Text("\(model.toReview)")
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).accessibilityHidden(true)
                }.fontWeight(.semibold).padding(16).onCard().contentShape(.rect)
            }.buttonStyle(.plain).padding(.top, 12)
        }
        if group != nil { groupButton.padding(.top, 6) }
        #endif
    }

    private var groups: [(String?, String)] {
        var options: [(String?, String)] = [(nil, "Everyone")]
        for group in model.graph.groups { options.append((group, PeopleGraph.title(ofGroup: group))) }
        return options
    }

    private var groupButton: some View {
        Button(group == nil ? "Group" : "Edit group", systemImage: group == nil ? "plus" : "pencil") { editing = EditedGroup(name: group) }
            .buttonStyle(.plain).fontWeight(.semibold).font(.system(size: AppModel.isMac ? 14 : 15)).padding(.horizontal, 8).frame(minHeight: 44).fixedSize()
    }

    /// Asks how it went after an icon opened another app. The person's own page
    /// asks as well, so not while that is beside the list.
    @ViewBuilder private var outcome: some View {
        if let opened = model.opened, let person = model.graph.person(opened.person), !isBeside(person) {
            ReachOutcome(person: person).frame(maxWidth: 420).padding(.horizontal, 16).padding(.bottom, 12)
        }
    }

    private func isBeside(_ person: Person) -> Bool { navigator.selected == .person(person.id) }

    private var sections: [LetterSection] {
        guard let group else { return model.letters }
        return model.letters.compactMap { section in
            let people = section.people.filter { $0.groups.contains(group) }
            return people.isEmpty ? nil : LetterSection(letter: section.letter, people: people)
        }
    }

    @ViewBuilder private var list: some View {
        let sections = sections
        if sections.isEmpty { Text(model.importedSoFar == nil ? "No people yet" : "Loading…").foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 22) }
        ForEach(sections) { section in
            SectionTitle(section.letter)
            LazyVStack(spacing: 0) {
                ForEach(section.people) { person in
                    PersonRow(person: person, isWide: isWide, isSelected: isSelected(person)) { open(person) }.id(person.id)
                }
            }.padding(.vertical, 6).onCard(hasShadow: false)
        }
    }

    private func open(_ person: PersonSummary) {
        navigator.open(.subject(person.id))
        #if os(macOS)
        isListFocused = true
        #endif
    }

    private func isSelected(_ person: PersonSummary) -> Bool { person.id == navigator.selected }

    #if os(macOS)
    private func move(_ direction: MoveCommandDirection, _ proxy: ScrollViewProxy) {
        guard direction == .up || direction == .down, query.isEmpty else { return }
        let people = sections.flatMap(\.people)
        let next = people.firstIndex { $0.id == navigator.selected }.map { $0 + (direction == .down ? 1 : -1) } ?? 0
        guard people.indices.contains(next) else { return }
        navigator.open(.subject(people[next].id))
        proxy.scrollTo(people[next].id)
    }
    #endif
}
