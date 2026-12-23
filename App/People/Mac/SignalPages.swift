#if os(macOS)
import PeopleImport
import PeopleKit
import SwiftUI

/// Signal's place on the Accounts page.
struct SignalSection: View {
    let open: (SignalPage.Place) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Signal")
            Card { row }
        }
        .onAppear { model.signal.refresh() }
    }

    private var signal: SignalModel { model.signal }

    @ViewBuilder private var row: some View {
        if let account = signal.account {
            let title = account.number.map { Identity(.phone, $0).formatted } ?? "Signal"
            switch signal.need {
            case let .link(since):
                AccountRow(symbol: Self.symbol, title: title, detail: since.map { "Unlinked on \(model.phrases.long($0))" } ?? "Unlinked", needsYou: true) {
                    Button("Link again") { open(.link) }.buttonStyle(.pill())
                }
            case .install:
                AccountRow(symbol: Self.symbol, title: title, detail: "signal-cli isn’t installed", needsYou: true) {
                    Button("Install") { open(.install) }.buttonStyle(.pill())
                }
            case let .upgrade(isRefused):
                AccountRow(symbol: Self.symbol, title: title, detail: isRefused ? "signal-cli is too old" : "signal-cli needs an update soon", needsYou: true) {
                    Button("Update") { open(.upgrade) }.buttonStyle(.pill())
                }
            case nil:
                connected(title).onTapGesture { open(.details) }.accessibilityAction(named: "Details") { open(.details) }
            }
        } else {
            AccountRow(symbol: Self.symbol, title: "Signal", detail: "Not connected") {
                Button("Connect") { open(signal.isInstalled ? .link : .install) }.buttonStyle(.pill(.quiet))
            }
        }
    }

    @ViewBuilder private func connected(_ title: String) -> some View {
        switch signal.status {
        case .idle:
            AccountRow(symbol: Self.symbol, title: title, detail: "\(signal.summary.count.formatted()) message\(signal.summary.count == 1 ? "" : "s")", opens: true) { Connected() }
        case let .reading(new):
            AccountRow(symbol: Self.symbol, title: title, detail: new > 0 ? "Updating, \(new.formatted()) new" : "Updating…", opens: true) {}
        case let .problem(text):
            AccountRow(symbol: Self.symbol, title: title, detail: "\(text). \(model.lastUpdated(signal.summary.updatedAt))", opens: true) {}
        }
    }

    private static let symbol = "bubble.left.circle"
}

/// The pages behind it.
struct SignalPage: View {
    enum Place: String { case details, link, history, install, upgrade }

    @Binding var place: Place?
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton("Accounts") { place = nil }
                switch place {
                case .details: SignalDetails(place: $place)
                case .link: LinkSignal { place = .history }
                case .history: SignalHistory { place = nil }
                case .install: SignalTool(isUpgrade: false) { place = model.signal.account == nil ? .link : nil }
                case .upgrade: SignalTool(isUpgrade: true) { place = nil }
                case nil: EmptyView()
                }
            }
            .foregroundStyle(Theme.ink)
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.page)
    }
}

private struct SignalDetails: View {
    @Binding var place: SignalPage.Place?
    @Environment(AppModel.self) private var model
    @State private var confirmsUnlinking = false
    @State private var isUnlinking = false

