import Crypto
import Foundation

/// There is a database, but not the key that it was encrypted with.
public struct DatabaseKeyMissing: Error, CustomStringConvertible {
    public var description: String { "The Keychain has no key for the database that is here. A build that was signed in another way may have it." }
}

extension SecretStore {
    /// The key of the database in `file`, made before there is one.
    ///
    /// Without its key, a database can't be read, and a new key wouldn't open
    /// it. It would only hide the old one, which may still be there for a build
    /// that is signed in another way. So this throws then, and changes nothing.
    public func databaseKey(for file: URL) throws -> Data {
        let name = "database-key"
        if let key = try read(name) { return key }
        guard !FileManager.default.fileExists(atPath: file.path) else { throw DatabaseKeyMissing() }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try write(name, key)
        return key
    }
}
