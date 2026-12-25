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
        .padding(.horizontal, 16).padding(.vertical, Theme.fit(16, iPad: 14, mac: 12))
        .onCard()
    }

    private func title(_ text: String) -> some View { Text(text).font(.system(size: Theme.fit(19, iPad: 17, mac: 15), weight: .bold)).foregroundStyle(Theme.ink) }
    private func explain(_ text: String) -> some View { Text(text).font(.system(size: Theme.text)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }

    private func name(_ identity: Identity) -> String { model.graph.name(of: identity) }
    /// Keeps a phone number on one line.
    private func unbroken(_ identity: Identity) -> String {
        let name = name(identity)
        return identity.kind == .phone ? name.replacingOccurrences(of: " ", with: "\u{A0}").replacingOccurrences(of: "-", with: "\u{2011}") : name
    }
    private func noun(_ identity: Identity) -> String {
        switch identity.kind { case .email: "address"; case .signal: "Signal account"; case .linkedin: "LinkedIn profile"; default: "number" }
    }

    @ViewBuilder private func identityCard(_ identity: Identity, _ choices: [ReviewItem.Choice]) -> some View {
        title("Whose \(noun(identity)) is \(unbroken(identity))?")
        explain("Linked to a different person on each device")
        ForEach(choices, id: \.self) { choice in
            Button {
                model.decide(item, "\(name(identity)) is \(choice.person.name)") { try model.store.link(identity, to: choice.person.id) }
            } label: {
                HStack(spacing: 12) {
                    Avatar(choice.person, size: Theme.fit(40, iPad: 34, mac: 28))
                    TwoLines(title: choice.person.name, detail: "On \(model.deviceName(choice.device)), \(model.phrases.moment(choice.changedAt))")
                    Spacer(minLength: 0)
                }
                .padding(Theme.fit(12, iPad: 10, mac: 9)).background(Theme.quiet, in: .rect(cornerRadius: Theme.innerRadius)).contentShape(.rect)
            }.buttonStyle(.plain)
        }
        Button("Neither") { model.decide(item, "\(name(identity)) belongs to neither") { try model.store.link(identity, to: nil) } }
            .buttonStyle(.plain).fontWeight(.semibold).underline().foregroundStyle(Theme.ink).frame(maxWidth: .infinity).padding(.vertical, 8)
    }

    @ViewBuilder private func deletionCard(_ id: EntityID, _ heading: String, _ preview: String, _ dispute: DeletionDispute, _ person: EntityID?) -> some View {
        title(heading)
        explain("Deleted on \(model.deviceName(dispute.deletedOn)), edited on \(model.deviceName(dispute.editedOn))")
        Text(preview).font(.system(size: Theme.fit(16, iPad: 15, mac: 13), weight: .medium)).foregroundStyle((person.map { Theme.hue($0) } ?? .grey).ink)
            .frame(maxWidth: .infinity, alignment: .leading).padding(Theme.fit(14, iPad: 11, mac: 10))
            .background((person.map { Theme.hue($0) } ?? .grey).tint, in: .rect(cornerRadius: Theme.innerRadius))
        HStack(spacing: 8) {
            Button("Keep it") { model.decide(item, "Kept “\(preview)”") { try model.store.keep(id) } }.buttonStyle(.pill(.primary, fills: true))
            Button("Delete it") {
                let record = try? model.store.entities.record(id)
                model.decide(item, "Deleted “\(preview)”") { try model.store.delete(id) } undo: { if let record { try model.store.restore(record) } }
            }.buttonStyle(.pill(.quiet, fills: true))
        }
    }

    @ViewBuilder private func samePersonCard(_ first: Person, _ second: Person) -> some View {
        HStack(alignment: .top, spacing: 12) {
            summary(first)
            summary(second)
        }
        HStack(spacing: 8) {
            Button("Same person") {
                model.decide(item, "\(first.name) is one person") { try model.store.merge(second.id, into: first.id) } undo: { try model.store.separate(second.id) }
            }.buttonStyle(.pill(.primary, fills: true))
            Button("Different") {
                model.decide(item, "\(first.name) is two people") { try model.store.markDistinct(first.id, second.id) } undo: { try model.store.unmarkDistinct(first.id, second.id) }
            }.buttonStyle(.pill(.quiet, fills: true))
        }
    }

    private func summary(_ person: Person) -> some View {
        let last = model.people.first { $0.id == .person(person.id) }?.lastContact
        let facts = person.identities.prefix(3).map(name) + [person.organisation, last.map { model.phrases.lastContacted($0) }].compactMap { $0 }
        return VStack(alignment: .leading, spacing: Theme.fit(6, iPad: 4, mac: 3)) {
            Avatar(person, size: Theme.fit(40, iPad: 34, mac: 28))
            Text(person.name).fontWeight(.semibold).foregroundStyle(Theme.ink)
            ForEach(facts, id: \.self) { Text($0).font(.system(size: Theme.small)).foregroundStyle(Theme.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(Theme.fit(12, iPad: 10, mac: 9)).background(Theme.quiet, in: .rect(cornerRadius: Theme.innerRadius))
    }

    @ViewBuilder private func knownNameCard(_ identity: Identity, _ name: String, _ person: Person) -> some View {
        title([.signal, .linkedin].contains(identity.kind) ? "Is this \(person.name)?" : "Does \(unbroken(identity)) belong to \(person.name)?")
        explain(identity.kind == .email ? "Called \(name) in a calendar invitation" : "Called \(name) on \(identity.kind == .linkedin ? "LinkedIn" : "Signal")")
        // Two faces tell more than two names.
        if let photo = model.graph.photo(of: identity) {
            HStack(spacing: 8) {
                Avatar(initials: "", hue: .grey, size: 56, photo: photo)
                Avatar(person, size: 56)
            }
        }
        // The same name can be someone else, and the profile usually tells.
        if identity.kind == .linkedin, let url = Reaching.linkedInURL(identity) {
            Link("Open profile", destination: url).fontWeight(.semibold).foregroundStyle(Theme.accent)
        }
        HStack(spacing: 8) {
            Button("Yes") { model.link(identity, to: person, answering: item) }.buttonStyle(.pill(.primary, fills: true))
            Button("No") {
                model.decide(item, "\(self.name(identity)) isn’t \(person.name)", about: identity) { try model.store.dismissName(identity) } undo: { try model.store.undismissName(identity) }
            }.buttonStyle(.pill(.quiet, fills: true))
        }
    }
}

extension Identity {
    /// What of this makes a new contact.
    var contactDetails: ContactDetails { ContactDetails(identities: [.phone, .email].contains(kind) ? [self] : []) }
    /// What of this can be added to a contact.
    func contactDetails(in graph: PeopleGraph) -> ContactDetails {
        ContactDetails(identities: [.phone, .email, .linkedin].contains(kind) ? [self] : [], photo: graph.photo(of: self))
    }
}

/// The answers given since the app opened, apart from those about Contacts.
struct DecisionList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let decisions = model.standing.filter { $0.contact == nil }
        if !decisions.isEmpty {
            SectionTitle("Recent")
            Card {
                ForEach(decisions) { decision in
                    HStack {
                        Text(decision.text).font(.system(size: Theme.text)).foregroundStyle(Theme.ink)
                        Spacer()
                        Button("Undo") { model.undo(decision) }.buttonStyle(.pill(.quiet))
                    }.padding(.horizontal, 16).padding(.vertical, Theme.row(8))
                }
            }
        }
    }
}

/// Two devices that say different things.
struct ConflictsPage: View {
    let back: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton("Sync", action: back)
                PageTitle(title: "Conflicts")
                if model.conflicts.isEmpty { Text("You’re all done!").foregroundStyle(Theme.muted).padding(4) }
                ForEach(model.conflicts) { ReviewCard(item: $0) }
                DecisionList()
            }
            .frame(maxWidth: 640)
            .backPagePadding()
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
    }
}

