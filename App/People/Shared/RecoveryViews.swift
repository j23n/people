import PeopleKit
import SwiftUI

/// Shows a new recovery code once, before it counts.
struct NewCodePage: View {
    let title: String
    let detail: String
    let action: String
    let isWorking: Bool
    /// Called with the code once the person saved it.
    let use: (RecoveryCode) -> Void
    @State private var code = RecoveryCode()
    @State private var isSaved = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: AppModel.isMac ? 34 : 30, weight: .bold)).tracking(-0.3)
                    Text(detail).font(.system(size: 17))
                }
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: Array(repeating: GridItem(spacing: 8), count: AppModel.isMac ? 4 : 2), spacing: 8) {
                        ForEach(Array(code.groups.enumerated()), id: \.offset) { _, group in
                            Text(group).font(.system(size: 22, weight: .bold, design: .monospaced)).fontDesign(.monospaced)
                                .frame(maxWidth: .infinity, minHeight: 56).background(Theme.raised, in: .rect(cornerRadius: 14))
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(code.text.map(String.init).joined(separator: " "))
                    HStack(spacing: 8) {
                        Button("Print") { RecoveryPaper.printCode(code) }.buttonStyle(.pill(.filled(.yellow)))
                        Button("Copy") { RecoveryPaper.copyCode(code) }.buttonStyle(.pill(.raised(.yellow)))
                    }
                }
                .colourCard(.yellow)
                Text("Keep it on paper, away from your devices.")
                    .foregroundStyle(Theme.muted)
                Toggle("I’ve saved the code", isOn: $isSaved)
                    .fontWeight(.semibold)
                    .padding(16).background(Theme.card, in: .rect(cornerRadius: 16))
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #endif
                Button(isWorking ? "One moment…" : action) { use(code) }.buttonStyle(.pill()).disabled(!isSaved || isWorking)
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: 660, alignment: .leading)
            .padding(AppModel.isMac ? 40 : 20)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
    }
}

/// Turns sync on, with a new code.
struct TurnOnPage: View {
    /// Called once sync has started.
    let onDone: () -> Void
    @Environment(AppModel.self) private var model
    @State private var isWorking = false

    var body: some View {
        NewCodePage(title: "Save your recovery code", detail: "You need it to get your data back if you lose all your devices. It can’t be reset.",
                    action: "Start syncing", isWorking: isWorking) { code in
            isWorking = true
            Task {
                if await model.turnOnSync(with: code) { onDone() }
                isWorking = false
            }
        }
    }
}

/// When the recovery code was saved, and a way to change it.
struct RecoveryCodePage: View {
    /// Adds this device to another one's sync.
    let join: () -> Void
    let back: () -> Void
    @Environment(AppModel.self) private var model
    @State private var step: Step
    @State private var isWorking = false

    enum Step: Equatable { case overview, current, new(RecoveryCode), startOver }

    init(step: Step = .overview, join: @escaping () -> Void, back: @escaping () -> Void) {
        _step = State(initialValue: step)
        self.join = join
        self.back = back
    }

    var body: some View {
        switch step {
        case .overview: overview
        case .current:
            CodeEntry(title: "Enter your current code", detail: "8 groups of 4 characters", action: "Continue", problem: "Check the code and try again.",
                      back: { step = .overview }) { text in
                guard let code = RecoveryCode(text) else { return false }
                step = .new(code)
                return true
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.page)
        case let .new(current):
            NewCodePage(title: "Save your new code", detail: "Your old code keeps working until you finish this.", action: "Use the new code", isWorking: isWorking) { change(from: current, to: $0) }
                #if os(iOS)
                .safeAreaInset(edge: .top) { BackButton("Back") { step = .current }.padding(.horizontal, 20).disabled(isWorking) }
                #endif
        case .startOver:
            NewCodePage(title: "Save your new code", detail: "Your other devices stop syncing until you add them again.", action: "Set up sync again", isWorking: isWorking) { startOver(with: $0) }
                #if os(iOS)
                .safeAreaInset(edge: .top) { BackButton("Back") { step = .overview }.padding(.horizontal, 20).disabled(isWorking) }
                #endif
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton("Sync", action: back)
                PageTitle(title: "Recovery code")
                Card { FactRow(label: "Saved", value: model.recoverySavedAt.map { model.phrases.long($0) } ?? "Yes") }
                Text("It gets your data back if you lose all your devices. The app doesn’t keep it, so it can’t show it again.").foregroundStyle(Theme.muted).padding(.horizontal, 4)
                Button("Change the code") { step = .current }.buttonStyle(.pill(fills: true)).padding(.top, 6)
                Text("Change it if someone may have seen it. You need the current code for this.").foregroundStyle(Theme.muted).padding(.horizontal, 4)
                VStack(alignment: .leading, spacing: 0) {
                    SectionTitle("Lost the code?")
                    Text("Set up sync again to get a new one. Then add your other devices again.").foregroundStyle(Theme.muted).padding(.horizontal, 4)
                }
                Button("Set up sync again") { step = .startOver }.buttonStyle(.pill(.plain, fills: true))
                if model.overview.questions.contains(where: { $0.id == SyncQuestion.removedEachOther(stopsSync: true).id }) {
                    Text("Did you do that on another device already?").foregroundStyle(Theme.muted).padding(.horizontal, 4)
                    Button("Add this \(AppModel.isMac ? "Mac" : "iPhone") to it", action: join).buttonStyle(.pill(.plain, fills: true))
                }
            }
            .frame(maxWidth: 560)
            .padding(AppModel.isMac ? 32 : 16)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
    }

    private func startOver(with code: RecoveryCode) {
        isWorking = true
        Task {
            defer { isWorking = false }
            guard await DeviceOwner.confirm("Set up sync again"), await model.startOver(with: code) else { return }
            back()
        }
    }

    private func change(from current: RecoveryCode, to new: RecoveryCode) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                guard let sync = model.devicesSync else { return }
                try await sync.changeRecoveryCode(from: current, to: new)
                await model.sync()
                back()
            } catch SyncError.wrongCode {
                model.problem = AppModel.explain(SyncError.wrongCode)
                step = .current
            } catch {
                // Trying again with the same two codes settles it.
                model.problem = "The new code may not work yet. Keep both codes, and choose “Use the new code” again. \(AppModel.explain(error))"
            }
        }
    }
}

enum RecoveryPaper {
    private static func text(_ code: RecoveryCode) -> String {
        let rows = [code.groups.prefix(4), code.groups.suffix(4)].map { $0.joined(separator: "   ") }.joined(separator: "\n\n")
        return "People: recovery code\n\n\(rows)\n\nTo get your data back, install People on a device signed in to your iCloud account and choose “Use recovery code”."
    }

    static func printCode(_ code: RecoveryCode) {
        #if os(macOS)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 600))
        view.string = text(code)
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        view.textColor = .black
        let operation = NSPrintOperation(view: view)
        operation.jobTitle = "Recovery code"
        operation.run()
        #else
        let controller = UIPrintInteractionController.shared
        let formatter = UISimpleTextPrintFormatter(text: text(code))
        formatter.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        formatter.perPageContentInsets = UIEdgeInsets(top: 72, left: 72, bottom: 72, right: 72)
        controller.printFormatter = formatter
        controller.present(animated: true)
        #endif
    }

    /// Keeps the code off other devices' clipboards and out of clipboard
    /// managers that follow the usual convention.
    static func copyCode(_ code: RecoveryCode) {
        #if os(macOS)
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(code.text, forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        #else
        UIPasteboard.general.setItems([["public.utf8-plain-text": code.text]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        #endif
    }
}
