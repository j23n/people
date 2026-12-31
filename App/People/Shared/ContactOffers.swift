import PeopleKit
import SwiftUI

/// Something that was added to a person or changed, and whether it goes to
/// Contacts too.
struct AnsweredCard: View {
    let decision: AppModel.Decision
    @Environment(AppModel.self) private var model

    var body: some View {
        if let addition = decision.addition, let person = model.graph.person(addition.person), let step = decision.contact {
            if step.isSettled { settled(person, step, takesOut: addition.details.onlyTakesOut) } else { ContactOffer(decision: decision, addition: addition, person: person) }
        }
    }

    private func settled(_ person: Person, _ step: AppModel.ContactStep, takesOut: Bool) -> some View {
        let detail = if case .saved = step { takesOut ? "Taken out of Contacts" : "Saved to Contacts" } else { takesOut ? "Still in Contacts" : "Only in this app" }
        return HStack(spacing: 12) {
            Avatar(person)
            TwoLines(title: person.name, detail: detail)
            Spacer(minLength: 0)
            Button("Undo") { model.undo(decision) }.buttonStyle(.pill(.quiet))
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .onCard()
    }
}

/// Asks whether something that was just added or changed goes to Contacts too.
private struct ContactOffer: View {
    let decision: AppModel.Decision
    let addition: AppModel.Addition
    let person: Person
    @Environment(AppModel.self) private var model

    var body: some View {
        let hue = Theme.hue(person.id)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                // The photo that Contacts would get, which may not be the one shown elsewhere.
                Avatar(initials: person.initials, hue: hue, photo: addition.details.photo ?? person.photo)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).fontWeight(.semibold)
                    Text(model.phrases.details(addition.details, isPlain: true)).font(.system(size: Theme.small))
                }
                Spacer(minLength: 0)
                if decision.undo != nil { Button("Undo") { model.undo(decision) }.buttonStyle(.plain).fontWeight(.semibold).frame(minHeight: Theme.fit(44, iPad: 38, mac: 28)) }
            }
            switch decision.contact {
            case let .offered(change): offer(change, hue)
            case .saving: waiting("Saving to Contacts…")
            case .looking: waiting("Looking in Contacts…")
            default: EmptyView()
            }
        }
        .colourCard(hue, padding: Theme.fit(16, iPad: 14, mac: 12))
    }

    private func waiting(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
        }
    }

    @ViewBuilder private func offer(_ change: ContactChange?, _ hue: Hue) -> some View {
        if let change, case let .unclear(contacts) = change.target {
            title("Which contact?")
            ForEach(contacts) { contact in
                Button { model.saveToContacts(decision, contact: contact.id) } label: { box("person.text.rectangle", contact.name, model.phrases.summary(contact), hue) }.buttonStyle(.plain)
            }
            if change.details.reachesSomeone {
                Button { model.saveToContacts(decision, asNew: true) } label: { box("plus", "New contact", model.phrases.details(change.details, isPlain: true), hue) }.buttonStyle(.plain)
            }
            Button("Not now") { model.keepOnlyHere(decision) }.buttonStyle(.pill(.raised(hue), fills: true))
        } else {
            let details = change?.details ?? addition.details, edits = details.edits, takesOut = details.onlyTakesOut
            title(takesOut ? "Also take it out of Contacts?" : edits.isEmpty ? "Also save to Contacts?" : "Also change it in Contacts?")
            if let change {
                switch change.target {
                case let .existing(contact):
                    box("person.text.rectangle", "\(Matching.isSame(contact.name, person.name) ? person.firstName : contact.name)’s contact", edits.isEmpty ? "Adds \(what(change.details))" : model.phrases.details(change.details), hue)
                default: box("person.text.rectangle", "New contact", "\(person.name), \(model.phrases.details(change.details, isPlain: true))", hue)
                }
            }
            HStack(spacing: 8) {
                Button(takesOut ? "Take out" : edits.isEmpty ? "Save" : "Change") { model.saveToContacts(decision) }.buttonStyle(.pill(.filled(hue), fills: true))
                Button(takesOut ? "Keep" : "Not now") { model.keepOnlyHere(decision) }.buttonStyle(.pill(.raised(hue), fills: true))
            }
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.system(size: Theme.fit(19, iPad: 17, mac: 15), weight: .bold)) }

    private func box(_ symbol: String, _ title: String, _ detail: String, _ hue: Hue) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.system(size: Theme.small)).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.fit(12, iPad: 10, mac: 9)).background(Theme.raised, in: .rect(cornerRadius: Theme.innerRadius)).contentShape(.rect)
    }

    private func what(_ details: ContactDetails) -> String {
        if details.birthday == nil, details.deathday == nil, details.address == nil, details.photo == nil, details.identities.count == 1 {
            return switch details.identities[0].kind { case .email: "this email"; case .linkedin: "this LinkedIn profile"; default: "this number" }
        }
        let text = model.phrases.details(details)
        return text.hasPrefix("LinkedIn") ? text : text.prefix(1).lowercased() + text.dropFirst()
    }
}

/// Asks about what an account left on someone's contact, after it was unlinked.
struct LeftoverCard: View {
    let person: Person
    let leftover: ContactLeftover
    @Environment(AppModel.self) private var model

    var body: some View {
        let hue = Theme.hue(person.id)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Also take it out of Contacts?").font(.system(size: Theme.fit(19, iPad: 17, mac: 15), weight: .bold))
                Text("\(model.phrases.details(leftover.details)) on \(person.firstName)’s contact").font(.system(size: Theme.small))
            }
            HStack(spacing: 8) {
                Button("Take out") { Task { await model.remove(leftover) } }.buttonStyle(.pill(.filled(hue), fills: true))
                Button("Keep") { model.perform { try model.store.keepLeftover(leftover) } }.buttonStyle(.pill(.raised(hue), fills: true))
            }.disabled(model.contacts.isSaving)
        }
        .colourCard(hue, padding: Theme.fit(16, iPad: 14, mac: 12))
    }
}

/// Takes the place of "Someone new" when nobody has the name.
struct NewContactBox: View {
    let name: String
    let identity: Identity
    let answer: (AppModel.ContactAnswer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "person.text.rectangle").font(.system(size: 17, weight: .medium)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Save as a new contact?").fontWeight(.semibold)
                    Text("\(name), \(identity.formatted)").font(.system(size: Theme.small))
                }
            }
            HStack(spacing: 8) {
                Button("Save to Contacts") { answer(.save) }.buttonStyle(.pill(.filled(.plum), fills: true))
                Button("Only here") { answer(.onlyHere) }.buttonStyle(.pill(.raised(.plum), fills: true))
            }
        }
        .foregroundStyle(Hue.plum.ink).padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Hue.plum.tint, in: .rect(cornerRadius: Theme.innerRadius))
    }
}
