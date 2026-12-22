import PeopleKit
import SwiftUI

/// Whether everything is up to date, which devices have it, and what the
/// devices disagree about.
struct SyncPage: View {
    @Environment(AppModel.self) private var model
    @State private var place = Place.overview

    enum Place: Equatable { case overview, recoveryCode, join, addDevice, device(String), settled, review }

    var body: some View {
        switch place {
        case .overview: overview
        case .recoveryCode: RecoveryCodePage { place = .overview }
            #if os(iOS)
            .safeAreaInset(edge: .top) { BackButton("Sync") { place = .overview }.padding(.horizontal, 20) }
            #endif
        case .join: JoinFlow { place = .overview }
        case .addDevice: AddDevicePage { place = .overview }
        case let .device(id): DevicePage(id: id) { place = .overview }
        case .settled: SettledPage { place = .overview }
        case .review: ReviewPage(conflictsOnly: true) { place = .overview }
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    PageTitle(title: title, subtitle: subtitle)
                    if AppModel.isMac, model.syncStatus.isJoined { Button("Add a device") { place = .addDevice }.buttonStyle(.pill()) }
                }
                if model.syncStatus.isJoined { joined } else { notJoined.frame(maxWidth: 560) }
            }
            .padding(AppModel.isMac ? 32 : 16)
        }
        .background(Theme.page)
        .refreshable { await model.sync() }
        .task { await model.refreshSyncDetails() }
    }

    private var title: String {
        switch model.syncStatus {
        case .on: model.isSyncing && !model.history.isReady ? "Loading chats" : model.waitingEdits > 0 ? "Sending edits" : "Up to date"
        case .offline: "Offline"
        case .problem: "Not syncing"
        case .removed: "This device was removed"
        case .unavailable, .checking, .off, .found: "Sync"
        }
    }

    private var subtitle: String? {
        switch model.syncStatus {
        case .on, .offline: model.lastSynced.map { "Last synced \(model.phrases.moment($0))" + (AppModel.isMac ? ". Encrypted on this Mac, so Apple can’t read it." : "") }
        case let .problem(text): text
        case .checking: "Looking for your other devices…"
        case .unavailable: "This build has no iCloud access, so everything stays on this device."
        case .off, .found: "Off. Everything stays on this \(AppModel.isMac ? "Mac" : "iPhone")."
        case .removed: "Another device removed it. What it had stays here, and nothing new arrives."
        }
    }

    // MARK: Before sync

    @ViewBuilder private var notJoined: some View {
        switch model.syncStatus {
        case .off:
            VStack(alignment: .leading, spacing: 12) {
                Text("Have your people on your iPhone and Mac").font(.system(size: 23, weight: .bold)).tracking(-0.4)
                Text("Everything is encrypted before it leaves this \(AppModel.isMac ? "Mac" : "iPhone"). Apple stores it in your iCloud but can’t read it.")
                Button("Turn on sync") { place = .recoveryCode }.buttonStyle(.pill(.onColour))
            }.colourCard(Theme.sky)
        case .found, .removed:
            VStack(alignment: .leading, spacing: 12) {
                Text(model.syncStatus == .found ? "Your other device already syncs" : "Want it back?").font(.system(size: 23, weight: .bold)).tracking(-0.4)
                Text("Add this \(AppModel.isMac ? "Mac" : "iPhone") with a code from it, or with your recovery code.")
                Button("Add this \(AppModel.isMac ? "Mac" : "iPhone")") { place = .join }.buttonStyle(.pill(.onColour))
            }.colourCard(Theme.sky)
        default: EmptyView()
        }
    }

    // MARK: While syncing

    @ViewBuilder private var joined: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: 24) {
            VStack(spacing: 14) {
                if model.conflicts.isEmpty && model.decisions.isEmpty {
                    Card { Text("Your devices agree about everything.").foregroundStyle(Theme.muted).padding(16) }.padding(.top, 22)
                } else {
                    if !model.conflicts.isEmpty { SectionTitle(needs(model.conflicts.count)) }
                    ForEach(model.conflicts) { ReviewCard(item: $0) }
                    DecisionList()
                }
            }.frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 0) {
                devices
                if !model.settled.isEmpty {
                    SectionTitle("Settled for you")
                    SettledCard(changes: Array(model.settled.prefix(6)))
                }
                recovery.padding(.top, 18)
            }.frame(width: 380)
        }
        #else
        waiting
        if !model.conflicts.isEmpty {
            Button { place = .review } label: {
                HStack(spacing: 14) {
                    Text("\(model.conflicts.count)").font(.system(size: 19, weight: .bold)).frame(width: 44, height: 44).background(.white, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(needs(model.conflicts.count)).font(.system(size: 18, weight: .bold))
                        Text("Your devices disagree about \(model.conflicts.count == 1 ? "it" : "them")").font(.system(size: 15))
                    }
                    Spacer()
                }.colourCard(Theme.orange, padding: 16)
            }.buttonStyle(.plain).padding(.top, 16)
        }
        devices
        Button("Add a device") { place = .addDevice }.buttonStyle(.pill(fills: true)).padding(.top, 10)
        Card {
            Button { place = .settled } label: {
                FactRow(label: "Settled for you this week", value: "\(model.settled.count) edit\(model.settled.count == 1 ? "" : "s")").contentShape(.rect)
            }.buttonStyle(.plain)
            recoveryRow
        }.padding(.top, 20)
        Text("Encrypted before it leaves this iPhone. Apple stores it in your iCloud but can’t read it.").font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 14)
        #endif
    }

    private func needs(_ count: Int) -> String {
        let word = NumberFormatter.localizedString(from: count as NSNumber, number: .spellOut)
        return "\(sentence(word)) thing\(count == 1 ? " needs" : "s need") you"
    }

    @ViewBuilder private var waiting: some View {
        if case .offline = model.syncStatus, model.waitingEdits > 0 {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(model.waitingEdits) edit\(model.waitingEdits == 1 ? " is" : "s are") waiting").font(.system(size: 18, weight: .bold))
                Text("They go out when you are back online. Everything still works here.").font(.system(size: 15))
            }.colourCard(Theme.yellow, padding: 16).padding(.top, 16)
        }
    }

    @ViewBuilder private var devices: some View {
        SectionTitle("Your devices")
        Card {
            ForEach(model.devices) { device in
                Button { place = .device(device.id) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: device.isMac ? "laptopcomputer" : "iphone").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.ink)
                            .frame(width: 40, height: 40).background(Theme.quiet, in: .rect(cornerRadius: 12))
                        TwoLines(title: device.isThisDevice ? "This \(device.isMac ? "Mac" : "iPhone")" : device.name, detail: detail(device))
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 14).padding(.vertical, 12).contentShape(.rect)
                }.buttonStyle(.plain)
            }
        }
    }

    private func detail(_ device: SyncDevice) -> String {
        let synced = if device.isThisDevice, model.waitingEdits > 0 {
            "\(model.waitingEdits) edit\(model.waitingEdits == 1 ? "" : "s") waiting"
        } else {
            (device.isThisDevice ? model.lastSynced : device.lastSynced).map {
                "Synced " + (Calendar.current.isDate($0, inSameDayAs: model.now) ? "at \(model.phrases.time($0))" : model.phrases.moment($0))
            } ?? "Hasn’t synced yet"
        }
        return (device.importsHistory ? "Imports history. " : "") + synced
    }

    private var recovery: some View { Card { recoveryRow } }
    @ViewBuilder private var recoveryRow: some View {
        FactRow(label: "Recovery code", value: model.recoverySavedAt.map { "Saved \(model.phrases.long($0))" } ?? "Saved")
    }
}

