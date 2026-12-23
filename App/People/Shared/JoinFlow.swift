import PeopleKit
import SwiftUI

/// Brings everything to a new device, with a code from another device or with
/// the recovery code.
struct JoinFlow: View {
    /// Called when the person is done here.
    let onDone: () -> Void
    @Environment(AppModel.self) private var model
    @State private var step: Step

    enum Step: Equatable { case start, scan, type, keep(PairingCode), waiting(PairingCode, keeps: Bool), different, recover, added }

    init(step: Step = .start, onDone: @escaping () -> Void) {
        _step = State(initialValue: step)
        self.onDone = onDone
    }

    private var device: String { AppModel.device }

    var body: some View {
        Group {
            switch step {
            case .start: start
            case .scan:
                #if os(iOS)
                ScanPage { use($0) } typeInstead: { step = .type } cancel: { step = .start }
                #else
                EmptyView()
                #endif
            case .type: CodeEntry(title: "Type the code", detail: "On your other device, open Sync and choose Add a device.", action: "Continue", problem: "Check the code and try again.", back: { step = .start }) { text in
                guard let code = PairingCode(text) else { return false }
                use(code)
                return true
            }
            case let .keep(code): keep(code)
            case let .waiting(code, keeps): WaitingPage(code: code, keeps: keeps, device: device) { step = .added } cancel: { step = .start } differs: { step = .different }
            case .different: different
            case .recover: RecoverFlow(back: { step = .start }) { step = .added }
            case .added: AddedPage(device: device, onDone: onDone)
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
    }

    private var start: some View {
        ColourPage(hue: .plum, symbol: AppModel.symbol(of: device)) {
            Text("Add this \(device)").font(.system(size: 34, weight: .bold)).tracking(-0.3)
            Text("On your other device, open Sync and choose Add a device.").font(.system(size: 17))
        } actions: {
            if AppModel.isMac {
                Button("Type the code") { step = .type }.buttonStyle(.pill(.filled(.plum), fills: true))
            } else {
                Button("Scan a code") { step = .scan }.buttonStyle(.pill(.filled(.plum), fills: true))
            }
            Button("Use recovery code") { step = .recover }.buttonStyle(.pill(.raised(.plum), fills: true))
        }
    }

    /// Asks what happens to what's here, unless there's nothing.
    private func use(_ code: PairingCode) {
        step = model.people.isEmpty && model.graph.notes.isEmpty ? .waiting(code, keeps: true) : .keep(code)
    }

    private func keep(_ code: PairingCode) -> some View {
        let people = model.people.count, notes = model.graph.notes.values.reduce(0) { $0 + $1.count }
        let what = [people > 0 ? "\(people) \(people == 1 ? "person" : "people")" : nil, notes > 0 ? "\(notes) note\(notes == 1 ? "" : "s")" : nil].compactMap { $0 }.joined(separator: " and ")
        return ColourPage(hue: .plum, symbol: AppModel.symbol(of: device)) {
            Text("Keep what’s on this \(device)?").font(.system(size: 34, weight: .bold)).tracking(-0.3)
            Text("It has \(what). Add them to the ones on your other device, or start with only what’s there.").font(.system(size: 17))
        } actions: {
            Button("Add them") { step = .waiting(code, keeps: true) }.buttonStyle(.pill(.filled(.plum), fills: true))
            Button("Delete them from this \(device)") { step = .waiting(code, keeps: false) }.buttonStyle(.pill(.raised(.plum), fills: true))
        }
    }

    private var different: some View {
        ColourPage(hue: .orange, symbol: "xmark") {
            Text("This \(device) wasn’t added").font(.system(size: 34, weight: .bold)).tracking(-0.3)
            Text("Different numbers can mean that someone else used the code. They got nothing. Try again with a new code.").font(.system(size: 17))
        } actions: {
            Button("Try again") { step = AppModel.isMac ? .type : .scan }.buttonStyle(.pill(.filled(.orange), fills: true))
            Button("Not now") { step = .start }.buttonStyle(.pill(.raised(.orange), fills: true))
        }
    }
}

/// A coloured full page with its buttons at the bottom.
struct ColourPage<Content: View, Actions: View>: View {
    let hue: Hue
    let symbol: String
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Image(systemName: symbol).font(.system(size: 34, weight: .medium)).frame(width: 84, height: 84)
                .background(Theme.raised, in: .rect(cornerRadius: 26)).padding(.bottom, 12).accessibilityHidden(true)
            content
            Spacer()
            VStack(spacing: 10) { actions }.frame(maxWidth: .infinity)
        }
        .foregroundStyle(hue.ink)
        .frame(maxWidth: 420)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(hue.tint)
        .preference(key: IsColouredPage.self, value: true)
    }
}

