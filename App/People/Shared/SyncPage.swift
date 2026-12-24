import PeopleKit
import SwiftUI

/// Whether everything is up to date, which devices have it, and what the
/// devices disagree about.
struct SyncPage: View {
    /// Leads back to Settings on the iPhone and iPad. On the Mac, Sync is in the sidebar.
    var back: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var place = Place.overview

    enum Place: Equatable { case overview, turnOn, recoveryCode, join(JoinFlow.Step), recover, codes, addDevice(settles: Bool), device(String), settled, review }

    var body: some View {
        switch place {
        case .overview: overview
        case .turnOn: TurnOnPage { place = .overview }
            #if os(iOS)
            .safeAreaInset(edge: .top) { BackButton("Sync") { place = .overview }.padding(.horizontal, 20) }
            #endif
        case .recoveryCode: RecoveryCodePage(join: { place = .join(.start) }, back: { place = .overview })
        case .recover: RecoverFlow(back: { place = .overview }) { place = .overview }
        case .codes: TwoCodesPage(add: { place = .addDevice(settles: true) }, join: { place = .join(.start) }) { place = .overview }
        case let .join(step): JoinFlow(step: step) { place = .overview }
        case let .addDevice(settles): AddDevicePage { place = settles ? .codes : .overview }
        case let .device(id): DevicePage(id: id) { place = .overview }
        case .settled: SettledPage { place = .overview }
        case .review: ConflictsPage { place = .overview }
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let back { BackButton("Settings", action: back) }
                HStack(alignment: .top) {
                    PageTitle(title: title, subtitle: subtitle)
                    if AppModel.isMac, model.syncStatus.isJoined { Button("Add a device") { place = .addDevice(settles: false) }.buttonStyle(.pill()) }
                }
                if model.syncStatus.isJoined { joined } else { notJoined.frame(maxWidth: 560) }
            }
            .frame(maxWidth: AppModel.isMac ? .infinity : 640, alignment: .leading)
            .pagePadding()
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
        .refreshable { await model.sync() }
        .task { await model.refreshSyncDetails() }
        #if DEBUG
        .onAppear {
            switch UserDefaults.standard.string(forKey: "sync") {
            case "code": place = .recoveryCode
            case "keep": place = .join(.keep(PairingCode()))
            case "number": place = .join(.waiting(PairingCode(), keeps: true))
            case "different": place = .join(.different)
            case "add": place = .addDevice(settles: false)
            case "codes": place = .codes
            default: break
            }
        }
        #endif
    }

    private var questions: [SyncQuestion] { model.overview.questions }

    private var title: String { model.syncTitle ?? "Sync" }

    private var subtitle: String? {
        if questions.contains(where: \.stopsSync) { return "Your edits wait on this \(AppModel.device)" }
        return switch model.syncStatus {
        case .on, .offline: model.lastSynced.map { "Last synced \(model.phrases.moment($0))" }
        case let .problem(text): text
        case .cleared: "The data in iCloud was deleted"
        case .accountChanged: "Your edits wait on this \(AppModel.device)"
        case .checking: "Checking…"
        case .unavailable: "Not available in this build"
        case .off, .found: "Off"
        case .removed: "It no longer syncs"
        }
    }

    private var kind: String { AppModel.device }

    // MARK: Before sync

    @ViewBuilder private var notJoined: some View {
        switch model.syncStatus {
        case .off:
            VStack(alignment: .leading, spacing: 12) {
                Text(model.hadOlderSync ? "Set up sync again" : "Sync your \(AppModel.isMac ? "iPhone" : AppModel.device) and Mac").font(.system(size: 23, weight: .bold)).tracking(-0.2)
                if model.hadOlderSync {
                    Text("This version syncs in a new way. Your people, notes and chats are still on this \(kind).")
                    Text("You’ll get a new recovery code. The old one stops working.")
                } else { Text("End-to-end encrypted, through your iCloud") }
                Button(model.hadOlderSync ? "Set up sync" : "Turn on sync") { place = .turnOn }.buttonStyle(.pill(.filled(.plum), fills: !AppModel.isMac))
            }.colourCard(.plum)
        case .found, .removed:
            VStack(alignment: .leading, spacing: 12) {
                Text(model.syncStatus == .found ? "Sync is on for another device" : "Add it again?").font(.system(size: 23, weight: .bold)).tracking(-0.2)
                Button("Add this \(kind)") { place = .join(.start) }.buttonStyle(.pill(.filled(.plum), fills: !AppModel.isMac))
            }.colourCard(.plum)
        default: EmptyView()
        }
    }

