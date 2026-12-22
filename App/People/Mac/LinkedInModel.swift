#if os(macOS)
import Foundation
import PeopleImport
import PeopleKit

/// The LinkedIn account that is read, and how that is going.
@Observable
final class LinkedInModel {
    enum Status: Equatable {
        case idle
        /// The number of new messages so far.
        case reading(Int)
        /// Something that may pass by itself.
        case problem(String)
    }

    private let importer: LinkedInImporter?
    /// Nil when it isn't connected.
    private(set) var summary: LinkedInSummary?
    private(set) var status = Status.idle
    private var running: Task<Void, Never>?

    var needsYou: Bool { summary?.needsToken == true }

    init(importer: LinkedInImporter?) {
        self.importer = importer
        refresh()
    }

    private func refresh() {
        guard let importer else { return }
        summary = (try? importer.summary()) ?? nil
    }

    /// Checks a token and starts reading. Says what is wrong, or nil.
    func connect(token: String) async -> String? {
        guard let importer else { return nil }
        await stop()
        do { try await importer.connect(token: token) } catch { return Self.explain(error) }
        refresh()
        Task { await update(isAsked: true) }
        return nil
    }

    func disconnect(deletingMessages: Bool) async throws {
        guard let importer else { return }
        await stop()
        try await Task.detached { try importer.disconnect(deletingMessages: deletingMessages) }.value
        status = .idle
        refresh()
    }

    private func stop() async {
        running?.cancel()
        await running?.value
    }

    func update(isAsked: Bool = false) async {
        if let running { return await running.value }
        guard let importer, let summary, !summary.needsToken else { return }
        let task = Task {
            status = .reading(0)
            do {
                try await importer.update(isAsked: isAsked) { count in
                    Task { @MainActor in if case .reading = self.status { self.status = .reading(count) } }
                }
                status = .idle
            } catch is CancellationError {
                status = .idle
            } catch LinkedInError.tokenRefused, LinkedInError.notAllowed {
                status = .idle
            } catch { status = .problem(Self.explain(error)) }
            refresh()
        }
        running = task
        await task.value
        running = nil
    }

    static func explain(_ error: any Error) -> String {
        switch error {
        case LinkedInError.tokenRefused: "LinkedIn doesn’t accept this token"
        case LinkedInError.notAllowed: "This token can’t read your data. Tick r_dma_portability_self_serve when you create it"
        case LinkedInError.offline: "Offline"
        case LinkedInError.busy: "LinkedIn is busy"
        case let LinkedInError.failed(text): "LinkedIn said: \(text)"
        case LinkedInError.unexpected: "Couldn’t understand LinkedIn"
        default: "\(error)"
        }
    }

    #if DEBUG
    func showDemo(_ summary: LinkedInSummary) { self.summary = summary }
    #endif
}
#endif
