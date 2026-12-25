import PeopleKit
import SwiftUI

/// SyncKit's page for sync, with what the app adds: what the devices disagree
/// about, which Mac imports, and what was merged.
struct SyncPage: View {
    /// Leads back to Settings on the iPhone and iPad. On the Mac, Sync is in the sidebar.
    var back: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var place = Place.overview
    #if os(macOS)
    @State private var width: CGFloat = 0
    #endif

    private enum Place { case overview, conflicts, settled }

    var body: some View {
        switch place {
        case .overview:
            overview
                #if DEBUG
                .onAppear { if UserDefaults.standard.string(forKey: "sync") == "conflicts" { place = .conflicts } }
                #endif
        case .conflicts: ConflictsPage { place = .overview }
        case .settled: SettledPage { place = .overview }
        }
    }

    @ViewBuilder private var overview: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            PageTitle(title: "Sync").frame(maxWidth: 640).padding(.horizontal, 32).padding(.top, 16).frame(maxWidth: .infinity)
            // The form insets its cards by 20 itself. With this margin they
            // are as wide as the title and the cards on Settings, and the
            // scroll bar stays at the window's edge.
            page.scrollContentBackground(.hidden).contentMargins(.horizontal, max(12, (width - 680) / 2), for: .scrollContent)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Theme.page)
        #else
        // On the system's background, because SyncKit's cards have the
        // system's color.
        NavigationStack {
            page.toolbar {
                if let back { ToolbarItem(placement: .topBarLeading) { Button("Settings", systemImage: "chevron.left", action: back) } }
            }
        }
        #endif
    }

    private var page: some View {
        SyncView(model: model.syncModel) { questions } options: { options }
            // A device may have come or gone.
            .task(id: model.syncModel.isSyncing) { await model.refreshDevices() }
    }

    // MARK: What the app asks

    @ViewBuilder private var questions: some View {
        if model.hadOlderSync, !model.syncModel.isOn {
            Section {
                FormLines(title: "Set up sync again", detail: "This version syncs in a new way. Your people, notes and chats are still on this \(AppModel.device). You’ll get a new recovery code, and the old one stops working.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if !model.conflicts.isEmpty {
            Section { PageRow(title: "\(model.conflicts.count) to review", detail: "Different on your devices") { place = .conflicts } }
        } else if model.decisions.contains(where: { $0.item?.isConflict == true }) {
            Section { PageRow(title: "Nothing to review", detail: "Your last answers can be undone") { place = .conflicts } }
        }
    }

    // MARK: What the app can change

    @ViewBuilder private var options: some View {
        let macs = model.devices.filter(\.isMac)
        if let importer = model.overview.importer, let first = macs.first {
            Section {
                if macs.count > 1 {
                    Picker("Imports history", selection: .init(get: { importer }, set: { model.setImporter($0) })) { ForEach(macs) { Text($0.name).tag($0.id) } }
                } else { LabeledContent("Imports history", value: first.name) }
            } footer: { Text("One Mac reads messages, calls, mail and the calendar for all your devices.") }
        }
        Section { PageRow(title: "Merged this week", detail: "\(model.settled.count) edit\(model.settled.count == 1 ? "" : "s")") { place = .settled } }
    }
}

/// Two lines in the sizes that SyncKit's rows have.
private struct FormLines: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// A row of a form that leads to another page.
private struct PageRow: View {
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                FormLines(title: title, detail: detail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }.contentShape(.rect)
        }.buttonStyle(.plain)
    }
}

extension AppModel {
    /// The state of sync in a few words, for Settings.
    var syncSummary: String {
        if syncDecisions > 0 { return "\(syncDecisions) to review" }
        return syncModel.isOn ? "On" : "Off"
    }
}

private struct SettledPage: View {
    let back: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton("Sync", action: back)
                PageTitle(title: "Merged this week", subtitle: "Edited on two devices at once")
                if model.settled.isEmpty { Text("Nothing this week").foregroundStyle(Theme.muted).padding(4) } else { SettledCard(changes: model.settled) }
            }.frame(maxWidth: AppModel.isMac ? .infinity : 640, alignment: .leading).padding(16).frame(maxWidth: .infinity)
        }.background(Theme.page)
    }
}

private struct SettledCard: View {
    let changes: [SettledChange]
    @Environment(AppModel.self) private var model

    var body: some View {
        Card { ForEach(changes) { change in TwoLines(title: title(change), detail: detail(change)).padding(.horizontal, 16).padding(.vertical, 11) } }
    }

    private func person(_ change: SettledChange) -> Person? {
        if change.entity.kind == .person { return model.graph.person(change.entity) }
        return (try? model.store.entities.record(change.entity)).flatMap { model.graph.person($0[entity: Field.person]) }
    }

    private func title(_ change: SettledChange) -> String {
        let name = person(change)?.firstName ?? "Someone"
        let owner = name.hasSuffix("s") ? "\(name)’" : "\(name)’s"
        return switch (change.entity.kind, change.field) {
        case (.note, _): "\(owner) note"
        case (.reminder, _): "\(owner) reminder"
        case (_, Field.address): "\(owner) home address"
        case (_, Field.organisation): "\(owner) company"
        case (_, Field.jobTitle): "\(owner) job title"
        case (_, Field.name): "\(owner) name"
        case (_, Field.circle), (_, Field.intervalDays): "\(owner) circle"
        case (_, Field.goodToKnow): "What’s good to know about \(name)"
        case (_, Field.birthday): "\(owner) birthday"
        case (_, Field.deathday): "\(owner) death day"
        case (_, Field.howMet): "How you met \(name)"
        default: "\(owner) details"
        }
    }

    private func detail(_ change: SettledChange) -> String {
        let when = model.phrases.ago(change.at).lowercased()
        return change.outcome == .bothKept ? "Both edits kept, \(when)" : "Two versions, \(when)"
    }
}
