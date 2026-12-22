import PeopleKit
import SwiftUI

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
struct SearchResultList: View {
    let query: String
    let results: SearchResults
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        let count = results.people.count + results.notes.count + results.messages.count
        Text(count == 0 ? "No results" : "\(count) result\(count == 1 ? "" : "s")").font(.system(size: 15)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 14)
        if !results.people.isEmpty {
            SectionTitle("People")
            Card {
                ForEach(results.people.prefix(8)) { person in
                    Button { navigator.open(.subject(person.id)) } label: {
                        HStack(spacing: 12) {
                            Avatar(person, size: 36)
                            TwoLines(title: person.name, detail: model.phrases.lastContacted(person.lastContact))
                            Spacer(minLength: 0)
                        }.padding(.horizontal, 14).padding(.vertical, 8).contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
        }
        section("Notes", results.notes)
        section("Messages", results.messages)
    }

    @ViewBuilder private func section(_ title: String, _ hits: [SearchResults.Message]) -> some View {
        if !hits.isEmpty {
            SectionTitle(title)
            LazyVStack(spacing: 0) {
                ForEach(hits) { hit in
                    if hit.id != hits.first?.id { Theme.line.frame(height: 1) }
                    if let person = hit.person { Button { navigator.open(.subject(person)) } label: { row(hit) }.buttonStyle(.plain) } else { row(hit) }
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
            Text(marked(excerpt(hit.text), query)).foregroundStyle(Theme.ink).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 16).padding(.vertical, 11).contentShape(.rect)
    }

    /// Long messages start a little before the first match.
    private func excerpt(_ text: String) -> String {
        guard let word = query.split(separator: " ").first,
              let match = text.range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive]),
              text.distance(from: text.startIndex, to: match.lowerBound) > 80 else { return text }
        return "…" + text[text.index(match.lowerBound, offsetBy: -40)...]
    }
}

/// The text with the words of a search marked.
func marked(_ text: String, _ query: String) -> AttributedString {
    var result = AttributedString(text)
    for word in query.split(separator: " ") {
        var start = result.startIndex
        while let range = result[start...].range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive]) {
            result[range].backgroundColor = Theme.yellow.opacity(0.55)
            start = range.upperBound
        }
    }
    return result
}

extension Phrases {
    /// "Last contacted 3 weeks ago"
    func lastContacted(_ last: LastContact?) -> String { last.map { "Last contacted \(ago($0.date).lowercased())" } ?? "No contact yet" }
}