    // MARK: While syncing

    @ViewBuilder private var joined: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: 24) {
            VStack(spacing: 14) {
                asked
                if model.conflicts.isEmpty && model.decisions.isEmpty {
                    Card { Text("No conflicts").foregroundStyle(Theme.muted).padding(.horizontal, 16).padding(.vertical, 10) }.padding(.top, 22)
                } else {
                    // As far above its cards as the titles on the right.
                    if !model.conflicts.isEmpty { SectionTitle(needs(model.conflicts.count)).padding(.bottom, -14) }
                    ForEach(model.conflicts) { ReviewCard(item: $0) }
                    DecisionList()
                }
            }.frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 0) {
                devices
                if !model.settled.isEmpty {
                    SectionTitle("Merged automatically")
                    SettledCard(changes: Array(model.settled.prefix(6)))
                }
                recovery.padding(.top, 18)
            }.frame(width: 380)
        }
        #else
        asked
        waiting
        if !model.conflicts.isEmpty {
            Button { place = .review } label: {
                HStack(spacing: 14) {
                    Text("\(model.conflicts.count)").font(.system(size: 19, weight: .bold)).frame(width: 44, height: 44).background(Theme.raised, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(needs(model.conflicts.count)).font(.system(size: 18, weight: .bold))
                        Text("Different on your devices").font(.system(size: 15))
                    }
                    Spacer()
                }.colourCard(.orange, padding: 16)
            }.buttonStyle(.plain).padding(.top, 16)
        }
        devices
        Button("Add a device") { place = .addDevice(settles: false) }.buttonStyle(.pill(fills: true)).padding(.top, 10)
        Card {
            LinkRow(title: "Merged this week", value: "\(model.settled.count) edit\(model.settled.count == 1 ? "" : "s")") { place = .settled }
            recoveryRow
        }.padding(.top, 20)
        Text("End-to-end encrypted").font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 14)
        #endif
    }

    /// What sync has to ask about the devices.
    @ViewBuilder private var asked: some View {
        if model.syncStatus == .cleared {
            VStack(alignment: .leading, spacing: 10) {
                Text("Turn sync back on?").font(.system(size: 21, weight: .bold))
                Text("People’s data was deleted in iCloud’s settings. Everything is still on this \(kind), and goes back to iCloud when you turn sync on.").font(.system(size: 15))
                Button("Turn on sync") { Task { await model.turnOnAgain() } }.buttonStyle(.pill(.filled(.orange), fills: !AppModel.isMac))
            }.colourCard(.orange, padding: 18).padding(.top, 16)
        }
        if model.syncStatus == .accountChanged { AccountCard().padding(.top, AppModel.isMac ? 22 : 16) }
        ForEach(questions) { question in
            QuestionCard(question: question) { place = .recover } chooseCode: { place = .codes } join: { place = .join(.start) }
                .padding(.top, !AppModel.isMac ? 16 : question == questions.first ? 22 : 0)
        }
    }

    private func needs(_ count: Int) -> String {
        let word = NumberFormatter.localizedString(from: count as NSNumber, number: .spellOut)
        return "\(sentence(word)) to review"
    }

    @ViewBuilder private var waiting: some View {
        if case .offline = model.syncStatus, model.waitingEdits > 0 {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(model.waitingEdits) edit\(model.waitingEdits == 1 ? "" : "s") waiting").font(.system(size: 18, weight: .bold))
                Text("They’ll sync when you’re back online").font(.system(size: 15))
            }.colourCard(.yellow, padding: 16).padding(.top, 16)
        }
    }

    @ViewBuilder private var devices: some View {
        SectionTitle("Your devices")
        Card {
            ForEach(model.devices) { device in
                Button { place = .device(device.id) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: AppModel.symbol(of: device.noun)).font(.system(size: 18, weight: .medium)).foregroundStyle(Hue.plum.ink)
                            .frame(width: 40, height: 40).background(Hue.plum.tint, in: .rect(cornerRadius: 14))
                        TwoLines(title: device.isThisDevice ? "This \(device.noun)" : device.name, detail: detail(device))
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
            } ?? "Not synced yet"
        }
        return (device.id == model.overview.importer ? "Imports history. " : "") + synced
    }

    private var recovery: some View { Card { recoveryRow } }
    private var recoveryRow: some View {
        LinkRow(title: "Recovery code", value: model.recoverySavedAt.map { "Saved \(model.phrases.long($0))" } ?? "Saved") { place = .recoveryCode }
    }
}