extension View {
    func colourCard(_ colour: Color, padding: CGFloat = 20) -> some View {
        self.foregroundStyle(Theme.onColour).frame(maxWidth: .infinity, alignment: .leading).padding(padding)
            .background(colour, in: .rect(cornerRadius: 22)).contentShape(.rect)
    }
}

struct BackButton: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { (self.title, self.action) = (title, action) }

    var body: some View {
        Button(title, systemImage: "chevron.left", action: action)
            .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

private struct DevicePage: View {
    let id: String
    let back: () -> Void
    @Environment(AppModel.self) private var model
    @State private var confirmsRemoval = false
    @State private var isWorking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton("Sync", action: back)
                if let device = model.devices.first(where: { $0.id == id }) {
                    PageTitle(title: device.name)
                    Card {
                        FactRow(label: "Last synced", value: (device.isThisDevice ? model.lastSynced : device.lastSynced).map { sentence(model.phrases.moment($0)) } ?? "Not yet")
                        FactRow(label: "Added", value: model.phrases.long(device.addedAt) + (device.id == model.devices.min { $0.addedAt < $1.addedAt }?.id ? ", first device" : ""))
                        if device.isMac { FactRow(label: "Imports history", value: device.importsHistory ? "Yes, only one Mac can" : "No") }
                    }
                    if device.isMac, !device.importsHistory {
                        Button("Let this Mac import history instead") { run { try await $0.makeImporter(id) } }.buttonStyle(.pill(.plain, fills: true)).disabled(isWorking)
                    }
                    if !device.isThisDevice { removal(device) }
                }
            }
            .frame(maxWidth: 560)
            .padding(AppModel.isMac ? 32 : 16)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
    }

    @ViewBuilder private func removal(_ device: SyncDevice) -> some View {
        let kind = device.isMac ? "Mac" : "iPhone"
        SectionTitle("Lost it or selling it?")
        Text("Removing this \(kind) locks it out of everything you write from now on.").foregroundStyle(Theme.ink)
        Text("It keeps the copy it already has, so erase a lost \(kind) with Find My too.").foregroundStyle(Theme.muted)
        if device.importsHistory { Text("New messages stop arriving until another Mac takes over importing.").foregroundStyle(Theme.muted) }
        Button(isWorking ? "Removing…" : "Remove this \(kind)") { confirmsRemoval = true }.buttonStyle(.pill(.danger, fills: true)).disabled(isWorking)
            .confirmationDialog("Remove “\(device.name)”?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    run(asking: "Remove “\(device.name)” from your devices") { try await $0.remove(id) }
                }
            } message: { Text("To use it again you have to add it as a new device.") }
    }

    private func run(asking reason: String? = nil, _ work: @escaping (SyncEngine) async throws -> Void) {
        guard let engine = model.engine else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            if let reason, await !DeviceOwner.confirm(reason) { return }
            do {
                try await work(engine)
                await model.sync()
                back()
            } catch { model.problem = AppModel.explain(error) }
        }
    }
}

