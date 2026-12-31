import PeopleKit
import SwiftUI

/// Everyone, as an address book.
struct PeoplePage: View {
    /// Shows only the people in it. The iPhone and the iPad choose it here.
    var fixedGroup: String?
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var query = ""
    @State private var results: SearchResults?
    @State private var chosenGroup: String?
    /// Nil for everyone.
    @State private var isWork: Bool?
    /// The people to change together. Nil while nobody is being selected.
    @State private var selection: Set<EntityID>?
    /// Who the search leaves to select from. Nil without one.
    @State private var found: Set<EntityID>?
    @State private var width: CGFloat = 0
    @State private var isAdding = false
    @State private var newName = ""
    @State private var editing: EditedGroup?
    @FocusState private var isSearchFocused: Bool
    #if os(macOS)
    @FocusState private var isListFocused: Bool
    #endif

    struct EditedGroup: Identifiable {
        var name: String?
        var id: String { name ?? "" }
    }

    private var group: String? { fixedGroup ?? chosenGroup }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let sections = sections
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header(sections)
                    if isSearching, selection == nil {
                        if let results { SearchResultList(query: query, results: results, style: .fitting(width)) }
                    } else {
                        extras
                        if let hidden = hiddenText(sections) { Text(hidden).font(.system(size: Theme.text)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.bottom, 10) }
                        if sections.isEmpty { Text(emptyText).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 12) }
                        AddressBookList(sections: sections, width: width - 2 * Theme.margin, selection: $selection, select: select, open: open)
                    }
                }
                .pagePadding()
                .foregroundStyle(Theme.ink)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            #if os(macOS)
            .focusable().focused($isListFocused).focusEffectDisabled()
            .onMoveCommand { direction in move(direction, sections, proxy) }
            #else
            .scrollDismissesKeyboard(.immediately)
            #endif
            #if DEBUG
            // For Scripts/screenshots.sh.
            .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "end") ? .bottom : nil)
            #endif
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selection { SelectionBar(people: selection) { self.selection = [] } }
        }
        .background(Theme.page)
        .searchTask(selection == nil ? query : "", results: $results)
        .task(id: Finding(query: selection == nil ? "" : query, revision: model.revision)) { found = selection == nil || !isSearching ? nil : model.graph.people(matching: query) }
        .onChange(of: model.revision) {
            // Its last member may have left.
            if let chosenGroup, !model.graph.groups.contains(chosenGroup) { self.chosenGroup = nil }
            // Someone may be deleted or merged since.
            if let selection { self.selection = Set(selection.compactMap(model.graph.resolve)) }
        }
        .sheet(item: $editing) { edited in
            GroupEditor(group: edited.name) { name in
                #if os(macOS)
                navigator.place = name.map(Navigator.Place.group) ?? .people
                #else
                chosenGroup = name
                #endif
            }
        }
        .alert("New person", isPresented: $isAdding) {
            TextField("Name", text: $newName)
            Button("Add") {
                // Read here, because the alert can still have the button of an earlier text.
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                model.perform { navigator.open(.person(try model.store.addPerson(named: name))) }
                newName = ""
            }.disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { newName = "" }
        }
        #if DEBUG
        .onAppear {
            if let text = UserDefaults.standard.string(forKey: "query"), query.isEmpty { query = text }
            if UserDefaults.standard.bool(forKey: "circles") { model.groupsByCircle = true }
            if UserDefaults.standard.bool(forKey: "select") { selection = [DemoData.ines, DemoData.hanna, DemoData.elise] }
        }
        #endif
    }

    private struct Finding: Equatable { var query: String; var revision: Int }

    private var sections: [AddressBookSection] {
        let people = model.peopleByName.filter { person in
            group.map(person.groups.contains) ?? true && isWork.map { person.isWork == $0 } ?? true && (selection == nil ? nil : found).map { person.person.map($0.contains) ?? false } ?? true
        }
        return AddressBookSection.sections(people, byCircle: model.groupsByCircle)
    }

    private var emptyText: String {
        if !model.people.isEmpty { return "Nobody here" }
        return model.importedSoFar == nil ? "No people yet" : "Loading…"
    }

    /// The buttons are about those as well.
    private func hiddenText(_ sections: [AddressBookSection]) -> String? {
        guard let selection, !selection.isEmpty else { return nil }
        let count = selection.subtracting(sections.flatMap(\.rows).compactMap(\.person.person)).count
        return count == 0 ? nil : "\(count) selected \(count == 1 ? "person isn’t" : "people aren’t") in this list"
    }

    // MARK: The top

    private var title: String {
        if let selection { return selection.isEmpty ? "Select people" : "\(selection.count) selected" }
        let work = isWork.map { $0 ? "Work" : "Personal" }
        return group.map { group in [PeopleGraph.title(ofGroup: group), work?.lowercased()].compactMap { $0 }.joined(separator: ", ") } ?? work ?? "People"
    }

    @ViewBuilder private func header(_ sections: [AddressBookSection]) -> some View {
        let shown = Set(sections.flatMap(\.rows).compactMap(\.person.person))
        Group {
            if Theme.isDense {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        PageTitle(title: title).lineLimit(1)
                        searchField.frame(minWidth: 110, idealWidth: 150, maxWidth: 200)
                        if selection != nil { allButton(shown) }
                        buttons
                    }
                    // Beside a person, there may not be enough room.
                    twoLines(shown)
                }
            } else { twoLines(shown) }
        }.padding(.bottom, 12)
        #if os(macOS)
        ImportProblems()
        #endif
    }

    private func twoLines(_ shown: Set<EntityID>) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                PageTitle(title: title).lineLimit(1).minimumScaleFactor(0.7)
                buttons
            }
            HStack(spacing: 8) {
                searchField
                if selection != nil { allButton(shown) }
            }
        }
    }

    private var searchField: some View {
        SearchField(prompt: selection != nil ? "Search people" : Theme.isDense ? "Search" : "Search people, notes and messages", text: $query).focused($isSearchFocused)
    }

    @ViewBuilder private var buttons: some View {
        viewMenu
        if selection == nil {
            RoundButton("Select", symbol: "checkmark.circle") { select(nil) }.help("Select")
            addMenu
        } else {
            Button("Done") {
                (selection, query) = (nil, "")
                // Otherwise the keyboard stays over the tabs.
                isSearchFocused = false
            }.buttonStyle(.pill()).fixedSize().keyboardShortcut(.cancelAction)
        }
    }

    /// Selects everyone in sight, or nobody of them once they all are.
    private func allButton(_ shown: Set<EntityID>) -> some View {
        let hasAll = !shown.isEmpty && selection.map(shown.isSubset) ?? false
        return Button(hasAll ? "None" : "All") { if hasAll { selection?.subtract(shown) } else { selection?.formUnion(shown) } }
            .buttonStyle(.pill(.quiet)).fixedSize().disabled(shown.isEmpty).accessibilityLabel(hasAll ? "Select none" : "Select all")
    }

    private var addMenu: some View {
        round("Add", "plus") {
            Button("New person", systemImage: "person") { isAdding = true }
            Button("New group", systemImage: "person.2") { editing = EditedGroup() }
            #if os(macOS)
            if let group { Button("Edit group", systemImage: "pencil") { editing = EditedGroup(name: group) } }
            #endif
        }
    }

    /// Who is on the page, and in what order.
    private var viewMenu: some View {
        @Bindable var model = model
        let isFiltered = chosenGroup != nil || isWork != nil
        return round("View", isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
            Picker("Order", selection: $model.groupsByCircle) {
                Text("By name").tag(false)
                Text("By circle").tag(true)
            }.pickerStyle(.inline).labelsHidden()
            Picker("Show", selection: $isWork) {
                Text("Personal and work").tag(Bool?.none)
                Text("Personal").tag(Bool?.some(false))
                Text("Work").tag(Bool?.some(true))
            }.pickerStyle(.inline).labelsHidden()
            #if os(iOS)
            if !model.graph.groups.isEmpty {
                Picker("Group", selection: $chosenGroup) {
                    Text("All groups").tag(String?.none)
                    ForEach(model.graph.groups, id: \.self) { Text(PeopleGraph.title(ofGroup: $0)).tag(String?.some($0)) }
                }.pickerStyle(.inline).labelsHidden()
                if let group { Button("Edit group", systemImage: "pencil") { editing = EditedGroup(name: group) } }
            }
            #endif
            if model.toPlace > 0, selection == nil {
                Divider()
                Button(placingTitle, systemImage: "circle.dashed") { model.isPlacing = true }
            }
        }
    }

    private func round(_ title: String, _ symbol: String, @ViewBuilder _ content: () -> some View) -> some View {
        Menu(content: content) {
            Image(systemName: symbol).font(.system(size: Theme.fit(18, iPad: 16, mac: 13), weight: .semibold)).foregroundStyle(Hue.plum.ink)
                .frame(width: RoundButton.size, height: RoundButton.size).background(Hue.plum.tint, in: .circle).contentShape(.circle)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(title).help(title)
    }

    private var placingTitle: String { "How close? \(model.toPlace) \(model.toPlace == 1 ? "person" : "people")" }

    /// What helps to sort people out.
    @ViewBuilder private var extras: some View {
        let reviews = !AppModel.isMac && model.toReview > 0, places = model.groupsByCircle && model.toPlace > 0
        if reviews || places, group == nil, selection == nil {
            HStack(spacing: 8) {
                if reviews { Button("\(model.toReview) to review") { navigator.open(.review) }.buttonStyle(.pill(.quiet)) }
                if places { Button(placingTitle) { model.isPlacing = true }.buttonStyle(.pill(.quiet)) }
            }.padding(.bottom, 12)
        }
    }

    // MARK: Opening and selecting

    private func open(_ person: PersonSummary) {
        navigator.open(.subject(person.id))
        #if os(macOS)
        isListFocused = true
        #endif
    }

    /// Starts selecting, with this person if there is one.
    private func select(_ person: EntityID?) {
        // The person beside the list isn't what the buttons are about.
        if navigator.selected != nil { navigator.leave() }
        selection = Set([person].compactMap { $0 })
    }

    #if os(macOS)
    private func move(_ direction: MoveCommandDirection, _ sections: [AddressBookSection], _ proxy: ScrollViewProxy) {
        guard direction == .up || direction == .down, query.isEmpty, selection == nil else { return }
        let people = sections.flatMap(\.rows)
        let next = people.firstIndex { $0.id == navigator.selected }.map { $0 + (direction == .down ? 1 : -1) } ?? 0
        guard people.indices.contains(next) else { return }
        navigator.open(.subject(people[next].id))
        proxy.scrollTo(AddressBookList.Place(section: sections.first { $0.rows.contains { $0.id == people[next].id } }?.kind ?? .everyone, person: people[next].id))
    }
    #endif
}