extension AppModel {
    /// Nil before sync is on.
    fileprivate var syncTitle: String? {
        if overview.questions.contains(where: \.stopsSync) { return "Not syncing" }
        return switch syncStatus {
        case .on: isSyncing && !history.isReady ? "Loading chats" : waitingEdits > 0 ? "Sending edits" : "Up to date"
        case .offline: "Offline"
        case .problem, .cleared, .accountChanged: "Not syncing"
        case .removed: "This device was removed"
        case .unavailable, .checking, .off, .found: nil
        }
    }

    /// The state of sync in a few words, for Settings.
    var syncSummary: String {
        if overview.questions.contains(where: \.stopsSync) || syncDecisions == 0 { return syncTitle ?? "Off" }
        return "\(syncDecisions) to review"
    }
}

extension View {
    func colourCard(_ hue: Hue, padding: CGFloat = 20) -> some View {
        self.foregroundStyle(hue.ink).frame(maxWidth: .infinity, alignment: .leading).padding(padding)
            .onCard(hue.tint, hasShadow: false)
    }
}

/// Asks where sync goes after someone signed in to another iCloud account.
private struct AccountCard: View {
    @Environment(AppModel.self) private var model
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Another iCloud account is signed in").font(.system(size: 21, weight: .bold))
            Text("Sign in to the old one again to go on as before. Or sync through this account: everything on this \(AppModel.device) goes there, encrypted, and your other devices need the same account.")
            Button(isWorking ? "One moment…" : "Use this account", action: move).buttonStyle(.pill(.filled(.orange), fills: !AppModel.isMac))
        }
        .font(.system(size: 15))
        .fixedSize(horizontal: false, vertical: true)
        .disabled(isWorking)
        .colourCard(.orange, padding: 18)
    }

    private func move() {
        isWorking = true
        Task {
            defer { isWorking = false }
            if await DeviceOwner.confirm("Sync through this iCloud account") { await model.turnOnAgain() }
        }
    }
}

/// One question about the devices. An orange one stops sync until it's answered.
private struct QuestionCard: View {
    let question: SyncQuestion
    let enterCode: () -> Void
    let chooseCode: () -> Void
    let join: () -> Void
    @Environment(AppModel.self) private var model
    @State private var isWorking = false