/// Whether a `ColourPage` is showing, for the Mac's toolbar above it.
nonisolated enum IsColouredPage: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct CodeEntry: View {
    let title: String
    let detail: String
    let action: String
    let problem: String
    let back: () -> Void
    /// False when the text can't be a code.
    let submit: (String) async -> Bool
    @State private var text = ""
    @State private var isWrong = false
    @State private var isWorking = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button("Back", systemImage: "chevron.left", action: back).buttonStyle(.plain).fontWeight(.semibold).padding(.bottom, 10)
            Text(title).font(.system(size: 30, weight: .bold)).tracking(-0.3)
            Text(detail).foregroundStyle(Theme.muted)
            TextField("ABCD EFGH …", text: $text, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(2...4)
                .font(.system(size: 22, weight: .bold, design: .monospaced)).fontDesign(.monospaced)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                #endif
                .focused($isFocused)
                .padding(16).background(Theme.card, in: .rect(cornerRadius: 16))
                .onChange(of: text) { isWrong = false }
            if isWrong { Text(problem).foregroundStyle(Theme.danger) }
            Spacer()
            Button(isWorking ? "Checking…" : action) {
                isWorking = true
                Task {
                    isWrong = await !submit(text)
                    isWorking = false
                }
            }.buttonStyle(.pill(fills: true)).disabled(text.isEmpty || isWorking)
        }
        .frame(maxWidth: 420).padding(24)
        .onAppear { isFocused = true }
    }
}

/// Six digits that both devices show.
struct ComparisonNumber: View {
    let number: String

    var body: some View {
        Text(verbatim: "\(number.prefix(3)) \(number.dropFirst(3))").font(.system(size: 48, weight: .bold)).monospacedDigit().tracking(1).minimumScaleFactor(0.6).lineLimit(1)
            .frame(maxWidth: .infinity).padding(.vertical, 20).background(Theme.raised, in: .rect(cornerRadius: 22))
            .accessibilityLabel(number.map(String.init).joined(separator: " "))
    }
}

/// Waits for the other device, and has the person compare the number.
private struct WaitingPage: View {
    let code: PairingCode
    let keeps: Bool
    let device: String
    let onAdded: () -> Void
    let cancel: () -> Void
    let differs: () -> Void
    @Environment(AppModel.self) private var model
    @State private var number: String?
    @State private var isConfirmed = false

    var body: some View {
        ColourPage(hue: .plum, symbol: "laptopcomputer.and.iphone") {
            if let number {
                Text(isConfirmed ? "Now confirm on your other device" : "Same number on your other device?").font(.system(size: 34, weight: .bold)).tracking(-0.3)
                ComparisonNumber(number: number)
            } else {
                Text("Looking for your other device").font(.system(size: 34, weight: .bold)).tracking(-0.3)
                Text("Keep the code open there.").font(.system(size: 17))
            }
        } actions: {
            if number != nil, !isConfirmed {
                Button("Yes, it’s the same", action: confirm).buttonStyle(.pill(.filled(.plum), fills: true))
                Button("No, it’s different") { stop(then: differs) }.buttonStyle(.pill(.raised(.plum), fills: true))
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your other device…").fontWeight(.semibold)
                }.frame(minHeight: 44)
                Button("Cancel") { stop(then: cancel) }.buttonStyle(.pill(.raised(.plum), fills: true))
            }
        }
        .task { await wait() }
    }

    private func confirm() {
        isConfirmed = true
        Task { if await !model.manage({ try await $0.confirmJoining(with: code) }) { cancel() } }
    }

    private func stop(then leave: @escaping () -> Void) {
        Task { await model.devicesSync?.cancelJoining() }
        leave()
    }

    private func wait() async {
        #if DEBUG
        if model.isDemo { number = "418207" }
        #endif
        guard let sync = model.devicesSync, !model.isDemo else { return }
        let started = Date()
        var isAsked = false
        while !Task.isCancelled {
            do {
                if !isAsked {
                    try await sync.requestToJoin(with: code, keepingWhatIsHere: keeps)
                    isAsked = true
                }
                switch try await sync.continueJoining(with: code) {
                case .waiting, .waitingForApproval: break
                case let .confirm(number): self.number = number
                case .joined:
                    onAdded()
                    // This page goes away now, and takes its task with it.
                    Task { await model.joined() }
                    return
                }
                try await Task.sleep(for: .seconds(2))
            } catch is CancellationError { return } catch ObjectStoreError.unavailable where Date().timeIntervalSince(started) < PairingCode.lifetime {
                // Offline for a moment.
                try? await Task.sleep(for: .seconds(2))
            } catch {
                guard !Task.isCancelled else { return }
                model.problem = AppModel.explain(error)
                stop(then: cancel)
                return
            }
        }
    }
}

