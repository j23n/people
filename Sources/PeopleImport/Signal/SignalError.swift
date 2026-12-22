import Foundation

public enum SignalError: Error, Equatable, Sendable {
    /// signal-cli isn't on this Mac.
    case notInstalled
    /// Signal no longer accepts this version of signal-cli.
    case outdated
    /// This Mac was removed under Linked devices, or never was one.
    case notLinked
    /// Nobody scanned the code in time.
    case codeExpired
    case unreachable
    /// signal-cli gave up. Carries the last thing it said.
    case failed(String)
    /// The chosen folder has no Signal export in it.
    case notAnExport
}