    private var kind: String { AppModel.device }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch question {
            case let .removedButThere(id, name):
                heading("Is “\(name)” still yours?")
                Text("Another device removed it, but it still gets your data. This \(kind) sends nothing until you decide.")
                HStack(spacing: 8) {
                    remove(id, name, .orange)
                    Button("Keep it") { run { try await $0.keep(id) } }.buttonStyle(.pill(.raised(.orange), fills: !AppModel.isMac))
                }
            case let .disagreement(stopsSync):
                heading("Your devices disagree")
                if stopsSync {
                    Text("Enter your recovery code to choose which devices stay.")
                    Button("Enter recovery code", action: enterCode).buttonStyle(.pill(.filled(.orange), fills: !AppModel.isMac))
                } else {
                    Text("Two of them removed each other, or both changed the recovery code. This \(kind) still syncs with the devices in your list.")
                    Button("They removed each other", action: enterCode).buttonStyle(.pill(.filled(.orange), fills: !AppModel.isMac))
                    Button("Both changed the code", action: chooseCode).buttonStyle(.pill(.raised(.orange), fills: !AppModel.isMac))
                }
            case .codeChanged(let date):
                heading("Your recovery code changed")
                Text("Changed on another device, \(model.phrases.moment(date)). The code you saved before no longer works.")
                Button("OK") { run { try await $0.confirmCodeChange() } }.buttonStyle(.pill(.filled(.yellow), fills: !AppModel.isMac))
            case .setUpTwice:
                heading("Sync is also on for another device")
                Text("Both set it up at the same time. Add this \(kind) to the other one, so that they sync with each other.")
                Button("Add this \(kind)", action: join).buttonStyle(.pill(.filled(.yellow), fills: !AppModel.isMac))
            case let .quiet(id, name, since):
                heading("Do you still use “\(name)”?")
                Text("It hasn’t synced since \(model.phrases.long(since)). Things you delete stay in iCloud until it syncs or you remove it.")
                HStack(spacing: 8) {
                    remove(id, name, .yellow)
                    Button("Keep it") { run { try await $0.keep(id) } }.buttonStyle(.pill(.raised(.yellow), fills: !AppModel.isMac))
                }
            }
        }
        .font(.system(size: 15))
        // Wraps the text instead of cutting it.
        .fixedSize(horizontal: false, vertical: true)
        .disabled(isWorking)
        .colourCard(isUrgent ? .orange : .yellow, padding: 18)
    }

    private var isUrgent: Bool { switch question { case .removedButThere, .disagreement: true; case .codeChanged, .setUpTwice, .quiet: false } }

    private func heading(_ text: String) -> some View { Text(text).font(.system(size: 21, weight: .bold)) }

    private func remove(_ id: String, _ name: String, _ hue: Hue) -> some View {
        Button(isWorking ? "Removing…" : "Remove it") {
            run(asking: "Remove “\(name)” from your devices") { try await $0.remove(id) }
        }.buttonStyle(.pill(.filled(hue), fills: !AppModel.isMac))
    }

    private func run(asking reason: String? = nil, _ work: @escaping (PeopleSync) async throws -> Void) {
        isWorking = true
        Task {
            defer { isWorking = false }
            if let reason, await !DeviceOwner.confirm(reason) { return }
            if await model.manage(work) { await model.sync() }
        }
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
                        if device.isMac { FactRow(label: "Imports history", value: device.id == model.overview.importer ? "Yes" : "No") }
                    }
                    if device.isMac, device.id != model.overview.importer {
                        Button("Import history on this Mac") { run { try await $0.makeImporter(id) } }.buttonStyle(.pill(.plain, fills: true)).disabled(isWorking)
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
        let kind = device.noun
        Text("A removed \(kind) stops syncing but keeps the data it has." + (device.id == model.overview.importer ? " Another Mac then takes over importing." : "")).foregroundStyle(Theme.muted).padding(.top, 10)
        Button(isWorking ? "Removing…" : "Remove this \(kind)") { confirmsRemoval = true }.buttonStyle(.pill(.danger, fills: true)).disabled(isWorking)
            .confirmationDialog("Remove “\(device.name)”?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    run(asking: "Remove “\(device.name)” from your devices") { try await $0.remove(id) }
                }
            }
    }

    private func run(asking reason: String? = nil, _ work: @escaping (PeopleSync) async throws -> Void) {
        isWorking = true
        Task {
            defer { isWorking = false }
            if let reason, await !DeviceOwner.confirm(reason) { return }
            guard await model.manage(work) else { return }
            await model.sync()
            back()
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
        case (_, Field.birthday): "\(owner) birthday"
        case (_, Field.howMet): "How you met \(name)"
        default: "\(owner) details"
        }
    }

    private func detail(_ change: SettledChange) -> String {
        let when = model.phrases.ago(change.at).lowercased()
        return change.outcome == .bothKept ? "Both edits kept, \(when)" : "Two versions, \(when)"
    }
}
