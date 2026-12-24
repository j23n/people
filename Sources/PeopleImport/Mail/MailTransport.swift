import Foundation

/// How a connection gets encrypted. There is no option without.
public enum MailEncryption: String, Codable, Sendable, CaseIterable {
    /// From the start.
    case tls
    /// Once the server has said hello.
    case startTLS
}

public struct MailServer: Sendable, Equatable {
    public var host: String
    public var port: Int
    /// Nil finds out which one the server wants.
    public var encryption: MailEncryption?
    /// The certificate to insist on, for a server on this computer.
    public var certificate: String?

    public init(host: String, port: Int, encryption: MailEncryption? = nil, certificate: String? = nil) {
        (self.host, self.port, self.encryption, self.certificate) = (host, port, encryption, certificate)
    }

    /// Programs such as Proton Mail Bridge run a mail server for this computer
    /// only. Nobody can vouch for their certificates, so they make their own.
    public var isOnThisComputer: Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        return ["localhost", "::1"].contains(host.lowercased()) || parts.count == 4 && parts[0] == 127 && !parts.contains(nil)
    }
}

/// Carries bytes to a mail server and back.
public protocol MailTransport: Sendable {
    func open() async throws
    func send(_ data: Data) async throws
    /// The next bytes, or nil once the server has hung up.
    func receive() async throws -> Data?
    func close()
    /// What a server on this computer showed, to recognise it by next time.
    var certificate: String? { get }
}

#if canImport(Network)
import CryptoKit
import Network
import Security

/// An encrypted connection. The certificate of a server elsewhere has to be one
/// that macOS trusts. A server on this computer is recognised by the
/// certificate it showed the first time. There is no way around either.
public final class NetworkTransport: MailTransport, @unchecked Sendable {
    /// How long the server may stay silent.
    static let patience: TimeInterval = 60

    private let server: MailServer
    private let isLocal: Bool
    private let queue = DispatchQueue(label: "mail")
    private let lock = NSLock()
    // The lock guards these.
    private var connection: NWConnection?
    private var shown: String?
    private var mistrust: MailError?
    private var early: Data?
    // This is only touched on the queue.
    private var opening: CheckedContinuation<Void, any Error>?

    public convenience init(_ server: MailServer) { self.init(server, isLocal: server.isOnThisComputer) }

    /// Tests use `isLocal` to treat a server on this computer as one elsewhere.
    init(_ server: MailServer, isLocal: Bool) { (self.server, self.isLocal) = (server, isLocal) }

    public var certificate: String? { lock.withLock { shown } }

    // MARK: Opening

    /// Without a choice, encrypts from the start or else asks the server to
    /// begin. Which one it wants depends on its settings more than on its port.
    public func open() async throws {
        // Two ports are only ever meant for one of them.
        let encryption = server.encryption ?? [143: .startTLS, 993: .tls][server.port]
        if encryption != .startTLS {
            do { return try await connect(asksFirst: false) } catch MailError.notEncrypted where encryption == nil {}
            try Task.checkCancellation()
        }
        try await connect(asksFirst: true)
        // The hello came before encryption, so nobody can vouch for it. The
        // client still waits for one.
        lock.withLock { early = Data("* OK\r\n".utf8) }
    }