private struct SettledPage: View {
    let back: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton("Sync", action: back)
                PageTitle(title: "Settled for you", subtitle: "Edited on two devices at once this week, and put together without asking.")
                if model.settled.isEmpty { Text("Nothing this week.").foregroundStyle(Theme.muted).padding(4) } else { SettledCard(changes: model.settled) }
            }.padding(16)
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
        case (_, Field.birthday): "\(owner) birthday"
        case (_, Field.howMet): "How you met \(name)"
        default: "\(owner) details"
        }
    }

    private func detail(_ change: SettledChange) -> String {
        let when = model.phrases.ago(change.at).lowercased()
        return change.outcome == .bothKept ? "Both edits kept, \(when)" : "One shown, the other saved on \(person(change)?.firstName ?? "their")’s page, \(when)"
    }
}

struct ReviewPage: View {
    var conflictsOnly = false
    var back: (() -> Void)?
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = conflictsOnly ? model.conflicts : model.review
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let back { BackButton("Sync", action: back) }
                PageTitle(title: conflictsOnly ? "Your devices disagree" : "To review")
                if items.isEmpty {
                    Text(conflictsOnly ? "All settled." : "Every possible match has an answer. New ones appear here after each import.").foregroundStyle(Theme.muted).padding(4)
                }
                LazyVStack(spacing: 14) { ForEach(items) { ReviewCard(item: $0) } }
                DecisionList()
            }
            .frame(maxWidth: 640)
            .padding(AppModel.isMac ? 32 : 16)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
    }
}
