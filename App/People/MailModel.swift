import Foundation
import PeopleImport
import PeopleKit

/// The mailboxes that are read, and how that is going.
@Observable
final class MailModel {
    enum Status: Equatable {
        case idle
        /// The number of new emails so far.
        case reading(Int)
        /// Only a new password helps.
        case needsSignIn
        /// Something that may pass by itself.
        case problem(String)
    }

    private let importer: MailImporter?
    private(set) var accounts: [MailAccount] = []
    private(set) var status: [String: Status] = [:]
    private(set) var summaries: [String: MailSummary] = [:]
    private var running: [String: Task<Void, Never>] = [:]

    var accountsNeedingYou: Int { accounts.count { status[$0.id] == .needsSignIn } }

    init(importer: MailImporter?) {
        self.importer = importer
        accounts = (try? importer?.accounts()) ?? []
        for account in accounts {
            summarise(account)
            status[account.id] = summaries[account.id]?.needsSignIn == true ? .needsSignIn : .idle
        }
    }

    private func summarise(_ account: MailAccount) { summaries[account.id] = try? importer?.summary(account) }

    /// Adds an account, or gives it a new password, and starts reading it.
    func signIn(address: String, password: String, server: String, port: Int, username: String?) async throws -> MailAccount? {
        guard let importer else { return nil }
        let account = try await importer.signIn(address: address, password: password, server: server, port: port, username: username)
        accounts = try importer.accounts()
        status[account.id] = .reading(0)
        Task { await update(account) }
        return account
    }

    func remove(_ account: MailAccount) async throws {
        guard let importer else { return }
        running[account.id]?.cancel()
        await running[account.id]?.value
        try await Task.detached { try importer.remove(account) }.value
        accounts = try importer.accounts()
        status[account.id] = nil
        summaries[account.id] = nil
    }

    func update() async {
        for account in accounts { await update(account) }
    }

    private func update(_ account: MailAccount) async {
        if let task = running[account.id] { return await task.value }
        guard let importer else { return }
        let task = Task {
            status[account.id] = .reading(0)
            do {
                try await importer.update(account) { count in
                    Task { @MainActor in if case .reading = self.status[account.id] { self.status[account.id] = .reading(count) } }
                }
                status[account.id] = .idle
            } catch MailError.signInRefused {
                status[account.id] = .needsSignIn
            } catch {
                status[account.id] = .problem(Self.explain(error))
            }
            summarise(account)
        }
        running[account.id] = task
        await task.value
        running[account.id] = nil
    }

    static func explain(_ error: any Error) -> String {
        switch error {
        case MailError.unreachable: "Offline"
        case let MailError.signInRefused(text): text.isEmpty ? "Password rejected" : "Password rejected. \(text)"
        case MailError.needsOtherSignIn: "This server doesn’t accept passwords"
        case let MailError.refused(text): "The server said: \(text)"
        case MailError.unexpected: "Couldn’t understand the server"
        default: "\(error)"
        }
    }

    #if DEBUG
    func showDemo(_ account: MailAccount, _ summary: MailSummary) {
        accounts = [account]
        status[account.id] = .idle
        summaries[account.id] = summary
    }
    #endif
}
