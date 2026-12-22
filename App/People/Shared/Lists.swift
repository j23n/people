import PeopleKit
import SwiftUI

enum PeopleFilter: String, CaseIterable, Identifiable {
    case everyone, personal, work, unnamed
    var id: Self { self }

    var title: String {
        switch self {
        case .everyone: "Everyone"
        case .personal: "Personal"
        case .work: "Work"
        case .unnamed: "No name yet"
        }
    }

    func includes(_ person: PersonSummary) -> Bool {
        switch self {
        case .everyone: true
        case .personal: person.isPersonal
        case .work: person.isWork
        case .unnamed: if case .unnamed = person.id { true } else { false }
        }
    }

    func apply(to people: [PersonSummary], query: String = "") -> [PersonSummary] {
        people.filter { includes($0) && (query.isEmpty || $0.name.localizedStandardContains(query)) }
    }
}

struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain).autocorrectionDisabled()
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 12).frame(minHeight: AppModel.isMac ? 34 : 44)
        .background(Theme.muted.opacity(0.14), in: .rect(cornerRadius: 12))
    }
}

extension View {
    /// Searches shortly after typing stops.
    func searchTask(_ query: String, results: Binding<SearchResults>) -> some View { modifier(SearchTask(query: query, results: results)) }
}

private struct SearchTask: ViewModifier {
    let query: String
    @Binding var results: SearchResults
    @Environment(AppModel.self) private var model

    private struct Key: Equatable { var query: String; var revision: Int }

    func body(content: Content) -> some View {
        content.task(id: Key(query: query, revision: model.revision)) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let found = await model.search(query)
            if !Task.isCancelled { results = found }
        }
    }
}

/// People, notes and messages that match, with the match marked.
struct SearchResultList<Link: View>: View {
    let query: String
    let results: SearchResults
    @ViewBuilder let link: (PersonSummary.Subject, AnyView) -> Link
    @Environment(AppModel.self) private var model

    var body: some View {
        let count = results.people.count + results.notes.count + results.messages.count
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            Text(count == 0 ? "Nothing found" : "\(count) result\(count == 1 ? "" : "s")").font(.system(size: 15)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 14)
            if !results.people.isEmpty {
                SectionTitle("People")
                Card {
                    ForEach(results.people.prefix(8)) { person in
                        link(person.id, AnyView(HStack(spacing: 12) {
                            Avatar(person, size: 36)
                            TwoLines(title: person.name, detail: person.lastContact.map { "Last spoke \(model.phrases.ago($0.date).lowercased())" } ?? "No contact yet")
                            Spacer(minLength: 0)
                        }.padding(.horizontal, 14).padding(.vertical, 8).contentShape(.rect)))
                    }
                }
            }
            section("Notes", results.notes)
            section("Chats", results.messages)
        }
    }

    @ViewBuilder private func section(_ title: String, _ hits: [SearchResults.Message]) -> some View {
        if !hits.isEmpty {
            SectionTitle(title)
            LazyVStack(spacing: 0) {
                ForEach(hits) { hit in
                    if hit.id != hits.first?.id { Theme.line.frame(height: 1) }
                    if let person = hit.person { link(person, AnyView(row(hit))) } else { row(hit) }
                }
            }.background(Theme.card).clipShape(.rect(cornerRadius: 18))
        }
    }

    private func row(_ hit: SearchResults.Message) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(hit.name).fontWeight(.semibold).foregroundStyle(Theme.ink)
                Spacer()
                Text(hit.detail).font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            Text(marked(hit.text)).foregroundStyle(Theme.ink).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 16).padding(.vertical, 11).contentShape(.rect)
    }

    private func marked(_ text: String) -> AttributedString {
        var result = AttributedString(excerpt(text))
        for word in query.split(separator: " ") {
            var start = result.startIndex
            while let range = result[start...].range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive]) {
                result[range].backgroundColor = Theme.yellow.opacity(0.55)
                start = range.upperBound
            }
        }
        return result
    }

    /// Long messages start a little before the first match.
    private func excerpt(_ text: String) -> String {
        guard let word = query.split(separator: " ").first,
              let match = text.range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive]),
              text.distance(from: text.startIndex, to: match.lowerBound) > 80 else { return text }
        return "…" + text[text.index(match.lowerBound, offsetBy: -40)...]
    }
}