extension AppModel {
    func rhythm(of circle: SocialCircle?) -> String { circle.map { phrases.every(days: $0.intervalDays) } ?? "no reminders" }
}

extension PersonSummary {
    /// Nil for a number without a name.
    var person: EntityID? { if case let .person(id) = id { id } else { nil } }
}

// MARK: The list

/// People below each other, on a card for every section.
private struct AddressBookList: View {
    let sections: [AddressBookSection]
    let width: CGFloat
    @Binding var selection: Set<EntityID>?
    /// Starts selecting with someone.
    let select: (EntityID) -> Void
    let open: (PersonSummary) -> Void
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    /// Names a row for the scroll view. With the person alone, a row that goes
    /// to another section would keep the corners it had.
    struct Place: Hashable {
        let section: AddressBookSection.Kind
        let person: PersonSummary.Subject
    }

    var body: some View {
        ForEach(sections) { section in
            if case let .circle(circle) = section.kind {
                head(circle, count: section.rows.count).onCard(isFirst: true, isLast: false).padding(.top, section.id == sections.first?.id ? 0 : Theme.fit(12, iPad: 12, mac: 10))
            }
            ForEach(section.rows) { row in
                let isFirst = section.kind == .everyone && row.id == section.rows.first?.id
                AddressBookRow(row: row, isWide: width >= Theme.fit(700, iPad: 560, mac: 480), isOpen: row.id == navigator.selected, isSelected: selection.map { row.person.person.map($0.contains) ?? false }) { tap(row.person) }
                    .modifier(PersonSummaryMenu(person: row.person, select: selection == nil ? select : nil))
                    .onCard(isFirst: isFirst, isLast: row.id == section.rows.last?.id)
                    .id(Place(section: section.kind, person: row.id))
            }
        }
    }

