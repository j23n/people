import PeopleKit
import SwiftUI

/// Brings everything to a new device, with a code from another device or with
/// the recovery code.
struct JoinFlow: View {
    /// Called when the person is done here.
    let onDone: () -> Void
    @Environment(AppModel.self) private var model
    @State private var step: Step

    enum Step: Equatable { case start, scan, type, waiting(PairingCode), recover, added }

    init(step: Step = .start, onDone: @escaping () -> Void) {
        _step = State(initialValue: step)
        self.onDone = onDone
    }

    private var device: String { AppModel.isMac ? "Mac" : "iPhone" }

    var body: some View {
        Group {
            switch step {
            case .start: start
            case .scan:
                #if os(iOS)
                ScanPage { step = .waiting($0) } typeInstead: { step = .type } cancel: { step = .start }
                #else
                EmptyView()
                #endif
            case .type: CodeEntry(title: "Type the code", detail: "Three groups of four, from Add a device on your other device.", action: "Continue", problem: "That isn’t a complete code. Check it for typing mistakes.", back: { step = .start }) { text in
                guard let code = PairingCode(text) else { return false }
                step = .waiting(code)
                return true
            } footer: { EmptyView() }
            case let .waiting(code): WaitingPage(code: code, device: device) { step = .added } cancel: { step = .start }
            case .recover: recover
            case .added: AddedPage(device: device, onDone: onDone)
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
    }

    private var start: some View {
        ColourPage(colour: Theme.sky, symbol: AppModel.isMac ? "laptopcomputer" : "iphone") {
            Text("Bring your people to this \(device)").font(.system(size: 34, weight: .bold)).tracking(-0.8)
            Text("We found your encrypted data in iCloud. On a device you already use, open Sync and choose Add a device.").font(.system(size: 17))
        } actions: {
            if AppModel.isMac {
                Button("Type the code") { step = .type }.buttonStyle(.pill(.onColour, fills: true))
            } else {
                Button("Scan a code") { step = .scan }.buttonStyle(.pill(.onColour, fills: true))
            }
            Button("Use my recovery code") { step = .recover }.buttonStyle(.pill(.whiteOnColour, fills: true))
            Text("No other device at hand? The recovery code works on its own.").font(.system(size: 14)).multilineTextAlignment(.center)
        }
    }

    private var recover: some View {
        CodeEntry(title: "Enter your recovery code", detail: "Eight groups of four, from the paper you kept.", action: "Restore",
                  problem: "That code has a mistake in it. Check each group.", back: { step = .start }) { text in
            guard let code = RecoveryCode(text), let engine = model.engine else { return false }
            do {
                try await engine.recover(with: code)
                step = .added
                await model.joined()
            } catch { model.problem = AppModel.explain(error) }
            return true
        } footer: {
            Card {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What comes back").fontWeight(.bold)
                    Text("Everything that had synced: people, notes, reminders and your chat history.").foregroundStyle(Theme.muted)
                }.padding(16)
            }
            Text("Lost a device for good? Remove it under Sync once you are in.").font(.system(size: 14)).foregroundStyle(Theme.muted)
        }
    }
}

/// A coloured full page with its buttons at the bottom.
private struct ColourPage<Content: View, Actions: View>: View {
    let colour: Color
    let symbol: String
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Image(systemName: symbol).font(.system(size: 34, weight: .medium)).frame(width: 84, height: 84)
                .background(.white, in: .rect(cornerRadius: 24)).padding(.bottom, 12).accessibilityHidden(true)
            content
            Spacer()
            VStack(spacing: 10) { actions }.frame(maxWidth: .infinity)
        }
        .foregroundStyle(Theme.onColour)
        .frame(maxWidth: 420)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colour)
    }
}

private struct CodeEntry<Footer: View>: View {
    let title: String
    let detail: String
    let action: String
    let problem: String
    let back: () -> Void
    /// False when the text can't be a code.
    let submit: (String) async -> Bool
    @ViewBuilder let footer: Footer
    @State private var text = ""
    @State private var isWrong = false
    @State private var isWorking = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button("Back", systemImage: "chevron.left", action: back).buttonStyle(.plain).fontWeight(.semibold).padding(.bottom, 10)
            Text(title).font(.system(size: 30, weight: .bold)).tracking(-0.8)
            Text(detail).foregroundStyle(Theme.muted)
            TextField("ABCD EFGH …", text: $text, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(2...4)
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                #endif
                .focused($isFocused)
                .padding(16).background(Theme.card, in: .rect(cornerRadius: 14))
                .onChange(of: text) { isWrong = false }
            if isWrong { Text(problem).foregroundStyle(Theme.danger) }
            footer
            Spacer()
            Button(isWorking ? "One moment…" : action) {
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

private struct WaitingPage: View {
    let code: PairingCode
    let device: String
    let onApproved: () -> Void
    let cancel: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ColourPage(colour: Theme.sky, symbol: "touchid") {
            Text("Now approve it on your other device").font(.system(size: 34, weight: .bold)).tracking(-0.8)
            Text("It shows this \(device) as “\(AppModel.deviceName)”. Approve it there with Touch ID, Face ID or your password.").font(.system(size: 17))
            Text("Keep both devices online. This screen moves on by itself.")
        } actions: {
            Button("Cancel", action: cancel).buttonStyle(.pill(.whiteOnColour, fills: true))
        }
        .task { await wait() }
    }

    private func wait() async {
        guard let engine = model.engine else { return }
        do {
            try await engine.requestToJoin(with: code)
            let started = Date()
            while !Task.isCancelled {
                if try await engine.finishJoining(with: code) {
                    onApproved()
                    // This page goes away now, and takes its task with it.
                    Task { await model.joined() }
                    return
                }
                guard Date().timeIntervalSince(started) < PairingCode.lifetime else { throw SyncError.codeExpired }
                try await Task.sleep(for: .seconds(2))
            }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            model.problem = AppModel.explain(error)
            cancel()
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
            Image(systemName: "checkmark").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.onColour)
                .frame(width: 64, height: 64).background(Theme.green, in: .circle).accessibilityHidden(true)
            Text("This \(device) is added").font(.system(size: 34, weight: .bold)).tracking(-0.8)
            Text("You can use the app now. The newest chats arrive first.").font(.system(size: 17)).foregroundStyle(Theme.muted)
            Card {
                FactRow(label: "People, notes and reminders", value: model.lastSynced == nil && model.people.isEmpty ? "Loading" : "Ready")
                ForEach(model.history.months.prefix(Self.monthsShown)) { month in
                    FactRow(label: name(month.id), value: month.isReady ? "Ready" : month.loaded > 0 || month.id == loading ? "Loading" : "Waiting")
                }
                let older = model.history.months.dropFirst(Self.monthsShown)
                if !older.isEmpty { FactRow(label: "Older months", value: older.allSatisfy(\.isReady) ? "Ready" : older.contains { $0.loaded > 0 } ? "Loading" : "Waiting") }
            }
            Spacer()
            Button("See today", action: onDone).buttonStyle(.pill(fills: true))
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