/// Events without people, people without a name, and people who may be the same.
struct ReviewPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageTitle(title: model.toReview == 0 ? "To review" : "\(model.toReview) to review")
                if model.toReview == 0, answered.isEmpty, entries.isEmpty { Text("You’re all done!").foregroundStyle(Theme.muted).padding(4).padding(.top, 10) }
                if !model.openEvents.isEmpty { EventQuestions(events: model.openEvents) }
                matches
                unnamed
                DecisionList()
            }
            .frame(maxWidth: Theme.fit(640, iPad: 1000, mac: 1000))
            .padding(.horizontal, Theme.fit(16, iPad: 16, mac: 20)).padding(.top, Theme.fit(0, iPad: 0, mac: 16)).padding(.bottom, Theme.fit(28, iPad: 20, mac: 20))
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
    }

    /// The answers about matches that Contacts may want to know about too.
    private var answered: [AppModel.Decision] { model.standing.filter { $0.contact != nil && $0.item != nil } }

    @ViewBuilder private var matches: some View {
        if !model.matches.isEmpty || !answered.isEmpty {
            SectionTitle("Same person?")
            cards {
                ForEach(answered) { AnsweredCard(decision: $0) }
                ForEach(model.matches) { ReviewCard(item: $0) }
            }
        }
    }

    /// Beside each other where there is room.
    private func cards(@ViewBuilder _ content: () -> some View) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12, alignment: .top)], spacing: 12, content: content)
    }

    /// Someone without a name, or the answer that took their place.
    private enum Entry: Identifiable {
        case open(PersonSummary, Identity)
        case answered(AppModel.Decision, Identity)

        var id: String {
            switch self { case let .open(_, identity), let .answered(_, identity): identity.key }
        }
        var lastContact: Date {
            switch self {
            case let .open(person, _): person.lastContact?.date ?? .distantPast
            case let .answered(decision, _): decision.addition?.lastContact ?? .distantPast
            }
        }
    }

    private var entries: [Entry] {
        let answered = model.standing.compactMap { decision in decision.contact == nil ? nil : decision.addition?.identity.map { Entry.answered(decision, $0) } }
        let done = Set(answered.map(\.id))
        let open = model.unnamed.compactMap { person -> Entry? in
            guard case let .unnamed(identity) = person.id, !done.contains(identity.key) else { return nil }
            return .open(person, identity)
        }
        // They come newest first, and an answer stays where the question was.
        return answered.isEmpty ? open : (open + answered).sorted { $0.lastContact > $1.lastContact }
    }

    @ViewBuilder private var unnamed: some View {
        let entries = entries
        if !entries.isEmpty {
            SectionTitle("Who is this?")
            cards {
                ForEach(entries) { entry in
                    switch entry {
                    case let .open(person, identity): UnnamedCard(person: person, identity: identity)
                    case let .answered(decision, _): AnsweredCard(decision: decision)
                    }
                }
            }
        }
    }
}

