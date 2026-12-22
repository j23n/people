import Foundation

/// Carries bytes to a mail server and back.
public protocol MailTransport: Sendable {
    func open() async throws
    func send(_ data: Data) async throws
    /// The next bytes, or nil once the server has hung up.
    func receive() async throws -> Data?
    func close()
}

#if canImport(Network)
import Network

/// An encrypted connection. macOS checks the server's certificate, and there
/// is no way to go on without a valid one.
public final class NetworkTransport: MailTransport, @unchecked Sendable {
    /// How long the server may stay silent.
    static let patience: TimeInterval = 60

    private let connection: NWConnection
    // Everything below is only touched on this queue.
    private let queue = DispatchQueue(label: "mail")
    private var opening: CheckedContinuation<Void, any Error>?

    public convenience init(host: String, port: Int) { self.init(host: host, port: port, using: .tls) }

    init(host: String, port: Int, using parameters: NWParameters) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 993, using: parameters)
    }

    public func open() async throws {
        try await patiently {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                self.queue.async {
                    self.opening = continuation
                    self.connection.stateUpdateHandler = { [weak self] state in self?.changed(to: state) }
                    self.connection.start(queue: self.queue)
                }
            }
        }
    }

    private func changed(to state: NWConnection.State) {
        let result: Result<Void, any Error>
        switch state {
        case .ready: result = .success(())
        // Waiting means offline, or that the server isn't there. The next
        // import tries again, so there is no reason to hold on.
        case let .waiting(error), let .failed(error): result = .failure(MailError.unreachable(error.localizedDescription))
        case .cancelled: result = .failure(MailError.unreachable("The server didn’t answer."))
        default: return
        }
        opening?.resume(with: result)
        opening = nil
        if case .failure = result { connection.cancel() }
    }

    public func send(_ data: Data) async throws {
        try await patiently {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                self.connection.send(content: data, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: MailError.unreachable(error.localizedDescription)) } else { continuation.resume() }
                })
            }
        }
    }

    public func receive() async throws -> Data? {
        try await patiently {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
                self.connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, error in
                    if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if let error {
                        continuation.resume(throwing: MailError.unreachable(error.localizedDescription))
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    public func close() { connection.cancel() }

    /// Hangs up when the server takes too long or the task is cancelled, which
    /// makes whatever was waiting fail.
    private func patiently<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        let timeout = DispatchWorkItem { [connection] in connection.cancel() }
        queue.asyncAfter(deadline: .now() + Self.patience, execute: timeout)
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler(operation: body) { connection.cancel() }
    }
}
#endif
