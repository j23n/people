#if os(macOS)
import Foundation
import PeopleImport
import PeopleKit

/// The Signal account that is read, and how that is going.
@Observable
final class SignalModel {
    enum Status: Equatable {
        case idle
        /// The number of new messages so far.
        case reading(Int)
        /// Something that may pass by itself.
        case problem(String)
    }

    /// What only the person can fix.
    enum Need: Equatable {
        case link(since: Date?)
        case install
        /// It works for now, unless Signal already refuses it.
        case upgrade(isRefused: Bool)
    }

    enum Linking: Equatable {
        case starting
        /// Carries what the code says.
        case waiting(String)
        case linked
        case expired
        case problem(String)
    }

    enum Adding: Equatable {
        case reading(Int)
        /// `leftover` is the export, if it couldn't be deleted.
        case done(SignalImporter.HistoryReport, leftover: URL?)
        case problem(String)
    }

    private let importer: SignalImporter?
    private(set) var account: SignalAccount?
    private(set) var summary = SignalSummary()
    private(set) var status = Status.idle
    private(set) var need: Need?
    private(set) var linking = Linking.starting
    private(set) var adding: Adding?
    private(set) var isInstalled = true
    var updateCommand: String { importer?.updateCommand ?? "brew upgrade signal-cli" }
    private var running: Task<Void, Never>?

    init(importer: SignalImporter?) {
        self.importer = importer
        refresh()
    }

    /// Looks again at what is stored and installed.
    func refresh() {
        guard let importer else { return }
        account = (try? importer.account()) ?? nil
        summary = (try? importer.summary()) ?? SignalSummary()
        isInstalled = importer.isInstalled
        need = if account == nil { nil }
            else if !isInstalled { .install }
            else if summary.unlinkedAt != nil { .link(since: summary.unlinkedAt) }
            else if importer.needsUpdate() { .upgrade(isRefused: false) }
            else { nil }
    }

    // MARK: Linking

    /// Shows a code until the phone has scanned it, or the task is cancelled.
    func link() async {
        guard let importer else { return }
        linking = .starting
        await stop()
        do {
            _ = try await importer.link(name: "People") { code in
                Task { @MainActor in if self.linking == .starting { self.linking = .waiting(code) } }
            }
            refresh()
            linking = .linked
            Task { await update() }
        } catch is CancellationError {
        } catch SignalError.codeExpired {
            linking = .expired
        } catch { linking = .problem(Self.explain(error)) }
    }

    func unlink(deletingMessages: Bool) async throws {
        guard let importer else { return }
        await stop()
        try await Task.detached { try importer.unlink(deletingMessages: deletingMessages) }.value
        status = .idle
        refresh()
    }

    private func stop() async {
        running?.cancel()
        await running?.value
    }

    // MARK: Reading

    func update() async {
        if let running { return await running.value }
        guard let importer else { return }
        refresh()
        guard account != nil, isInstalled else { return }
        let task = Task {
            status = .reading(0)
            var isRefused = false
            do {
                try await importer.update { count in
                    Task { @MainActor in if case .reading = self.status { self.status = .reading(count) } }
                }
                status = .idle
            } catch is CancellationError {
                status = .idle
            } catch SignalError.notLinked {
                status = .idle
            } catch SignalError.outdated {
                (status, isRefused) = (.idle, true)
            } catch { status = .problem(Self.explain(error)) }
            refresh()
            if isRefused { need = .upgrade(isRefused: true) }
        }
        running = task
        await task.value
        running = nil
    }

    /// Adds the messages and calls from an export, then deletes it.
    func addHistory(from folder: URL) async {
        guard let importer else { return }
        adding = .reading(0)
        do {
            adding = try await Task.detached { () -> Adding in
                let isScoped = folder.startAccessingSecurityScopedResource()
                defer { if isScoped { folder.stopAccessingSecurityScopedResource() } }
                let export = try SignalExportFolder(folder)
                let report = try importer.importHistory(from: export) { count in
                    Task { @MainActor in if case .reading = self.adding { self.adding = .reading(count) } }
                }
                // Keep one that Signal wrote in a way the app doesn't know yet.
                guard report.added + report.calls + report.known > 0 || report.unreadable == 0 else { return .problem("Couldn’t read this export") }
                do {
                    try export.delete()
                    return .done(report, leftover: nil)
                } catch { return .done(report, leftover: export.folder) }
            }.value
        } catch { adding = .problem(Self.explain(error)) }
        refresh()
    }

    func finishAdding() { adding = nil }

    static func explain(_ error: any Error) -> String {
        switch error {
        case SignalError.notInstalled: "signal-cli isn’t installed"
        case SignalError.outdated: "signal-cli is too old"
        case SignalError.notLinked: "Not linked"
        case SignalError.codeExpired: "Code expired"
        case SignalError.unreachable: "Offline"
        case SignalError.notAnExport: "There is no Signal export in this folder"
        case let SignalError.failed(text): "signal-cli stopped: \(text)"
        default: "\(error)"
        }
    }

    #if DEBUG
    func showDemo(_ account: SignalAccount, _ summary: SignalSummary) {
        (self.account, self.summary) = (account, summary)
        linking = .waiting("sgnl://linkdevice?uuid=made-up&pub_key=made-up")
    }
    #endif
}
#endif
