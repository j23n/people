import PeopleKit
import SwiftUI

/// Shows a new recovery code once, before anything is uploaded.
struct RecoveryCodePage: View {
    /// Called once sync has started.
    let onDone: () -> Void
    @Environment(AppModel.self) private var model
    @State private var code = RecoveryCode()
    @State private var isSaved = false
    @State private var isStarting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Save your recovery code").font(.system(size: AppModel.isMac ? 34 : 30, weight: .bold)).tracking(-0.8)
                    Text("You need it to get your data back if you lose all your devices. It can’t be reset.").font(.system(size: 17))
                }
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: Array(repeating: GridItem(spacing: 8), count: AppModel.isMac ? 4 : 2), spacing: 8) {
                        ForEach(Array(code.groups.enumerated()), id: \.offset) { _, group in
                            Text(group).font(.system(size: 22, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity, minHeight: 56).background(.white, in: .rect(cornerRadius: 12))
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(code.text.map(String.init).joined(separator: " "))
                    HStack(spacing: 8) {
                        Button("Print") { RecoveryPaper.printCode(code) }.buttonStyle(.pill(.onColour))
                        Button("Copy") { RecoveryPaper.copyCode(code) }.buttonStyle(.pill(.whiteOnColour))
                    }
                }
                .foregroundStyle(Theme.onColour)
                .padding(20).background(Theme.yellow, in: .rect(cornerRadius: 22))
                Text("Keep it on paper, away from your devices.")
                    .foregroundStyle(Theme.muted)
                Toggle("I’ve saved the code", isOn: $isSaved)
                    .fontWeight(.semibold)
                    .padding(16).background(Theme.quiet, in: .rect(cornerRadius: 14))
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #endif
                Button(isStarting ? "Starting…" : "Start syncing") {
                        isStarting = true
                        Task {
                            if await model.turnOnSync(with: code) { onDone() }
                            isStarting = false
                        }
                    }
                .buttonStyle(.pill()).disabled(!isSaved || isStarting)
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: 660, alignment: .leading)
            .padding(AppModel.isMac ? 40 : 20)
            .frame(maxWidth: .infinity)
        }
        .background(AppModel.isMac ? Theme.card : Theme.page)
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
