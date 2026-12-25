import PeopleKit
import SwiftUI

/// Everyone, by how close they are.
struct PeoplePage: View {
    /// Shows only the people in it. The iPhone and the iPad choose it here.
    var fixedGroup: String?
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var query = ""
    @State private var isSearching = false
    @State private var results: SearchResults?
    @State private var chosenGroup: String?
    /// Nil for everyone.
    @State private var isWork: Bool?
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
    /// Whether there is room for a table.
    private var isTable: Bool { AppModel.isMac || Theme.isDense && width >= 640 }

    var body: some View {
        let sections = sections
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        extras
                        if sections.isEmpty { Text(model.importedSoFar == nil ? "No people yet" : "Loading…").foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 22) }
                        if isTable { PeopleTable(sections: sections, width: width - 2 * Theme.margin, open: open) } else { Shelves(sections: sections, open: open) }
                    } else if let results { SearchResultList(query: query, results: results, style: .fitting(width)) }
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
        .background(Theme.page)
        .searchTask(query, results: $results)
        .onChange(of: model.revision) {
            // Its last member may have left.
            if let chosenGroup, !model.graph.groups.contains(chosenGroup) { self.chosenGroup = nil }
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
            let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            Button("Add") {
                model.perform { navigator.open(.person(try model.store.addPerson(named: name))) }
                newName = ""
            }.disabled(name.isEmpty)
            Button("Cancel", role: .cancel) { newName = "" }
        }
        #if DEBUG
        .onAppear { if let text = UserDefaults.standard.string(forKey: "query"), query.isEmpty { (query, isSearching) = (text, true) } }
        #endif
    }

    private var sections: [CircleSection] {
        let people = model.people.filter { person in
            group.map(person.groups.contains) ?? true && isWork.map { person.isWork == $0 } ?? true
        }
        return CircleSection.sections(people, next: Set(model.nextSteps.keys), now: model.now)
    }

    // MARK: The top

    private var title: String { group.map(PeopleGraph.title(ofGroup:)) ?? "People" }
    private var segments: some View { Segments(options: [(nil, "Everyone"), (false, "Personal"), (true, "Work")] as [(Bool?, String)], selection: $isWork) }

    @ViewBuilder private var header: some View {
        if isTable {
            let wide: CGFloat = Theme.fit(300, iPad: 300, mac: 250)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    PageTitle(title: title).lineLimit(1)
                    segments.frame(width: wide)
                    tools
                }
                // Beside a person, there may not be enough room.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        PageTitle(title: title).lineLimit(1)
                        tools
                    }
                    segments.frame(maxWidth: wide)
                }
            }.padding(.bottom, Theme.fit(12, iPad: 12, mac: 10))
            #if os(macOS)
            ImportProblems()
            #endif
        } else {
            HStack(spacing: 8) {
                PageTitle(title: title).lineLimit(1)
                groupMenu
                RoundButton("Search", symbol: isSearching ? "xmark" : "magnifyingglass") {
                    isSearching.toggle()
                    (query, isSearchFocused) = ("", isSearching)
                }
                addMenu
            }
            if isSearching { SearchField(prompt: "Search people, notes and messages", text: $query).focused($isSearchFocused).padding(.top, 10) }
            if query.isEmpty { segments.padding(.top, 12) }
        }
    }

    /// On the right of a table's title.
    @ViewBuilder private var tools: some View {
        SearchField(prompt: "Search", text: $query).frame(minWidth: 110, idealWidth: 150, maxWidth: 200)
        #if os(iOS)
        groupMenu
        #endif
        addMenu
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

    @ViewBuilder private var groupMenu: some View {
        if !model.graph.groups.isEmpty {
            round("Groups", group == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") {
                Picker("Group", selection: $chosenGroup) {
                    Text("Everyone").tag(String?.none)
                    ForEach(model.graph.groups, id: \.self) { Text(PeopleGraph.title(ofGroup: $0)).tag(String?.some($0)) }
                }.pickerStyle(.inline).labelsHidden()
                if let group { Button("Edit group", systemImage: "pencil") { editing = EditedGroup(name: group) } }
            }
        }
    }

    private func round(_ title: String, _ symbol: String, @ViewBuilder _ content: () -> some View) -> some View {
        Menu(content: content) {
            Image(systemName: symbol).font(.system(size: Theme.fit(18, iPad: 16, mac: 13), weight: .semibold)).foregroundStyle(Hue.plum.ink)
                .frame(width: RoundButton.size, height: RoundButton.size).background(Hue.plum.tint, in: .circle).contentShape(.circle)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(title).help(title)
    }

    /// What helps to sort people out.
    @ViewBuilder private var extras: some View {
        let reviews = !AppModel.isMac && model.toReview > 0
        if reviews || model.toPlace > 0, group == nil {
            HStack(spacing: 8) {
                if reviews { Button("\(model.toReview) to review") { navigator.open(.review) }.buttonStyle(.pill(.quiet)) }
                if model.toPlace > 0 { Button("How close? \(model.toPlace) \(model.toPlace == 1 ? "person" : "people")") { model.isPlacing = true }.buttonStyle(.pill(.quiet)) }
            }.padding(.top, isTable ? 0 : 12).padding(.bottom, isTable ? 12 : 0)
        }
    }

    // MARK: Selecting

    private func open(_ person: PersonSummary) {
        navigator.open(.subject(person.id))
        #if os(macOS)
        isListFocused = true
        #endif
    }

    #if os(macOS)
    private func move(_ direction: MoveCommandDirection, _ sections: [CircleSection], _ proxy: ScrollViewProxy) {
        guard direction == .up || direction == .down, query.isEmpty else { return }
        let people = sections.flatMap(\.people)
        let next = people.firstIndex { $0.id == navigator.selected }.map { $0 + (direction == .down ? 1 : -1) } ?? 0
        guard people.indices.contains(next) else { return }
        navigator.open(.subject(people[next].id))
        proxy.scrollTo(people[next].id)
    }
    #endif
}

extension AppModel {
    /// "Inner circle", or "No circle"
    func title(of circle: SocialCircle?) -> String { circle?.title ?? "No circle" }
    func rhythm(of circle: SocialCircle?) -> String { circle.map { phrases.every(days: $0.intervalDays) } ?? "no reminders" }

    /// "4 days", "Today", or nothing for someone you were never in touch with.
    func since(_ person: PersonSummary) -> String {
        guard let last = person.lastContact else { return "Never" }
        let days = phrases.days(from: last.date, to: now)
        return days <= 1 ? phrases.ago(last.date) : phrases.span(days: days)
    }
}

extension View {
    /// What can be done with someone in a list.
    func personMenu(_ person: PersonSummary) -> some View { modifier(PersonSummaryMenu(person: person)) }
}

private struct PersonSummaryMenu: ViewModifier {
    let person: PersonSummary
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.contextMenu {
            if case let .person(id) = person.id {
                ForEach(model.ways(for: person)) { way in Button("\(way.channel.name), \(way.identity.formatted)") { model.open(way, with: openURL) } }
                Button("Write a note", systemImage: "pencil") { model.write(about: id) }
                Menu("Circle", systemImage: "circle.dashed") {
                    ForEach(SocialCircle.allCases) { circle in Button("\(circle.title), \(model.rhythm(of: circle))") { model.perform { try model.store.setCircle(circle, of: id) } } }
                    Button("No circle") { model.perform { try model.store.setCircle(nil, of: id) } }
                }
            }
        }
    }
}