    private func tap(_ person: PersonSummary) {
        if selection == nil { open(person) } else if let id = person.person { selection?.formSymmetricDifference([id]) }
    }

    private func head(_ circle: SocialCircle?, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(circle?.title ?? "No circle").font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink)
            Text(model.rhythm(of: circle)).font(.system(size: Theme.small)).foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
            Text("\(count)").font(.system(size: Theme.small)).foregroundStyle(Theme.muted).accessibilityLabel(count == 1 ? "1 person" : "\(count) people")
        }
        .lineLimit(1).padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: Theme.fit(44, iPad: 38, mac: 28), alignment: .leading)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// Someone's name and where you know them from. Where there is room, icons for
/// the apps that reach them.
private struct AddressBookRow: View {
    let row: AddressBookSection.Row
    let isWide: Bool
    /// Whether they are shown beside the list.
    let isOpen: Bool
    /// Nil while nobody is being selected.
    let isSelected: Bool?
    let action: () -> Void
    @Environment(AppModel.self) private var model

    private static let height: CGFloat = Theme.fit(56, iPad: 46, mac: 34)
    private static let face: CGFloat = Theme.fit(40, iPad: 34, mac: 26)
    /// Of the column with the letters.
    private static let letter: CGFloat = Theme.fit(18, iPad: 18, mac: 16)

