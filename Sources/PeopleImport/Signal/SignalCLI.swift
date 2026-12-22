#if os(macOS) || os(Linux)
import Foundation

/// Runs signal-cli, the unofficial tool that acts as one more linked device:
/// https://github.com/AsamK/signal-cli
///
/// It only ever reads here. Its keys live in a folder of the app's own, so a
/// signal-cli someone already uses for something else stays untouched.
public struct SignalCLI: Sendable {
    /// The one from `Scripts/signal-cli/install.sh`, which also reads the calls you make.
    static let ownBuild = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/opt/people-signal-cli/bin/signal-cli")
    /// After that, where Homebrew puts it on Apple silicon, and on Intel.
    static let places = [ownBuild.path, "/opt/homebrew/bin/signal-cli", "/usr/local/bin/signal-cli"]
    /// Signal turns away releases that are much older than this.
    static let goodFor: TimeInterval = 80 * 86400

    let executable: URL
    let dataFolder: URL

    public static func find() -> URL? {
        places.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// When the installed release came out, which Homebrew and the script note next to it.
    var releasedAt: Date? {
        struct Receipt: Decodable { var source_modified_time: Double? }
        let version = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: version.appendingPathComponent("INSTALL_RECEIPT.json")),
              let time = try? JSONDecoder().decode(Receipt.self, from: data).source_modified_time, time > 0 else { return nil }
        return Date(timeIntervalSince1970: time)
    }

    // MARK: Commands

    /// Waits for the phone to scan the code. `show` gets what the code says.
    func link(name: String, show: @escaping @Sendable (String) -> Void) async throws {
        // Its own limit is two minutes.
        try await run(["link", "-n", name], idleLimit: 180) { line in
            let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("sgnl://") { show(text) }
        }
    }

    func accounts() async throws -> [SignalAccount] { try await list("listAccounts") }
    func contacts() async throws -> [SignalContact] { try await list("listContacts", "--all-recipients") }
    func groups() async throws -> [SignalGroup] { try await list("listGroups") }

    /// Hands over everything new since the last time, oldest first.
    func receive(_ body: @escaping @Sendable (SignalReceived) throws -> Void) async throws {
        // A changed safety number would otherwise hold that person's messages
        // back until someone approves it here. Signal on the phone warns about
        // those, and nothing is ever sent from here.
        try await run(["-o", "json", "--trust-new-identities", "always", "receive", "--timeout", "10",
                       "--ignore-attachments", "--ignore-stories", "--ignore-avatars", "--ignore-stickers"]) { line in
            // Something new and unknown mustn't stop the messages after it.
            guard let received = try? JSONDecoder().decode(SignalReceived.self, from: line) else { return }
            try body(received)
        }
    }

    private func list<T: Decodable & Sendable>(_ command: String...) async throws -> [T] {
        let output = Output()
        try await run(["-o", "json"] + command) { output.append($0) }
        guard let result = try? JSONDecoder().decode([T].self, from: output.data) else { throw SignalError.failed("\(command[0]) made no sense") }
        return result
    }

    // MARK: Running it

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = Data()
        var data: Data { lock.withLock { stored } }
        func append(_ more: Data) { lock.withLock { stored.append(more) } }
    }

    /// Calls `onLine` for each line of output, in order. Stops signal-cli when
    /// the task is cancelled, `onLine` fails, or nothing comes for too long.
    private func run(_ arguments: [String], idleLimit: TimeInterval = 120, onLine: @escaping @Sendable (Data) throws -> Void) async throws {
        try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = executable
        process.arguments = ["--data-dir", dataFolder.path] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        let running = Running(process)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try Self.follow(running, output, errors, idleLimit, onLine) })
                }
            }
        } onCancel: { running.stop() }
    }

    /// Starting and stopping can come from different threads.
    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var isStopped = false
        private var hasStarted = false

        init(_ process: Process) { self.process = process }

        func start() throws {
            try lock.withLock {
                if isStopped { throw CancellationError() }
                do { try process.run() } catch { throw SignalError.notInstalled }
                hasStarted = true
            }
        }

        func stop() {
            lock.withLock {
                isStopped = true
                guard hasStarted, process.isRunning else { return }
                process.terminate()
            }
            // Depending on the thread it was started from, it may never get
            // that. Everything it was handed is on disk by then.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [self] in
                lock.withLock { if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) } }
            }
        }

        var wasStopped: Bool { lock.withLock { isStopped } }

        func wait() -> Int32 {
            process.waitUntilExit()
            return process.terminationStatus
        }
    }

    private static func follow(_ running: Running, _ output: Pipe, _ errors: Pipe, _ idleLimit: TimeInterval, _ onLine: (Data) throws -> Void) throws {
        try running.start()
        // Both have to be read all the time, or signal-cli stops when one is full.
        let complaints = Output(), allRead = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            while case let data = errors.fileHandleForReading.availableData, !data.isEmpty { complaints.append(data) }
            allRead.signal()
        }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        let idle = Output()
        timer.setEventHandler {
            idle.append(Data([1]))
            running.stop()
        }
        timer.schedule(deadline: .now() + idleLimit)
        timer.resume()
        defer { timer.cancel() }

        var lines = LineSplitter()
        do {
            while case let data = output.fileHandleForReading.availableData, !data.isEmpty {
                timer.schedule(deadline: .now() + idleLimit)
                try lines.add(data, onLine)
            }
            try lines.finish(onLine)
        } catch {
            running.stop()
            _ = running.wait()
            throw error
        }
        let status = running.wait()
        allRead.wait()
        if !idle.data.isEmpty { throw SignalError.unreachable }
        if running.wasStopped { throw CancellationError() }
        if status != 0 { throw problem(status, String(decoding: complaints.data, as: UTF8.self)) }
    }

    /// signal-cli only says what is wrong in words.
    static func problem(_ status: Int32, _ text: String) -> SignalError {
        func says(_ phrases: String...) -> Bool { phrases.contains { text.localizedCaseInsensitiveContains($0) } }
        if says("too old for the Signal-Server", "DeprecatedVersion", "[499]") { return .outdated }
        if says("is not registered", "No local users found", "Authorization failed", "[401]", "[403]", "relinking required") { return .notLinked }
        if says("Link request timed out") { return .codeExpired }
        // Its own code for trouble with the server or the connection.
        if status == 3 || says("UnknownHost", "ConnectException", "Connection closed", "Failed to connect", "NoRouteToHost", "timed out") { return .unreachable }
        let last = text.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) }
        return .failed(last ?? "It stopped with code \(status)")
    }
}
#endif
