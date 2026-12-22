import Foundation
import PeopleImport
import PeopleKit

/// The mailboxes that are read, and how that is going.
@Observable
final class MailModel {
    enum Status: Equatable {
        /// The number of new emails so far.
        case reading(Int)
        case updated(Date?)
        case problem(String, needsSignIn: Bool)
    }

    private let importer: MailImporter?
    private(set) var accounts: [MailAccount] = []
    private(set) var status: [String: Status] = [:]
    private var running: [String: Task<Void, Never>] = [:]

    var hasProblem: Bool { accounts.contains { if case .problem = status[$0.id] { true } else { false } } }

    init(importer: MailImporter?) {
        self.importer = importer
        guard let importer else { return }
        accounts = (try? importer.accounts()) ?? []
        for account in accounts { status[account.id] = .updated((try? importer.updatedAt(account)) ?? nil) }
    }

    /// Returns what went wrong, or nil once the account was added.
    func signIn(address: String, password: String, server: String, port: Int, username: String?) async -> String? {
        guard let importer else { return nil }
        do {
            let account = try await importer.signIn(address: address, password: password, server: server, port: port, username: username)
            accounts = try importer.accounts()
            Task { await update(account) }
            return nil
        } catch { return Self.explain(error) }
    }

    func remove(_ account: MailAccount) async throws {
        guard let importer else { return }
        running[account.id]?.cancel()
        await running[account.id]?.value
        try await Task.detached { try importer.remove(account) }.value
        accounts = try importer.accounts()
        status[account.id] = nil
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
                status[account.id] = .updated(Date())
            } catch {
                let needsSignIn = if case MailError.signInRefused = error { true } else { false }
                status[account.id] = .problem(Self.explain(error), needsSignIn: needsSignIn)
            }
        }
        running[account.id] = task
        await task.value
        running[account.id] = nil
    }

    private static func explain(_ error: any Error) -> String {
        switch error {
        case MailError.unreachable: "Couldn’t reach the server"
        case let MailError.signInRefused(text): text.isEmpty ? "Sign-in failed" : "Sign-in failed. \(text)"
        case MailError.needsOtherSignIn: "This server doesn’t accept passwords"
        case let MailError.refused(text): "The server said: \(text)"
        case MailError.unexpected: "The server’s reply made no sense"
        default: "\(error)"
        }
    }

    #if DEBUG
    func showDemo(_ account: MailAccount, updatedAt: Date) {
        accounts = [account]
        status[account.id] = .updated(updatedAt)
    }
    #endif
}