// MARK: Shelves

/// A shelf with faces for every circle.
private struct Shelves: View {
    let sections: [CircleSection]
    let open: (PersonSummary) -> Void
    @Environment(AppModel.self) private var model
    @State private var showsRest = false

    var body: some View {
        ForEach(sections) { section in
            if let circle = section.circle { shelf(section, circle) } else { rest(section) }
        }
    }

    private func shelf(_ section: CircleSection, _ circle: SocialCircle) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(circle.title).font(.system(size: 18, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(model.rhythm(of: circle)).font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            faces(section.people, isSmall: circle == .wider)
        }
        .padding(.horizontal, 14).padding(.vertical, 14).onCard(hasShadow: section.people.count < 100).padding(.top, 12)
    }

    private func faces(_ people: [PersonSummary], isSmall: Bool) -> some View {
        let size: CGFloat = isSmall ? 56 : 72
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: 110), spacing: 4, alignment: .top)], spacing: 12) {
            ForEach(people) { person in
                let isOver = person.ring(at: model.now) == .over
                Button { open(person) } label: {
                    VStack(spacing: 1) {
                        RingAvatar(person, now: model.now, size: size).padding(.bottom, 4)
                        Text(person.name.split(separator: " ").first.map(String.init) ?? person.name).font(.system(size: 14, weight: .semibold))
                        Text(model.since(person)).font(.system(size: 13, weight: isOver ? .bold : .regular)).foregroundStyle(isOver ? Theme.hue(person).ink : Theme.muted)
                    }.lineLimit(1).frame(maxWidth: .infinity).contentShape(.rect)
                }
                .buttonStyle(.plain).personMenu(person)
                .accessibilityLabel("\(person.name), \(model.since(person))")
            }
        }
    }

    @ViewBuilder private func rest(_ section: CircleSection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation(.snappy) { showsRest.toggle() } } label: {
                HStack {
                    Text("No circle").font(.system(size: 18, weight: .bold))
                    Spacer()
                    Text("\(section.people.count) \(section.people.count == 1 ? "person" : "people")").font(.system(size: 14)).foregroundStyle(Theme.muted)
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
                }.contentShape(.rect)
            }.buttonStyle(.plain)
            if isOpen { faces(section.people, isSmall: true) }
        }.padding(.horizontal, 14).padding(.vertical, 14).onCard(hasShadow: false).padding(.top, 12)
    }

    /// Open from the start while nobody has a circle.
    private var isOpen: Bool { showsRest || sections.count == 1 }
}