    var body: some View {
        let summary = model.signal.summary
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: "Signal", subtitle: model.lastUpdated(summary.updatedAt))
            Card {
                if let number = model.signal.account?.number { FactRow(label: "Number", value: Identity(.phone, number).formatted) }
                if let linked = summary.linkedAt { FactRow(label: "Linked", value: linked.formatted(date: .long, time: .omitted)) }
                FactRow(label: "Messages", value: summary.count.formatted())
                FactRow(label: "Calls", value: summary.calls.formatted())
                if let oldest = summary.oldest { FactRow(label: "Oldest", value: oldest.formatted(date: .long, time: .omitted)) }
                FactRow(label: "Disappearing messages", value: "Never saved")
            }
            HStack(spacing: 10) {
                Button("Add older messages") { place = .history }.buttonStyle(.pill(.plain))
                Button(isUnlinking ? "Unlinking…" : "Unlink Signal") { confirmsUnlinking = true }.buttonStyle(.pill(.plainDanger))
            }.disabled(isUnlinking)
        }
        .frame(maxWidth: 600).frame(maxWidth: .infinity)
        .confirmationDialog("Unlink Signal?", isPresented: $confirmsUnlinking) {
            Button("Unlink and keep messages") { unlink(deletingMessages: false) }
            Button("Unlink and delete messages", role: .destructive) { unlink(deletingMessages: true) }
        } message: { Text("New messages stop arriving here. Then remove People in Signal on your iPhone, under Linked devices.") }
    }

    private func unlink(deletingMessages: Bool) {
        isUnlinking = true
        Task {
            do {
                try await model.signal.unlink(deletingMessages: deletingMessages)
                place = nil
            } catch {
                isUnlinking = false
                model.problem = "Couldn’t unlink Signal. \(error)"
            }
        }
    }
}

private struct LinkSignal: View {
    let next: () -> Void
    @Environment(AppModel.self) private var model
    @State private var attempt = 0

    var body: some View {
        HStack(alignment: .center, spacing: 44) {
            Group {
                if case let .waiting(code) = model.signal.linking {
                    QRCode(content: code, label: "Code to scan with Signal")
                } else if model.signal.linking == .starting {
                    ProgressView()
                } else {
                    Image(systemName: model.signal.linking == .linked ? "checkmark" : "exclamationmark").font(.system(size: 64, weight: .semibold)).accessibilityHidden(true)
                }
            }
            .frame(width: 240, height: 240)
            .foregroundStyle(Theme.onWhite)
            .padding(24).background(.white, in: .rect(cornerRadius: 20))
            .environment(\.colorScheme, .light)
            .padding(36)
            .background(Hue.plum.tint, in: .rect(cornerRadius: 30))
            VStack(alignment: .leading, spacing: 16) {
                Text("Link Signal").font(.system(size: 34, weight: .bold)).tracking(-0.3).accessibilityAddTraits(.isHeader)
                NumberedStep(1, "Open Signal on your iPhone")
                NumberedStep(2, "Go to Settings, then Linked devices")
                NumberedStep(3, "Tap Link a new device and scan this code")
                progress.padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity).padding(.top, 40)
        .task(id: attempt) { await model.signal.link() }
    }

    @ViewBuilder private var progress: some View {
        switch model.signal.linking {
        case .starting: Text("Getting a code…").foregroundStyle(Theme.muted)
        case .waiting: Text("Waiting for your iPhone…").fontWeight(.semibold)
        case .linked:
            HStack(spacing: 14) {
                Text("Signal is linked").fontWeight(.semibold)
                Button("Next", action: next).buttonStyle(.pill()).keyboardShortcut(.defaultAction)
            }
        case .expired: retry("Code expired", "New code")
        case let .problem(text): retry(text, "Try again")
        }
    }

    private func retry(_ text: String, _ button: String) -> some View {
        HStack(spacing: 14) {
            Text(text).fontWeight(.semibold)
            Button(button) { attempt += 1 }.buttonStyle(.pill())
        }
    }
}

/// Adds the messages from before this Mac was linked.
private struct SignalHistory: View {
    let done: () -> Void
    @Environment(AppModel.self) private var model
    @State private var isChoosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch model.signal.adding {
            case nil:
                PageTitle(title: "Add older messages and calls", subtitle: "New ones already arrive by themselves")
                steps
            case let .problem(text):
                PageTitle(title: "Add older messages")
                Text(text).fontWeight(.semibold).colourCard(.yellow, padding: 12)
                steps
            case let .reading(count):
                PageTitle(title: "Adding messages", subtitle: count == 0 ? "This can take a few minutes" : "\(count.formatted()) so far")
                ProgressView().progressViewStyle(.linear)
            case let .done(report, leftover):
                PageTitle(title: "\(Self.count(report)) added", subtitle: summary(report, leftover))
                HStack(spacing: 10) {
                    Button("Done", action: done).buttonStyle(.pill()).keyboardShortcut(.defaultAction)
                    if let leftover { Button("Show the export") { NSWorkspace.shared.activateFileViewerSelecting([leftover]) }.buttonStyle(.pill(.plain)) }
                }
            }
        }
        .frame(maxWidth: 600).frame(maxWidth: .infinity).padding(.top, 20)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case let .success(folder): Task { await model.signal.addHistory(from: folder) }
            case let .failure(error): model.problem = "Couldn’t open the folder. \(error.localizedDescription)"
            }
        }
        .onDisappear { if case .reading = model.signal.adding {} else { model.signal.finishAdding() } }
    }

    @ViewBuilder private var steps: some View {
        NumberedStep(1, "Open Signal on this Mac")
        NumberedStep(2, "Go to Settings, then Chats, then Export chat history. Leave Include media off")
        NumberedStep(3, "Choose the exported folder here. It’s deleted once the messages are added")
        HStack(spacing: 10) {
            Button("Choose folder") { isChoosing = true }.buttonStyle(.pill())
            Button("Not now", action: done).buttonStyle(.pill(.plain))
        }
    }

    private static func count(_ report: SignalImporter.HistoryReport) -> String {
        let messages = "\(report.added.formatted()) message\(report.added == 1 ? "" : "s")"
        return report.calls == 0 ? messages : "\(messages) and \(report.calls.formatted()) call\(report.calls == 1 ? "" : "s")"
    }

    private func summary(_ report: SignalImporter.HistoryReport, _ leftover: URL?) -> String {
        [report.known > 0 ? "\(report.known.formatted()) were already here." : nil,
         leftover == nil ? "The export is deleted" : "Couldn’t delete the export. Anyone using this Mac can read it."].compactMap { $0 }.joined(separator: " ")
    }
}

