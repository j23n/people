import PeopleKit
import SwiftUI

/// Decisions only the person can make, one card each.
struct ReviewCard: View {
    let item: ReviewItem
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch item {
            case let .identity(identity, choices): identityCard(identity, choices)
            case let .deletion(id, title, preview, dispute, person): deletionCard(id, title, preview, dispute, person)
            case let .samePerson(first, second): samePersonCard(first, second)
            case let .knownName(identity, name, person): knownNameCard(identity, name, person)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.card, in: .rect(cornerRadius: 18))
    }

    private func title(_ text: String) -> some View { Text(text).font(.system(size: 19, weight: .bold)).foregroundStyle(Theme.ink) }
    private func explain(_ text: String) -> some View { Text(text).font(.system(size: 15)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private func identityCard(_ identity: Identity, _ choices: [ReviewItem.Choice]) -> some View {
        title("Whose \(identity.kind == .email ? "address" : "number") is \(identity.formatted)?")
        explain("You linked it to a different person on each device.")
        ForEach(choices, id: \.self) { choice in
            Button {
                model.decide(item, "\(identity.formatted) is \(choice.person.name)") { try model.store.link(identity, to: choice.person.id) }
            } label: {
                HStack(spacing: 12) {
                    Avatar(choice.person, size: 40)
                    TwoLines(title: choice.person.name, detail: "On \(model.deviceName(choice.device)), \(model.phrases.moment(choice.changedAt))")
                    Spacer(minLength: 0)
                }
                .padding(12).background(Theme.quiet, in: .rect(cornerRadius: 14)).contentShape(.rect)
            }.buttonStyle(.plain)
        }
        Button("Neither") { model.decide(item, "\(identity.formatted) belongs to neither") { try model.store.link(identity, to: nil) } }
            .buttonStyle(.plain).fontWeight(.semibold).underline().foregroundStyle(Theme.ink).frame(maxWidth: .infinity).padding(.vertical, 8)
    }

    @ViewBuilder private func deletionCard(_ id: EntityID, _ heading: String, _ preview: String, _ dispute: DeletionDispute, _ person: EntityID?) -> some View {
        title(heading)
        explain("You deleted it on \(model.deviceName(dispute.deletedOn)), but edited it on \(model.deviceName(dispute.editedOn)). We put it back until you decide.")
        Text(preview).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.onColour)
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(person.map { Theme.colour($0) } ?? Theme.unnamed, in: .rect(cornerRadius: 14))
        HStack(spacing: 8) {
            Button("Keep it") { model.decide(item, "Kept “\(preview)”") { try model.store.keep(id) } }.buttonStyle(.pill(.primary, fills: true))
            Button("Delete it") {
                model.decide(item, "Deleted “\(preview)”") { try model.store.delete(id) } undo: { try model.store.edit(id) { _ in } }
            }.buttonStyle(.pill(.quiet, fills: true))
        }
    }

    @ViewBuilder private func samePersonCard(_ first: Person, _ second: Person) -> some View {
        title("Is this the same person?")
        explain("The names look alike, but no phone number or email matches. Nothing is joined until you say so, and you can undo it later.")
        HStack(alignment: .top, spacing: 12) {
            summary(first)
            summary(second)
        }
        HStack(spacing: 8) {
            Button("Same person") {
                model.decide(item, "\(first.name) is one person") { try model.store.merge(second.id, into: first.id) } undo: { try model.store.separate(second.id) }
            }.buttonStyle(.pill(.primary, fills: true))
            Button("Different people") {
                model.decide(item, "\(first.name) is two people") { try model.store.markDistinct(first.id, second.id) } undo: { try model.store.unmarkDistinct(first.id, second.id) }
            }.buttonStyle(.pill(.quiet, fills: true))
        }
    }

    private func summary(_ person: Person) -> some View {
        let last = model.people.first { $0.id == .person(person.id) }?.lastContact
        let facts = person.identities.prefix(3).map(\.formatted) + [person.organisation, last.map { "Last spoke \(model.phrases.ago($0.date).lowercased())" }].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 6) {
            Avatar(person, size: 40)
            Text(person.name).fontWeight(.semibold).foregroundStyle(Theme.ink)
            ForEach(facts, id: \.self) { Text($0).font(.system(size: 14)).foregroundStyle(Theme.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Theme.quiet, in: .rect(cornerRadius: 14))
    }

    @ViewBuilder private func knownNameCard(_ identity: Identity, _ name: String, _ person: Person) -> some View {
        title("Does \(identity.formatted) belong to \(person.name)?")
        explain("A calendar invitation calls this address \(name), but it isn’t in your contacts.")
        HStack(spacing: 8) {
            Button("Yes") {
                model.decide(item, "\(identity.formatted) is \(person.name)") { try model.store.link(identity, to: person.id) } undo: { try model.store.link(identity, to: nil) }
            }.buttonStyle(.pill(.primary, fills: true))
            Button("No") {
                model.decide(item, "\(identity.formatted) isn’t \(person.name)") { try model.store.dismissName(identity) } undo: { try model.store.undismissName(identity) }
            }.buttonStyle(.pill(.quiet, fills: true))
        }
    }
}

/// The answers given since the app opened.
struct DecisionList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.decisions.isEmpty {
            SectionTitle("Your answers")
            Card {
                ForEach(model.decisions) { decision in
                    HStack {
                        Text(decision.text).font(.system(size: 15)).foregroundStyle(Theme.ink)
                        Spacer()
                        Button("Undo") { model.undo(decision) }.buttonStyle(.pill(.quiet))
                    }.padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
        }
    }
}

/// A number or address nobody has named yet.
struct UnnamedPage: View {
    let identity: Identity
    /// Called with the person once the number belongs to one.
    var onLinked: (EntityID) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @State private var timeline: [TimelineEntry] = []
    @State private var name = ""
    @State private var isNaming = false
    @State private var isPicking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(identity.formatted).font(.system(size: 30, weight: .bold)).tracking(-0.8).minimumScaleFactor(0.6).textSelection(.enabled)
                    HStack(spacing: 8) {
                        Button("New person") { isNaming = true }.buttonStyle(.pill(.primary, fills: true))
                        Button("Someone I know") { isPicking = true }.buttonStyle(.pill(.plain, fills: true))
                    }
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 20).padding(.bottom, 18).padding(.top, AppModel.isMac ? 28 : 108)
                .background(Theme.unnamed)
                VStack(spacing: 0) {
                    SectionTitle("Between you")
                    TimelineCard(entries: timeline, sheet: .constant(nil))
                }.padding(.horizontal, 16).padding(.bottom, 32)
            }
        }
        .background(Theme.page)
        .ignoresSafeArea(edges: AppModel.isMac ? [] : .top)
        .task(id: model.revision) { timeline = await model.timeline(.unnamed(identity)) }
        .alert("Who is this?", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Save") {
                model.perform { onLinked(try model.store.addPerson(named: name, identities: [identity])) }
            }.disabled(name.isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: { Text("This names the number in this app. It isn’t added to Apple Contacts.") }
        .sheet(isPresented: $isPicking) {
            PersonPicker(title: "Whose is it?") { person in
                model.perform { try model.store.link(identity, to: person) }
                onLinked(person)
            }
        }
    }
}