// MARK: The table

/// A table for every circle: when you were last in touch, what is next, and
/// the latest note.
private struct PeopleTable: View {
    let sections: [CircleSection]
    let width: CGFloat
    let open: (PersonSummary) -> Void
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    /// How wide each column is. Those there is no room for are nil.
    private struct Columns {
        var name, last: CGFloat
        var next: CGFloat?, note: CGFloat?, from: CGFloat?

        init(_ width: CGFloat) {
            last = Theme.fit(130, iPad: 126, mac: 106)
            let isDense = AppModel.isMac
            from = width >= (isDense ? 860 : 980) ? (isDense ? 124 : 140) : nil
            name = max(isDense ? 190 : 220, min(270, width * 0.24))
            var rest = width - name - last - (from ?? 0) - 24
            if rest > (isDense ? 330 : 380) { (next, note) = (rest * 0.5, rest * 0.5) } else if rest > 150 { next = rest } else {
                name += max(0, rest)
                rest = 0
            }
        }
    }

    static let row: CGFloat = Theme.fit(44, iPad: 42, mac: 30)
    /// Without a circle, there can be thousands.
    private static let few = 60
    @State private var showsAll = false

    var body: some View {
        let columns = Columns(width)
        ForEach(sections) { section in
            let people = section.circle == nil && !showsAll ? Array(section.people.prefix(Self.few)) : section.people
            let hasMore = people.count < section.people.count
            head(section, columns).onCard(isFirst: true, isLast: false).padding(.top, section.id == sections.first?.id ? 0 : Theme.fit(12, iPad: 12, mac: 10))
            ForEach(people) { person in
                PeopleTableRow(person: person, name: columns.name, last: columns.last, next: columns.next, note: columns.note, from: columns.from, isSelected: person.id == navigator.selected) { open(person) }
                    .overlay(alignment: .top) { Theme.line.frame(height: 1) }
                    .onCard(isFirst: false, isLast: !hasMore && person.id == people.last?.id)
                    .id(person.id)
            }
            if hasMore {
                Button { showsAll = true } label: {
                    Text("Show all \(section.people.count)").font(.system(size: Theme.text, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, minHeight: Self.row, alignment: .leading).contentShape(.rect)
                }.buttonStyle(.plain).overlay(alignment: .top) { Theme.line.frame(height: 1) }.onCard(isFirst: false, isLast: true)
            }
        }
    }

    private func head(_ section: CircleSection, _ columns: Columns) -> some View {
        HStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(model.title(of: section.circle)).font(.system(size: Theme.sectionTitle, weight: .bold)).foregroundStyle(Theme.ink)
                Text(model.rhythm(of: section.circle)).font(.system(size: Theme.small)).foregroundStyle(Theme.muted)
            }.frame(width: columns.name, alignment: .leading).accessibilityAddTraits(.isHeader)
            Group {
                Text("Last in touch").frame(width: columns.last, alignment: .leading)
                if let next = columns.next { Text("Next").frame(width: next, alignment: .leading) }
                if let note = columns.note { Text("Latest note").frame(width: note, alignment: .leading) }
                if let from = columns.from { Text("From").frame(width: from, alignment: .leading) }
            }.font(.system(size: Theme.small, weight: .semibold)).foregroundStyle(Theme.muted)
        }.lineLimit(1).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: Self.row - 4, alignment: .leading)
    }
}