/// Gets everything back with the recovery code. Asks which devices are the
/// person's when some removed each other.
struct RecoverFlow: View {
    let back: () -> Void
    let onDone: () -> Void
    @Environment(AppModel.self) private var model
    @State private var code: RecoveryCode?
    @State private var sides: [KeyringSide] = []
    @State private var picked: String?
    @State private var isWorking = false
    @State private var asksToLose = false

    var body: some View {
        Group {
            if sides.count > 1 { pick } else {
                CodeEntry(title: "Enter your recovery code", detail: "8 groups of 4 characters", action: "Continue", problem: "Check the code and try again.", back: back) { text in
                    guard let code = RecoveryCode(text) else { return false }
                    self.code = code
                    await look()
                    return true
                }
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
        .confirmationDialog("Some edits aren’t in iCloud yet", isPresented: $asksToLose, titleVisibility: .visible) {
            Button("Go on without them", role: .destructive) { Task { await recover(acceptingLosses: true) } }
            Button("Try again later", role: .cancel) {}
        } message: {
            Text("They may still arrive in a few minutes. Otherwise they are lost.")
        }
    }

    private var pick: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton("Back", action: back)
                PageTitle(title: "Which devices are yours?", subtitle: "The others stop syncing. Your data stays.")
                ForEach(sides) { side in
                    Button { picked = side.id } label: { row(side) }.buttonStyle(.plain)
                        .accessibilityAddTraits(picked == side.id ? .isSelected : [])
                }
                Button(isWorking ? "One moment…" : "Keep these devices") { Task { await recover() } }
                    .buttonStyle(.pill(fills: true)).disabled(picked == nil || isWorking).padding(.top, 6)
            }
            .frame(maxWidth: 560)
            .padding(AppModel.isMac ? 32 : 16)
            .frame(maxWidth: .infinity)
        }
    }

    private func row(_ side: KeyringSide) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: picked == side.id ? "checkmark.circle.fill" : "circle").font(.system(size: 24)).foregroundStyle(picked == side.id ? Theme.accent : Theme.muted)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(side.devices) { device in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.isThisDevice ? "This \(device.noun)" : device.name).fontWeight(.semibold)
                            if !device.isThisDevice, !side.onEverySide.contains(device.id) { Text("Add it again afterwards").font(.system(size: 14)).foregroundStyle(Theme.muted) }
                        }
                    } icon: { Image(systemName: AppModel.symbol(of: device.noun)).foregroundStyle(Hue.plum.ink) }
                }
                Text("Changed \(model.phrases.moment(side.changedAt))").font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(16).onCard()
    }

    /// Finds out whether there's anything to pick from.
    private func look() async {
        guard let code, let sync = model.devicesSync else { return }
        do {
            sides = try await sync.sides(with: code)
            picked = sides.count == 1 ? sides[0].id : nil
            if picked != nil { await recover() }
        } catch { model.problem = AppModel.explain(error) }
    }

    private func recover(acceptingLosses: Bool = false) async {
        guard let code, let side = sides.first(where: { $0.id == picked }), let sync = model.devicesSync else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await sync.recover(with: code, side: side, acceptingLosses: acceptingLosses)
            Task { await model.joined() }
            onDone()
        } catch SyncError.incomplete { asksToLose = true } catch {
            model.problem = AppModel.explain(error)
            switch error {
            // The sides are no longer what was picked from.
            case SyncError.notOnEverySide, SyncError.keyringStalemate: (sides, picked) = ([], nil)
            default: break
            }
        }
    }
}

private struct AddedPage: View {
    let device: String
    let onDone: () -> Void
    @Environment(AppModel.self) private var model
    static let monthsShown = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Image(systemName: "checkmark").font(.system(size: 26, weight: .bold)).foregroundStyle(Hue.green.ink)
                .frame(width: 64, height: 64).background(Hue.green.mid, in: .circle).accessibilityHidden(true)
            Text("\(device) added").font(.system(size: 34, weight: .bold)).tracking(-0.3)
            Card {
                FactRow(label: "People, notes and reminders", value: model.lastSynced == nil && model.people.isEmpty ? "Loading" : "Ready")
                ForEach(model.history.months.prefix(Self.monthsShown)) { month in
                    FactRow(label: name(month.id), value: month.isReady ? "Ready" : month.loaded > 0 || month.id == loading ? "Loading" : "Waiting")
                }
                let older = model.history.months.dropFirst(Self.monthsShown)
                if !older.isEmpty { FactRow(label: "Older months", value: older.allSatisfy(\.isReady) ? "Ready" : older.contains { $0.loaded > 0 } ? "Loading" : "Waiting") }
            }
            Spacer()
            Button("Done", action: onDone).buttonStyle(.pill(fills: true))
        }
        .frame(maxWidth: 420).padding(24)
    }

    private var loading: String? { model.history.months.first { !$0.isReady }?.id }

    private func name(_ month: String) -> String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, let date = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1])) else { return month }
        return model.phrases.month(date)
    }
}
