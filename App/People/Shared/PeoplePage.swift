import PeopleKit
import SwiftUI

/// Everyone from A to Z, with the apps that reach them.
struct PeoplePage: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var query = ""
    @State private var results: SearchResults?
    @State private var group: String?
    /// What there is room for in a row.
    @State private var fitting = PersonRow.Style.fitting(0)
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
                    } else if let results { SearchResultList(query: query, results: results, style: style) }
                }
                .pagePadding()
                .foregroundStyle(Theme.ink)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fitting = .fitting($0) }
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

    /// The icons are left out only beside someone, whose column has them.
    private var style: PersonRow.Style { fitting == .short && navigator.selected == nil ? .twoLines : fitting }
    /// Whether the title and the search fit beside each other.
    private var hasWideHeader: Bool { fitting == .full || fitting == .line }

    @ViewBuilder private var header: some View {
        #if os(macOS)
        HStack(alignment: hasWideHeader ? .center : .top, spacing: 10) {
            PageTitle(title: "People", subtitle: updated, isOnOneLine: hasWideHeader).fixedSize()
            Spacer(minLength: 0)
            // Gives way to the title in a narrow window.
            SearchField(prompt: "Search", text: $query).frame(minWidth: 110, maxWidth: 220).layoutPriority(1)
            RoundButton("New person", symbol: "plus") { isAdding = true }.keyboardShortcut("n").help("New person")
        }
        ImportProblems()
        #else
        HStack(spacing: 8) {
            PageTitle(title: "People")
            if hasSearchBeside { SearchField(prompt: "Search", text: $query).frame(maxWidth: 300) }
            Menu("Add", systemImage: "plus") {
                Button("New person", systemImage: "person") { isAdding = true }
                Button("New group", systemImage: "person.2") { editing = EditedGroup() }
            }.labelStyle(.iconOnly).font(.system(size: Theme.fit(20, iPad: 17, mac: 13), weight: .semibold)).foregroundStyle(Hue.plum.ink)
                .frame(width: RoundButton.size, height: RoundButton.size).background(Hue.plum.tint, in: .circle)
        }
        if !hasSearchBeside { SearchField(prompt: "Search", text: $query).padding(.top, 8) }
        #endif
    }

    #if os(iOS)
    private var hasSearchBeside: Bool { Theme.isDense && hasWideHeader }
    #endif

    private var updated: String {
        if let count = model.importedSoFar { return count > 0 ? "Updating, \(count) new" : "Updating…" }
        return model.lastUpdated(model.importedAt)
    }

    @ViewBuilder private var filters: some View {
        HStack(spacing: 6) {
            Chips(options: groups, selection: $group)
            #if os(macOS)
            groupButton
            #else
            if Theme.isDense {
                if group != nil { groupButton }
                if model.toReview > 0 { Button("\(model.toReview) to review") { navigator.open(.review) }.buttonStyle(.pill(.quiet)).fixedSize() }
            }
            #endif
        }.padding(.top, Theme.fit(14, iPad: 10, mac: 10))
        #if os(iOS)
        if !Theme.isDense, model.toReview > 0 {
            Button { navigator.open(.review) } label: {
                HStack {
                    Text("To review")
                    Spacer()
                    Text("\(model.toReview)")
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).accessibilityHidden(true)
                }.fontWeight(.semibold).padding(16).onCard().contentShape(.rect)
            }.buttonStyle(.plain).padding(.top, 12)
        }
        if !Theme.isDense, group != nil { groupButton.padding(.top, 6) }
        #endif
    }

    private var groups: [(String?, String)] {
        var options: [(String?, String)] = [(nil, "Everyone")]
        for group in model.graph.groups { options.append((group, PeopleGraph.title(ofGroup: group))) }
        return options
    }

    private var groupButton: some View {
        Button(group == nil ? "Group" : "Edit group", systemImage: group == nil ? "plus" : "pencil") { editing = EditedGroup(name: group) }
            .buttonStyle(.plain).fontWeight(.semibold).font(.system(size: Theme.text)).padding(.horizontal, 8).frame(minHeight: Theme.fit(44, iPad: 38, mac: 28)).fixedSize()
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
        if style == .twoLines {
            ForEach(sections) { section in
                SectionTitle(section.letter)
                LazyVStack(spacing: 0) {
                    ForEach(section.people) { person in row(person) }
                }.padding(.vertical, 6).onCard(hasShadow: false)
            }
        } else if !sections.isEmpty {
            // One card, with the letters beside the names.
            ForEach(sections) { section in
                ForEach(section.people) { person in
                    let isFirst = person.id == section.people.first?.id
                    let isTop = isFirst && section.id == sections.first?.id
                    row(person)
                        .padding(.leading, Self.letterWidth)
                        .overlay(alignment: .leading) { if isFirst { letter(section.letter) } }
                        .overlay(alignment: .top) { if isFirst, !isTop { Theme.line.frame(height: 1).padding(.horizontal, 12) } }
                        .onCard(isFirst: isTop, isLast: section.id == sections.last?.id && person.id == section.people.last?.id)
                        .padding(.top, isTop ? 10 : 0)
                }
            }
        }
    }

    private static let letterWidth: CGFloat = Theme.fit(30, iPad: 30, mac: 26)

    private func letter(_ letter: String) -> some View {
        Text(letter).font(.system(size: Theme.small, weight: .bold)).foregroundStyle(Theme.muted)
            .frame(width: Self.letterWidth, alignment: .center).padding(.leading, 5)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ person: PersonSummary) -> some View {
        PersonRow(person: person, style: style, isSelected: isSelected(person)) { open(person) }.id(person.id)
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