private struct PeopleTableRow: View {
    let person: PersonSummary
    let name, last: CGFloat
    let next, note, from: CGFloat?
    let isSelected: Bool
    let open: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let hue = Theme.hue(person), isOver = person.ring(at: model.now) == .over
        Button(action: open) {
            HStack(spacing: 0) {
                HStack(spacing: Theme.fit(10, iPad: 10, mac: 8)) {
                    RingAvatar(person, now: model.now, size: PeopleTable.row - 6)
                    Text(person.name).fontWeight(.semibold).foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                }
                .frame(width: name - 8).padding(.leading, 4).frame(height: PeopleTable.row - 2)
                .background(isSelected ? hue.tint : .clear, in: .rect(cornerRadius: Theme.innerRadius - 1)).padding(.leading, -4).padding(.trailing, 8)
                HStack(spacing: 6) {
                    if let channel = person.lastContact?.channel { Image(systemName: TimelineEntry.Kind(channel).symbol).font(.system(size: Theme.fit(13, iPad: 13, mac: 11))).frame(width: Theme.fit(20, iPad: 19, mac: 16)).accessibilityHidden(true) }
                    Text(model.since(person)).fontWeight(isOver ? .bold : .regular)
                }.foregroundStyle(isOver ? hue.ink : Theme.muted).frame(width: last, alignment: .leading)
                if let next { step.frame(width: next, alignment: .leading) }
                if let note { latestNote.padding(.trailing, 10).frame(width: note, alignment: .leading) }
                if let from { Text(person.from ?? "").foregroundStyle(Theme.muted).frame(width: from, alignment: .leading) }
            }
            .font(.system(size: Theme.text)).lineLimit(1)
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: PeopleTable.row, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain).personMenu(person)
        .accessibilityElement(children: .combine).accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var id: EntityID? { if case let .person(id) = person.id { id } else { nil } }

    @ViewBuilder private var step: some View {
        if let id, let step = model.nextSteps[id] {
            HStack(spacing: 8) {
                Text(step.text).fontWeight(.semibold).foregroundStyle(Theme.ink)
                if let date = step.date { Text(model.phrases.days(from: model.now, to: date) < 7 ? model.phrases.ahead(date) : model.phrases.short(date)).foregroundStyle(Theme.muted).fixedSize() }
            }.padding(.trailing, 10)
        } else { Text("") }
    }

    @ViewBuilder private var latestNote: some View {
        if let id, let missing = model.daily.missingNotes.first(where: { $0.person == id }) {
            // The row is a button already.
            Text("Write a note").foregroundStyle(Theme.accent).onTapGesture { model.write(about: missing) }
        } else { Text((person.note ?? "").replacingOccurrences(of: "\n", with: " ")).foregroundStyle(Theme.ink) }
    }
}