    var body: some View {
        let person = row.person, ways = isWide && isSelected == nil ? model.ways(for: person) : [], from = person.from ?? ""
        Button(action: action) {
            HStack(spacing: Theme.fit(10, iPad: 10, mac: 8)) {
                Text(row.letter ?? "").font(.system(size: Theme.small, weight: .bold)).foregroundStyle(Theme.accent).frame(width: Self.letter).accessibilityHidden(true)
                Avatar(person, size: Self.face)
                if isWide {
                    Text(person.name).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
                    Text(from).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
                    if isSelected == nil { Color.clear.frame(width: WayIcons.width * CGFloat(WayIcons.most), height: 1) }
                } else {
                    TwoLines(title: person.name, detail: from).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let isSelected {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.system(size: Theme.fit(22, iPad: 20, mac: 16))).foregroundStyle(Theme.accent).accessibilityHidden(true)
                }
            }
            .font(.system(size: Theme.text)).lineLimit(1).foregroundStyle(Theme.ink)
            .padding(.leading, 4).padding(.trailing, 10).frame(minHeight: Self.height)
            .background(isOpen ? Theme.hue(person).tint : .clear, in: .rect(cornerRadius: Theme.innerRadius))
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isOpen || isSelected == true ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) { WayIcons(name: person.name, ways: ways).padding(.trailing, 10) }
        .padding(.horizontal, 6)
    }
}

/// What can be done with someone in the list.
private struct PersonSummaryMenu: ViewModifier {
    let person: PersonSummary
    /// Nil while people are being selected.
    let select: ((EntityID) -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.contextMenu {
            if let id = person.person, let select {
                ForEach(model.ways(for: person)) { way in Button("\(way.channel.name), \(way.identity.formatted)") { model.open(way, with: openURL) } }
                Button("Write a note", systemImage: "pencil") { model.write(about: id) }
                Menu("Circle", systemImage: "circle.dashed") {
                    ForEach(SocialCircle.allCases) { circle in Button("\(circle.title), \(model.rhythm(of: circle))") { model.perform { try model.store.setCircle(circle, of: id) } } }
                    Button("No circle") { model.perform { try model.store.setCircle(nil, of: id) } }
                }
                Button("Select", systemImage: "checkmark.circle") { select(id) }
            }
        }
    }
}
