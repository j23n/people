import PeopleKit
import SwiftUI

/// How to reach someone, and the facts about them. It is always in a section.
struct PersonDetails: View {
    let person: Person
    @Environment(AppModel.self) private var model
    @Environment(\.isInColumn) private var isInColumn
    @Environment(\.openURL) private var openURL
    /// What is about to go to someone else.
    @State private var moving: Identity?
    /// The number or address that is about to be replaced.
    @State private var changing: Identity?
    @State private var unlinked: UnlinkedAccount?

    /// What was just taken off this person.
    private struct UnlinkedAccount {
        let title: String
        let detail: String
        let decision: UUID
    }

    var body: some View {
        Card {
            ForEach(person.current + person.identities.filter { person.replaced[$0] != nil }, id: \.self) { account($0) }
            if let unlinked, let decision = model.standing.first(where: { $0.id == unlinked.decision }) {
                HStack(spacing: 12) {
                    TwoLines(title: unlinked.title, detail: unlinked.detail)
                    Spacer(minLength: 0)
                    Button("Undo") { model.undo(decision) }.buttonStyle(.pill(.quiet))
                }.padding(.horizontal, 16).padding(.vertical, Theme.row(8))
            }
            field("Address", Field.address, person.address)
            field("Birthday", Field.birthday, person.birthday.map(model.phrases.date))
            field("Died", Field.deathday, person.deathday.map(model.phrases.date))
            field("How you met", Field.howMet, person.howMet)
            if let album = model.pellicolaPhotos?.album(of: person) {
                FactRow(label: "Photos", value: "\(album.photos.formatted()) in Pellicola", url: album.link)
                    // Says so when Pellicola is gone.
                    .environment(\.openURL, OpenURLAction { model.openPhotos($0, with: openURL); return .handled })
            }
            if let through = model.graph.person(person.metThrough) { FactRow(label: "Met through", value: through.name) }
            ForEach(model.graph.relationships[person.id] ?? []) { relationship in
                if let other = model.graph.person(relationship.other) { FactRow(label: relationship.type.capitalized, value: other.name) }
            }
            ForEach([Field.name, Field.organisation, Field.jobTitle].filter { person.conflicts[$0] != nil }, id: \.self) { conflict(name($0), $0) }
            if person.conflicts[Field.photo] != nil { PhotoConflict(person: person) }
        }
        .sheet(isPresented: .init(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
            PersonPicker(title: "Whose is it?", excluding: person.id) { other in
                if let moving { unlink(moving, movingTo: model.graph.person(other)) }
            }
        }
        .sheet(isPresented: .init(get: { changing != nil }, set: { if !$0 { changing = nil } })) {
            if let changing { IdentityEditor(person: person, old: changing) }
        }
        #if DEBUG
        // For Scripts/screenshots.sh.
        .onAppear {
            if UserDefaults.standard.bool(forKey: "change"), let phone = person.identities(.phone).first { model.replace(phone, with: Identity(.phone, "+12025550117"), of: person) }
        }
        .onAppear { if UserDefaults.standard.bool(forKey: "unlink"), let profile = person.identities(.linkedin).first { unlink(profile) } }
        #endif
    }

    private func account(_ identity: Identity) -> some View {
        let ways = isInColumn && !person.hasDied && person.replaced[identity] == nil ? Reaching.options(for: identity) : []
        // A long address needs the icons' room.
        return ViewThatFits(in: .horizontal) {
            if !ways.isEmpty { account(identity, ways) }
            account(identity, [])
        }
    }

    private func account(_ identity: Identity, _ ways: [Reaching.Option]) -> some View {
        let isOld = person.replaced[identity] != nil
        return HStack(alignment: isInColumn ? .center : .firstTextBaseline, spacing: 0) {
            FactRow(label: isOld ? "Old \(Self.label(identity).lowercased())" : person.labels[identity]?.capitalized ?? Self.label(identity), value: identity.kind == .linkedin ? identity.formatted : model.graph.name(of: identity),
                    url: identity.kind == .linkedin ? Reaching.linkedInURL(identity) : nil, isOneLine: true)
            if !ways.isEmpty { WayIcons(name: person.name, ways: ways).padding(.leading, -16) }
            Menu {
                if isOld {
                    Button("Use again", systemImage: "arrow.uturn.backward") { model.useAgain(identity, of: person) }
                } else if [.phone, .email].contains(identity.kind) {
                    Button("Change…", systemImage: "pencil") { changing = identity }
                }
                Button("Belongs to someone else…", systemImage: "arrow.right") { moving = identity }
                Button("Unlink from \(person.firstName)", systemImage: "minus.circle") { unlink(identity) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    .frame(width: AppModel.isMac ? 28 : ways.isEmpty ? 44 : 36, height: Theme.fit(40, iPad: 34, mac: 24)).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Change \(Self.label(identity))")
            // The row ends with room for it.
            .padding(.leading, !ways.isEmpty ? 0 : AppModel.isMac ? -12 : -16).padding(.trailing, AppModel.isMac ? 8 : 4)
        }
    }

    private func unlink(_ identity: Identity, movingTo other: Person? = nil) {
        // Otherwise a card asks about their contact.
        let contacts = model.contacts.isOff && person.contactIdentities.contains(identity) ? ". Contacts stays as it is." : ""
        let detail = (other.map { "Now with \($0.name)" } ?? "Now under To review, with its messages") + contacts
        guard let decision = model.unlink(identity, from: person, movingTo: other) else { return }
        unlinked = UnlinkedAccount(title: "\(Self.label(identity)) unlinked", detail: detail, decision: decision)
    }

    private static func label(_ identity: Identity) -> String {
        switch identity.kind { case .email: "Email"; case .signal: "Signal"; case .linkedin: "LinkedIn"; default: "Phone" }
    }

    private func name(_ field: String) -> String {
        switch field { case Field.name: "Name"; case Field.organisation: "Company"; default: "Job title" }
    }

    @ViewBuilder private func field(_ label: String, _ key: String, _ value: String?) -> some View {
        if person.conflicts[key] != nil { conflict(label, key) } else if let value { FactRow(label: label, value: value) }
    }

    /// Shows the value in use, and the one another device gave it.
    @ViewBuilder private func conflict(_ label: String, _ key: String) -> some View {
        let hue = Theme.hue(person.id)
        if let versions = person.conflicts[key], let shown = versions.first {
            VStack(spacing: 0) {
                FactRow(label: label, value: text(shown))
                ForEach(versions.dropFirst(), id: \.self) { other in
                    // A column is too narrow for both.
                    let layout = isInColumn ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())
                    layout {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("On \(model.deviceName(other.device))").font(.system(size: Theme.small))
                            Text(text(other)).font(.system(size: Theme.small, weight: .bold))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Button("Use this") { model.perform { try model.store.use(other, for: key, of: person.id) } }.buttonStyle(.pill(isInColumn ? .tinted(hue) : .filled(hue)))
                    }
                    .foregroundStyle(hue.ink)
                    .padding(isInColumn ? 0 : 12)
                    .background(isInColumn ? .clear : hue.tint, in: .rect(cornerRadius: Theme.innerRadius))
                    // In a column, below the value in use.
                    .padding(.leading, isInColumn ? 16 + FactRow.labelWidth : 12).padding(.trailing, isInColumn ? 16 : 12).padding(.bottom, 12)
                }
            }
        }
    }

    private func text(_ version: FieldVersion) -> String { version.value.string ?? version.value.number.map { "\(Int($0))" } ?? "" }
}
