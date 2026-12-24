import PeopleKit
import SwiftUI

/// A name field that finds people as you type and offers to add someone new.
/// `ignore` puts a button for that beside the field.
struct PersonField<Nobody: View>: View {
    let prompt: String
    let excluding: Set<EntityID>
    /// Called with someone who is already known.
    let pick: (EntityID) -> Void
    /// Called with the name of someone new.
    let add: (String) -> Void
    let ignore: (() -> Void)?
    /// Shown instead of "Someone new" when nobody matches the name.
    let nobody: ((String) -> Nobody)?
    @Environment(AppModel.self) private var model
    @State private var text: String

    /// `text` is what the field starts with.
    init(prompt: String = "Search or add a name", text: String = "", excluding: Set<EntityID> = [], pick: @escaping (EntityID) -> Void, add: @escaping (String) -> Void,
         ignore: (() -> Void)? = nil, @ViewBuilder nobody: @escaping (String) -> Nobody) {
        (self.prompt, self.excluding, self.pick, self.add, self.ignore, self.nobody) = (prompt, excluding, pick, add, ignore, nobody)
        _text = State(initialValue: text)
    }

    private static var most: Int { 4 }
    private static var circle: CGFloat { Theme.fit(36, iPad: 32, mac: 26) }
    private var name: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let name = name, matches = model.graph.people(named: name, excluding: excluding, limit: Self.most)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                field(name, hasMatches: !matches.isEmpty)
                if let ignore { Button("Ignore", action: ignore).buttonStyle(.pill(.quiet)).fixedSize() }
            }
            if !name.isEmpty {
                if matches.isEmpty, let nobody { nobody(name) } else {
                    VStack(spacing: 0) {
                        ForEach(matches) { person in
                            Button { pick(person.id) } label: { row(person) }.buttonStyle(.plain)
                        }
                        Button { add(name) } label: { newRow(name) }.buttonStyle(.plain)
                    }
                    .padding(.vertical, 4).background(Theme.quiet, in: .rect(cornerRadius: Theme.innerRadius))
                }
            }
        }
    }

    private func field(_ name: String, hasMatches: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Theme.muted)).textFieldStyle(.plain).foregroundStyle(Theme.ink).autocorrectionDisabled()
                .onSubmit { if !hasMatches, !name.isEmpty, nobody == nil { add(name) } }
                #if os(iOS)
                .textInputAutocapitalization(.words)
                #endif
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, Theme.fit(14, iPad: 12, mac: 10)).frame(minHeight: Theme.fit(44, iPad: 38, mac: 28))
        .overlay { Capsule().strokeBorder(Theme.muted, lineWidth: 1) }
    }

    private func row(_ person: Person) -> some View {
        HStack(spacing: 12) {
            Avatar(person, size: Self.circle)
            TwoLines(title: person.name, detail: detail(person))
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).padding(.vertical, Theme.row(8)).contentShape(.rect)
    }

    private func newRow(_ name: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "plus").fontWeight(.semibold).foregroundStyle(Hue.plum.ink).frame(width: Self.circle, height: Self.circle).background(Hue.plum.tint, in: .circle).accessibilityHidden(true)
            TwoLines(title: "Someone new", detail: "Add \(name)")
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).padding(.vertical, Theme.row(8)).contentShape(.rect)
    }

    /// Tells two people with the same name apart.
    private func detail(_ person: Person) -> String {
        person.organisation ?? person.identities.first { [.phone, .email].contains($0.kind) }?.formatted
            ?? model.phrases.lastContacted(model.people.first { $0.id == .person(person.id) }?.lastContact)
    }
}

extension PersonField where Nobody == EmptyView {
    init(prompt: String = "Search or add a name", text: String = "", excluding: Set<EntityID> = [], pick: @escaping (EntityID) -> Void, add: @escaping (String) -> Void,
         ignore: (() -> Void)? = nil) {
        (self.prompt, self.excluding, self.pick, self.add, self.ignore, nobody) = (prompt, excluding, pick, add, ignore, nil)
        _text = State(initialValue: text)
    }
}
