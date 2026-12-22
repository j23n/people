import Crypto
import Foundation

/// Identifiers that come out the same wherever the same thing is imported.
public enum StableID {
    public static func make(_ parts: String...) -> String {
        // The lengths keep ("ab", "c") and ("a", "bc") apart.
        let joined = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return Data(SHA256.hash(data: Data(joined.utf8)).prefix(16)).hex
    }
}