    private func connect(asksFirst: Bool) async throws {
        let parameters: NWParameters
        if asksFirst {
            parameters = NWParameters(tls: nil)
            let options = NWProtocolFramer.Options(definition: StartTLS.definition)
            options[StartTLS.key] = encryption()
            parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        } else {
            parameters = NWParameters(tls: encryption())
        }
        if isLocal { parameters.requiredInterfaceType = .loopback }
        let connection = NWConnection(host: NWEndpoint.Host(server.host), port: NWEndpoint.Port(rawValue: UInt16(clamping: server.port)) ?? 993, using: parameters)
        lock.withLock { self.connection = connection }
        try await patiently(connection) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                self.queue.async { [self, connection] in
                    self.opening = continuation
                    connection.stateUpdateHandler = { [weak self, weak connection] state in
                        if let connection { self?.changed(to: state, connection) }
                    }
                    connection.start(queue: self.queue)
                }
            }
        }
    }

    private func encryption() -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let host = server.host, expected = server.certificate, isLocal = isLocal
        if !isLocal { sec_protocol_options_set_tls_server_name(options.securityProtocolOptions, host) }
        sec_protocol_options_set_verify_block(options.securityProtocolOptions, { [weak self] _, proof, complete in
            let trust = sec_trust_copy_ref(proof).takeRetainedValue()
            guard let self, let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let first = chain.first else { return complete(false) }
            let problem: MailError?
            if isLocal {
                let certificate = SHA256.hash(data: SecCertificateCopyData(first) as Data).map { String(format: "%02x", $0) }.joined()
                self.lock.withLock { self.shown = certificate }
                problem = expected == nil || expected == certificate ? nil : .certificateChanged
            } else {
                SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
                problem = SecTrustEvaluateWithError(trust, nil) ? nil : .untrustedCertificate
            }
            self.lock.withLock { self.mistrust = problem }
            complete(problem == nil)
        }, queue)
        return options
    }

    private func changed(to state: NWConnection.State, _ connection: NWConnection) {
        // One that was given up can still say that it ended.
        guard connection === lock.withLock({ self.connection }) else { return }
        let result: Result<Void, any Error>
        switch state {
        case .ready: result = .success(())
        // Waiting means offline, or that the server isn't there. The next
        // import tries again, so there is no reason to hold on.
        case let .waiting(error), let .failed(error): result = .failure(reason(for: error))
        case .cancelled: result = .failure(MailError.noAnswer)
        default: return
        }
        opening?.resume(with: result)
        opening = nil
        if case .failure = result { connection.cancel() }
    }

    private func reason(for error: NWError) -> MailError {
        if let mistrust = lock.withLock({ mistrust }) { return mistrust }
        switch error {
        case let .posix(code):
            switch code {
            case .ENETDOWN, .ENETUNREACH: return .offline
            case .ECONNREFUSED, .ETIMEDOUT, .EHOSTUNREACH, .EHOSTDOWN: return .noAnswer
            // It took the call, and hung up on the attempt to encrypt it.
            default: return .notEncrypted
            }
        // No such name, and no record under it.
        case let .dns(code): return [-65538, -65554].contains(Int(code)) ? .unknownServer : .offline
        case .tls: return .notEncrypted
        default: return .lost
        }
    }

    // MARK: Talking

    public func send(_ data: Data) async throws {
        let connection = try current()
        try await patiently(connection) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if error != nil { continuation.resume(throwing: MailError.lost) } else { continuation.resume() }
                })
            }
        }
    }

    public func receive() async throws -> Data? {
        let hello = lock.withLock {
            defer { early = nil }
            return early
        }
        if let hello { return hello }
        let connection = try current()
        return try await patiently(connection) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, error in
                    if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if error != nil {
                        continuation.resume(throwing: MailError.lost)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    public func close() { lock.withLock { connection }?.cancel() }

    private func current() throws -> NWConnection {
        guard let connection = lock.withLock({ connection }) else { throw MailError.lost }
        return connection
    }

    /// Hangs up when the server takes too long or the task is cancelled, which
    /// makes whatever was waiting fail.
    private func patiently<T: Sendable>(_ connection: NWConnection, _ body: @Sendable () async throws -> T) async throws -> T {
        let timeout = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + Self.patience, execute: timeout)
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler(operation: body) { connection.cancel() }
    }
}

/// Asks a server that starts in plain text to encrypt, then steps aside for
/// TLS. Nothing else is ever sent or accepted unencrypted.
private final class StartTLS: NWProtocolFramerImplementation {
    static let label = "STARTTLS"
    static let key = "encryption"
    static let definition = NWProtocolFramer.Definition(implementation: StartTLS.self)
    private static let longestLine = 8192
    /// How long to wait for the hello, in milliseconds. A server that encrypts
    /// from the start never says it.
    private static let patience: UInt64 = 10_000

    private var line: [UInt8] = []
    private var hasAsked = false
    private var isDone = false

    init(framer: NWProtocolFramer.Instance) {}
    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        framer.scheduleWakeup(wakeupTime: .milliseconds(Self.patience))
        return .willMarkReady
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {}
    func wakeup(framer: NWProtocolFramer.Instance) { if !hasAsked, !isDone { _ = fail(framer) } }
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        while true {
            // One byte at a time, so that whatever follows the answer goes to
            // TLS, which rejects it if someone slipped it in.
            var next: UInt8?
            _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: 1) { buffer, _ in
                next = buffer?.first
                return next == nil ? 0 : 1
            }
            guard let byte = next else { return 0 }
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                if line.count > Self.longestLine { return fail(framer) }
                continue
            }
            let text = String(decoding: line, as: UTF8.self).uppercased()
            line = []
            if !hasAsked {
                guard text.hasPrefix("* OK") else { return fail(framer) }
                framer.writeOutput(data: Data("S1 STARTTLS\r\n".utf8))
                hasAsked = true
            } else if text.hasPrefix("S1 OK") {
                return encrypt(framer)
            } else if !text.hasPrefix("* ") {
                return fail(framer)
            }
        }
    }

    private func encrypt(_ framer: NWProtocolFramer.Instance) -> Int {
        guard let options = framer.options[Self.key] as? NWProtocolTLS.Options, (try? framer.prependApplicationProtocol(options: options)) != nil else { return fail(framer) }
        isDone = true
        framer.passThroughOutput()
        framer.passThroughInput()
        framer.markReady()
        return 0
    }

    private func fail(_ framer: NWProtocolFramer.Instance) -> Int {
        isDone = true
        framer.markFailed(error: .posix(.EPROTONOSUPPORT))
        return 0
    }
}
#endif
