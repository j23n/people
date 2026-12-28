import PeopleKit
import SwiftUI

/// What to do with the selected people, at the bottom of the People page.
struct SelectionBar: View {
    let people: Set<EntityID>
    /// Selects nobody, for the next ones.
    let clear: () -> Void
    @Environment(AppModel.self) private var model
    @State private var done: Done?
    @State private var isAddingGroup = false
    @State private var confirmsDeletion = false

    /// The last change, until someone else is selected.
    private struct Done {
        let text: String
        let change: PeopleChange
    }

    var body: some View {
        HStack(spacing: Theme.fit(6, iPad: 8, mac: 6)) {
            if let done, people.isEmpty {
                Text(done.text).font(.system(size: Theme.text, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1).padding(.leading, 10)
                Button("Undo") {
                    model.perform { try model.store.undo(done.change) }
                    self.done = nil
                }.buttonStyle(.pill(.quiet)).fixedSize()
            } else {
                Group {
                    circles
                    intervals
                    groups
                    Button { confirmsDeletion = true } label: { Image(systemName: "trash") }.buttonStyle(.pill(.danger)).accessibilityLabel("Delete").help("Delete")
                }.fixedSize().disabled(people.isEmpty)
            }
        }
        .padding(6).background(Theme.card, in: .capsule).shadow(color: Theme.shadow, radius: 12, y: 4).overlay { Capsule().strokeBorder(Theme.line) }
        .padding(.horizontal, Theme.margin).padding(.vertical, 10).frame(maxWidth: .infinity)
        .sheet(isPresented: $isAddingGroup) { GroupEditor(group: nil, firstMembers: people) { if $0 != nil { clear() } } }
        .alert("Delete \(count)?", isPresented: $confirmsDeletion) {
            Button("Delete", role: .destructive) {
                model.delete(people.compactMap(model.graph.person))
                done = nil
                clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("\(names)\n\nDeletes their notes, reminders and details in this app, on all your devices. Messages and calls stay in the log, and Contacts stays as it is.") }
    }

    private var circles: some View {
        Menu("Circle") {
            ForEach(SocialCircle.allCases) { circle in Button("\(circle.title), \(model.rhythm(of: circle))") { change(circle.title) { try $0.setCircle(circle, of: people) } } }
            Button("No circle") { change("No circle") { try $0.setCircle(nil, of: people) } }
            Divider()
            Button("Personal") { change("Personal") { try $0.setIsWork(false, of: people) } }
            Button("Work") { change("Work") { try $0.setIsWork(true, of: people) } }
        }.modifier(BarMenu())
    }

    private var intervals: some View {
        Menu("Interval") {
            ForEach(Phrases.intervals, id: \.self) { days in
                let title = sentence(model.phrases.every(days: days))
                Button(title) { change(title) { try $0.setInterval(days, of: people) } }
            }
        }.modifier(BarMenu())
    }

    private var groups: some View {
        let all = model.graph.groups, shared = all.filter { !people.isDisjoint(with: model.graph.members(ofGroup: $0)) }
        let missing = all.filter { !people.isSubset(of: model.graph.members(ofGroup: $0)) }
        return Menu("Group") {
            Section("Add to") {
                ForEach(missing, id: \.self) { group in
                    let title = PeopleGraph.title(ofGroup: group)
                    Button(title) { change("Added to \(title)") { try $0.setMembers(people, of: group, to: true) } }
                }
                Button("New group…", systemImage: "plus") { isAddingGroup = true }
            }
            if !shared.isEmpty {
                Section("Remove from") {
                    ForEach(shared, id: \.self) { group in
                        let title = PeopleGraph.title(ofGroup: group)
                        Button(title) { change("Removed from \(title)") { try $0.setMembers(people, of: group, to: false) } }
                    }
                }
            }
        }.modifier(BarMenu())
    }

    private var count: String { people.count == 1 ? "1 person" : "\(people.count) people" }

    /// The first few. A search or a filter may hide some of them.
    private var names: String {
        let all = people.compactMap { model.graph.person($0)?.name }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return (all.count > 6 ? all.prefix(5) + ["\(all.count - 5) more"] : all[...]).formatted(.list(type: .and))
    }

    private func change(_ title: String, _ action: (PeopleStore) throws -> PeopleChange) {
        model.perform {
            done = Done(text: "\(title): \(count)", change: try action(model.store))
            clear()
        }
    }
}

/// A menu that looks like the button beside it. It opens upwards, and would
/// have its last choice on top.
private struct BarMenu: ViewModifier {
    func body(content: Content) -> some View { content.menuStyle(.button).buttonStyle(.pill(.quiet)).menuIndicator(.hidden).menuOrder(.fixed) }
}
