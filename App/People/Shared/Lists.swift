import PeopleKit
import SwiftUI

struct SearchField: View {
    let prompt: String
    @Binding var text: String
    @Environment(\.isInColumn) private var isInColumn

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Theme.muted)).textFieldStyle(.plain).autocorrectionDisabled()
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, Theme.fit(14, iPad: 12, mac: 10)).frame(minHeight: Theme.fit(44, iPad: 38, mac: 28))
        .background(isInColumn ? Theme.quiet : Theme.card, in: .capsule)
    }
}

extension View {
    /// Finds people with every letter, and notes, events and messages shortly
    /// after typing stops. The results are nil until the first ones are in.
    func searchTask(_ query: String, results: Binding<SearchResults?>) -> some View { modifier(SearchTask(query: query, results: results)) }
}

private struct SearchTask: ViewModifier {
    let query: String
    @Binding var results: SearchResults?
    @Environment(AppModel.self) private var model

    /// What the results are for.
    @State private var searched = ""

    private struct Key: Equatable { var query: String; var revision: Int }

    func body(content: Content) -> some View {
        content.task(id: Key(query: query, revision: model.revision)) {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return results = nil }
            let people = await model.searchPeople(text)
            guard !Task.isCancelled else { return }
            // After a change to the data, the rest stays until it's found again.
            var found = text == searched ? results ?? .unfinished : .unfinished
            found.people = people
            (results, searched) = (found, text)
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            found = await model.searchContents(text)
            found.people = people
            if !Task.isCancelled { results = found }
        }
    }
}

private extension SearchResults {
    static var unfinished: SearchResults {
        var results = SearchResults()
        results.isComplete = false
        return results
    }
}

extension View {
    /// Keeps a part of this scroll view in sight, such as the field that
    /// someone types in. The keyboard and what appears below the field would
    /// hide it. Nil leaves the scrolling alone, and so does a part that fits.
    func keepsInSight(_ part: String?, anchor: UnitPoint? = nil) -> some View { modifier(KeepsInSight(part: part, anchor: anchor)) }
}

private struct KeepsInSight: ViewModifier {
    let part: String?
    let anchor: UnitPoint?

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onChange(of: part) { scroll(proxy) }
                .onScrollGeometryChange(for: CGSize.self) { CGSize(width: $0.visibleRect.height.rounded(), height: $0.contentSize.height.rounded()) } action: { _, _ in scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        if let part { withAnimation { proxy.scrollTo(part, anchor: anchor) } }
    }
}

/// People first, and then the notes, events and messages that match, with the
/// match marked.
struct SearchResultList: View {
    let query: String
    let results: SearchResults
    var style = PersonRow.Style.twoLines
    @Environment(Navigator.self) private var navigator

    var body: some View {
        let count = results.people.count + results.notes.count + results.events.count + results.messages.count
        Text(!results.isComplete ? "Searching…" : count == 0 ? "No results" : "\(count) result\(count == 1 ? "" : "s")").font(.system(size: Theme.text)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, Theme.fit(14, iPad: 10, mac: 10))
        if !results.people.isEmpty {
            SectionTitle("People")
            Card {
                ForEach(results.people.prefix(8)) { person in
                    PersonRow(person: person, style: style) { navigator.open(.subject(person.id)) }
                }
            }
        }
        section("Notes", results.notes)
        section("Events", results.events) { navigator.event = OpenedEvent(id: $0.id) }
        section("Messages", results.messages)
    }

    @ViewBuilder private func section(_ title: String, _ hits: [SearchResults.Message], open: ((SearchResults.Message) -> Void)? = nil) -> some View {
        if !hits.isEmpty {
            SectionTitle(title)
            LazyVStack(spacing: 0) {
                ForEach(hits) { hit in
                    if let open { Button { open(hit) } label: { row(hit) }.buttonStyle(.plain) }
                    else if let person = hit.person { Button { navigator.open(.subject(person)) } label: { row(hit) }.buttonStyle(.plain) } else { row(hit) }
                }
            }.padding(.vertical, Theme.fit(6, iPad: 5, mac: 4)).onCard(hasShadow: false)
        }
    }

    private func row(_ hit: SearchResults.Message) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(marked(hit.name, query)).fontWeight(.semibold).foregroundStyle(Theme.ink)
                Spacer()
                Text(hit.detail).font(.system(size: Theme.small)).foregroundStyle(Theme.muted)
            }
            if !hit.text.isEmpty { Text(marked(excerpt(hit.text), query)).foregroundStyle(Theme.ink).lineLimit(Theme.fit(3, iPad: 2, mac: 2)).frame(maxWidth: .infinity, alignment: .leading) }
        }.padding(.horizontal, 16).padding(.vertical, Theme.row(11)).contentShape(.rect)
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
            result[range].backgroundColor = Hue.yellow.mid
            start = range.upperBound
        }
    }
    return result
}

extension Phrases {
    /// "Last contacted 3 weeks ago"
    func lastContacted(_ last: LastContact?) -> String { last.map { "Last contacted \(ago($0.date).lowercased())" } ?? "No contact yet" }
}
