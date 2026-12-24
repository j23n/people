import PeopleKit
import SwiftUI

/// Buttons in a row of which one is on.
struct Chips<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    /// Left and right of each title.
    var padding: CGFloat = PillStyle.normalPadding

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(options, id: \.0) { value, title in
                    Button(title) { selection = value }.buttonStyle(.pill(selection == value ? .primary : .plain, padding: padding))
                        .accessibilityAddTraits(selection == value ? .isSelected : [])
                }
            }
        }
        // Hidden ones still show for people who always see scroll bars.
        .scrollIndicators(.never)
        // On the iPhone, a long row goes on to the edge of the screen. On the
        // others there can be a button beside it.
        .scrollClipDisabled(!Theme.isDense)
    }
}

/// Puts views next to each other, on as many lines as they need.
nonisolated struct Flow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(of: subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(of: subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(of subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { (x, y, height) = (0, y + height + spacing, 0) }
            defer { (x, height) = (x + size.width + spacing, max(height, size.height)) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

/// The main action of a page on the iPhone.
struct RoundButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    init(_ title: String, symbol: String, action: @escaping () -> Void) { (self.title, self.symbol, self.action) = (title, symbol, action) }

    /// On the Mac as high as the search field beside it.
    static let size: CGFloat = Theme.fit(46, iPad: 38, mac: 28)

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: Theme.fit(19, iPad: 17, mac: 13), weight: .semibold)).foregroundStyle(Hue.plum.ink)
                .frame(width: Self.size, height: Self.size).background(Hue.plum.tint, in: .circle).contentShape(.circle)
        }.buttonStyle(.plain).accessibilityLabel(title)
    }
}

/// Creates a group, or changes the name and people of one.
struct GroupEditor: View {
    let group: String?
    /// Someone who is in a new group from the start.
    var firstMember: EntityID?
    /// Called with the group's name, or nil once it is deleted.
    var onDone: (String?) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var members: Set<EntityID> = []
    @State private var query = ""
    @State private var confirmsDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(group == nil ? "New group" : "Edit group").font(.system(size: 26, weight: .bold)).tracking(-0.2).accessibilityAddTraits(.isHeader)
                Spacer()
                if group != nil { Button("Delete") { confirmsDeletion = true }.buttonStyle(.pill(.danger)) }
            }
            TextField("Name", text: $title, prompt: Text("Name").foregroundStyle(Theme.muted)).textFieldStyle(.plain).padding(14).background(Theme.card, in: .rect(cornerRadius: 16))
            SearchField(prompt: "Search people", text: $query)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(people) { person in
                        row(person)
                    }
                }.padding(.vertical, 6).onCard(hasShadow: false)
            }
            HStack(spacing: 8) {
                Button("Cancel") { dismiss() }.buttonStyle(.pill(.plain, fills: true)).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.pill(fills: true)).keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || members.isEmpty)
            }
        }
        .padding(20)
        .foregroundStyle(Theme.ink)
        .background(Theme.page)
        #if os(macOS)
        .frame(width: 440, height: 620)
        #endif
        .onAppear {
            guard let group else { members = Set([firstMember].compactMap { $0 }); return }
            (title, members) = (PeopleGraph.title(ofGroup: group), model.graph.members(ofGroup: group))
        }
        .confirmationDialog("Delete “\(title)”?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Delete group", role: .destructive) {
                model.perform { try model.store.setGroup(group, title: title, members: []) }
                onDone(nil)
                dismiss()
            }
        } message: { Text("The people in it stay.") }
    }

    private var people: [PersonSummary] { model.people.filter { query.isEmpty || $0.name.localizedStandardContains(query) } }

    @ViewBuilder private func row(_ summary: PersonSummary) -> some View {
        if case let .person(id) = summary.id {
            let isMember = members.contains(id)
            Button { members.formSymmetricDifference([id]) } label: {
                HStack(spacing: 12) {
                    Avatar(summary, size: 34)
                    Text(summary.name).fontWeight(.medium).lineLimit(1)
                    Spacer()
                    Image(systemName: isMember ? "checkmark.circle.fill" : "circle").font(.system(size: 22)).foregroundStyle(Theme.accent).accessibilityHidden(true)
                }.padding(.horizontal, 14).padding(.vertical, 7).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityAddTraits(isMember ? .isSelected : [])
        }
    }

    private func save() {
        model.perform { onDone(try model.store.setGroup(group, title: title, members: members)) }
        dismiss()
    }
}