/// signal-cli comes from Homebrew, which the app leaves to the person.
private struct SignalTool: View {
    let isUpgrade: Bool
    let done: () -> Void
    @Environment(AppModel.self) private var model
    @State private var isCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle(title: isUpgrade ? "Update signal-cli" : "Install signal-cli", subtitle: isUpgrade ? "Signal stops accepting old versions after about three months" : "This free tool receives your Signal messages")
            NumberedStep(1, "Open Terminal")
            NumberedStep(2, "Paste this and press Return")
            HStack {
                Text(command).font(.system(size: 15, design: .monospaced)).fontDesign(.monospaced).textSelection(.enabled)
                Spacer()
                Button(isCopied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    isCopied = true
                }.buttonStyle(.pill(.quiet))
            }.padding(.leading, 16).padding(8).background(Theme.card, in: .rect(cornerRadius: 16))
            HStack(spacing: 14) {
                Button(isUpgrade ? "Done" : "Next") {
                    model.signal.refresh()
                    if isUpgrade { Task { await model.signal.update() } }
                    done()
                }.buttonStyle(.pill()).disabled(!isUpgrade && !model.signal.isInstalled)
                if !isUpgrade, !model.signal.isInstalled { Text("Waiting for signal-cli…").foregroundStyle(Theme.muted) }
            }
        }
        .frame(maxWidth: 600).frame(maxWidth: .infinity).padding(.top, 20)
        .task {
            // Notices when Homebrew is done.
            while !Task.isCancelled { model.signal.refresh(); try? await Task.sleep(for: .seconds(2)) }
        }
    }

    private var command: String { isUpgrade ? model.signal.updateCommand : "brew install signal-cli" }
}
#endif
