import PeopleKit
import SwiftUI

/// Everyone, by when you were last in touch.
struct PeoplePage: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var query = ""
    @State private var results = SearchResults()
    @State private var group: String?
    @State private var longestAgoFirst = false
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

    private struct Section: Identifiable {
        let title: String
        let people: [PersonSummary]
        var id: String { title }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        filters
                        list
                    } else { SearchResultList(query: query, results: results) }
                }
                .padding(.horizontal, AppModel.isMac ? 28 : 16).padding(.top, AppModel.isMac ? 24 : 16).padding(.bottom, 28)
                .foregroundStyle(Theme.ink)
            }
            #if os(macOS)
            .focusable().focused($isListFocused).focusEffectDisabled()
            .onMoveCommand { direction in move(direction, proxy) }
            #else
            .scrollDismissesKeyboard(.immediately)
            #endif
        }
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
            Button("Add") {
                model.perform { navigator.open(.person(try model.store.addPerson(named: newName))) }
                newName = ""
            }.disabled(newName.isEmpty)
            Button("Cancel", role: .cancel) { newName = "" }
        }
        #if DEBUG
        .onAppear { if let text = UserDefaults.standard.string(forKey: "query"), query.isEmpty { query = text } }
        #endif
    }

    @ViewBuilder private var header: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: 12) {
            PageTitle(title: "People", subtitle: updated)
            Button("New person", systemImage: "plus") { isAdding = true }.labelStyle(.iconOnly).keyboardShortcut("n").help("New person")
            SearchField(prompt: "Search", text: $query).frame(width: 220)
        }
        ImportProblems()
        #else
        HStack(spacing: 8) {
            PageTitle(title: "People")
            Menu("Add", systemImage: "plus") {
                Button("New person", systemImage: "person") { isAdding = true }
                Button("New group", systemImage: "person.2") { editing = EditedGroup() }
            }.labelStyle(.iconOnly).font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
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
            order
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
                }.fontWeight(.semibold).padding(16).background(Theme.card, in: .rect(cornerRadius: 18)).contentShape(.rect)
            }.buttonStyle(.plain).padding(.top, 12)
        }
        HStack {
            order
            Spacer()
            if group != nil { groupButton }
        }.padding(.top, 6)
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

    private var order: some View {
        Button(longestAgoFirst ? "Longest ago first" : "Most recent first", systemImage: "arrow.up.arrow.down") { longestAgoFirst.toggle() }
            .buttonStyle(.plain).fontWeight(.semibold).font(.system(size: AppModel.isMac ? 14 : 15)).padding(.horizontal, 4).frame(minHeight: 44).fixedSize()
    }

    private var sections: [Section] {
        let phrases = model.phrases
        var recent: [PersonSummary] = [], month: [PersonSummary] = [], older: [PersonSummary] = [], never: [PersonSummary] = []
        for person in model.people where group.map({ person.groups.contains($0) }) ?? true {
            switch person.lastContact.map({ phrases.days(from: $0.date, to: phrases.now) }) {
            case nil: never.append(person)
            case .some(..<7): recent.append(person)
            case .some(..<30): month.append(person)
            case .some: older.append(person)
            }
        }
        var dated = [("Last 7 days", recent), ("Last 30 days", month), ("Longer ago", older)]
        if longestAgoFirst { dated = dated.reversed().map { ($0.0, $0.1.reversed()) } }
        return (dated + [("Never", never)]).filter { !$0.1.isEmpty }.map { Section(title: $0.0, people: $0.1) }
    }

    @ViewBuilder private var list: some View {
        let sections = sections
        if sections.isEmpty { Text(model.importedSoFar == nil ? "No people yet" : "Loading…").foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 22) }
        ForEach(sections) { section in
            SectionTitle(section.title)
            LazyVStack(spacing: 0) {
                ForEach(section.people) { person in
                    if person.id != section.people.first?.id { Theme.line.frame(height: 1) }
                    Button { open(person) } label: { row(person) }.buttonStyle(.plain).id(person.id)
                }
            }.background(Theme.card).clipShape(.rect(cornerRadius: 18))
        }
    }

    private func open(_ person: PersonSummary) {
        navigator.open(.subject(person.id))
        #if os(macOS)
        isListFocused = true
        #endif
    }

    private func headline(_ person: PersonSummary) -> String { person.lastContact?.headline.replacingOccurrences(of: "\n", with: " ") ?? "" }

    #if os(macOS)
    private func move(_ direction: MoveCommandDirection, _ proxy: ScrollViewProxy) {
        guard direction == .up || direction == .down, query.isEmpty else { return }
        let people = sections.flatMap(\.people)
        let next = people.firstIndex { $0.id == navigator.selected }.map { $0 + (direction == .down ? 1 : -1) } ?? 0
        guard people.indices.contains(next) else { return }
        navigator.open(.subject(people[next].id))
        proxy.scrollTo(people[next].id)
    }

    private func row(_ person: PersonSummary) -> some View {
        let isSelected = person.id == navigator.selected
        return HStack(spacing: 12) {
            HStack(spacing: 12) {
                Avatar(person, size: 36)
                Text(person.name).fontWeight(.semibold)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(person.lastContact.map { model.phrases.ago($0.date) } ?? "Never").frame(width: 110, alignment: .leading)
            Text(headline(person)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 14)).lineLimit(1)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(isSelected ? Theme.colour(person).opacity(0.2) : .clear)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    #else
    private func row(_ person: PersonSummary) -> some View {
        HStack(spacing: 12) {
            Avatar(person)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name).fontWeight(.semibold)
                if person.lastContact != nil { Text(headline(person)).font(.system(size: 14)).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 0)
            Text(person.lastContact.map { model.phrases.ago($0.date) } ?? "Never").font(.system(size: 14, weight: .semibold)).fixedSize()
        }.lineLimit(1).padding(.horizontal, 14).padding(.vertical, 9).contentShape(.rect)
    }
    #endif
}
