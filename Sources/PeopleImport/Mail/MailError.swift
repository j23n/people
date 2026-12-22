import Foundation

public enum MailError: Error, Equatable, Sendable {
    /// The server didn't answer, or the connection was lost.
    case unreachable(String)
    /// The address or password is wrong. Carries what the server said.
    case signInRefused(String)
    /// The server only accepts its provider's own sign-in page.
    case needsOtherSignIn
    /// The server said no to something else, or is busy.
    case refused(String)
    /// The server said something that isn't IMAP.
    case unexpected
}
