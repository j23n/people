import Foundation

public enum MailError: Error, Equatable, Sendable {
    /// This computer has no network.
    case offline
    /// No server has this name.
    case unknownServer
    /// The server doesn't answer on this port.
    case noAnswer
    /// The server answers, but won't encrypt the connection.
    case notEncrypted
    /// The server can't prove that it is who it says.
    case untrustedCertificate
    /// The program on this computer isn't the one that was signed in to.
    case certificateChanged
    /// The connection ended early.
    case lost
    /// The address or password is wrong. Carries what the server said.
    case signInRefused(String)
    /// The server only accepts its provider's own sign-in page.
    case needsOtherSignIn
    /// The server said no to something else, or is busy.
    case refused(String)
    /// The server said something that isn't IMAP.
    case unexpected
}