private struct UnnamedCard: View {
    let person: PersonSummary
    let identity: Identity
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.fit(12, iPad: 10, mac: 8)) {
            Button { navigator.open(.subject(person.id)) } label: {
                VStack(alignment: .leading, spacing: Theme.fit(12, iPad: 10, mac: 8)) {
                    HStack(spacing: 12) {
                        Avatar(person)
                        TwoLines(title: person.name, detail: model.phrases.lastContacted(person.lastContact))
                        Spacer(minLength: 0)
                    }
                    if let last = person.lastContact {
                        Text(last.headline).foregroundStyle(Theme.ink).lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.fit(14, iPad: 12, mac: 10)).padding(.vertical, Theme.row(10))
                            .background(Theme.quiet, in: .rect(cornerRadius: Theme.innerRadius))
                    }
                }.contentShape(.rect)
            }.buttonStyle(.plain)
            NamingForm(identity: identity)
        }
        .padding(.horizontal, 16).padding(.vertical, Theme.fit(16, iPad: 14, mac: 12))
        .onCard()
    }
}

/// Says whose number or address it is.
private struct NamingForm: View {
    let identity: Identity
    /// Called with the person once the number belongs to one.
    var onLinked: (EntityID) -> Void = { _ in }
    var onIgnored: () -> Void = {}
    @Environment(AppModel.self) private var model

    var body: some View {
        // LinkedIn and invitations have full names.
        let start = [.linkedin, .email].contains(identity.kind) ? model.graph.givenName(of: identity) ?? "" : ""
        if !identity.contactDetails.isEmpty, model.contacts.saving == .ask, model.contacts.permission != .denied {
            PersonField(text: start, pick: link) { add($0) } ignore: { ignore() } nobody: { name in
                NewContactBox(name: name, identity: identity) { add(name, $0) }
            }
        } else {
            PersonField(text: start, pick: link) { add($0) } ignore: { ignore() }
        }
    }

    private var label: String { model.graph.name(of: identity) }

    private func addition(to person: EntityID) -> AppModel.Addition {
        AppModel.Addition(person: person, details: identity.contactDetails(in: model.graph), identity: identity, lastContact: model.unnamed.first { $0.id == .unnamed(identity) }?.lastContact?.date)
    }

    private func add(_ name: String, _ answer: AppModel.ContactAnswer? = nil) {
        let store = model.store, identity = identity
        // Undo needs to know who was added.
        var added: EntityID?
        model.perform { added = try store.addPerson(named: name, identities: [identity]) }
        guard let added else { return }
        model.decide(nil, "\(label) is \(name)", about: identity, adding: addition(to: added), answer: answer) {} undo: {
            try store.link(identity, to: nil)
            try store.delete(added)
        }
        onLinked(added)
    }

    private func link(_ person: EntityID) {
        model.link(identity, "\(label) is \(model.graph.person(person)?.name ?? "")", adding: addition(to: person))
        onLinked(person)
    }

    private func ignore() {
        let store = model.store, identity = identity
        model.decide(nil, "Ignored \(label)", about: identity) { try store.ignore(identity) } undo: { try store.unignore(identity) }
        onIgnored()
    }
}

/// A number or address nobody has named yet.
struct UnnamedPage: View {
    let identity: Identity
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        let last = model.unnamed.first { $0.id == .unnamed(identity) }?.lastContact
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.graph.name(of: identity)).font(.system(size: Theme.fit(30, iPad: 25, mac: 20), weight: .bold)).tracking(-0.3).minimumScaleFactor(0.6).textSelection(.enabled)
                    Text(model.phrases.lastContacted(last)).font(.system(size: Theme.fit(16, iPad: 15, mac: 13), weight: .medium))
                }
                .padding(.horizontal, 20)
                .pageHeader(.grey, width: 640)
                VStack(alignment: .leading, spacing: 0) {
                    SectionTitle("Who is this?")
                    NamingForm(identity: identity) { navigator.replace(with: $0) } onIgnored: { navigator.leave() }
                        .padding(16).onCard()
                    BetweenYou(subject: .unnamed(identity)).padding(.top, 14)
                }.padding(.horizontal, 16).padding(.bottom, 32).frame(maxWidth: 640).frame(maxWidth: .infinity)
            }
        }
        .background(Theme.page)
        .colouredTop()
    }
}
