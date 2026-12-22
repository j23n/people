import Foundation

/// Reads the text out of `attributedBody`, where Messages keeps most text on
/// recent versions of macOS. The format is an old, undocumented archive, so
/// this looks only for the first string in it and gives up on anything odd.
enum TypedStream {
    static func text(in data: Data) -> String? {
        let bytes = [UInt8](data)
        guard contains(Array("streamtyped".utf8), in: bytes, from: 0, within: 20) != nil else { return nil }
        // The string's class is named first, then its type, a plus sign.
        let marker = Array("NSString".utf8)
        guard let name = contains(marker, in: bytes, from: 0, within: bytes.count),
              let type = contains([0x84, 0x01, 0x2B], in: bytes, from: name + marker.count, within: 16) else { return nil }
        var position = type + 3
        guard let length = readLength(bytes, &position), length > 0, position + length <= bytes.count else { return nil }
        return String(bytes: bytes[position..<(position + length)], encoding: .utf8)
    }

    /// Lengths below 0x80 take one byte. A marker comes before longer ones.
    private static func readLength(_ bytes: [UInt8], _ position: inout Int) -> Int? {
        guard position < bytes.count else { return nil }
        let first = bytes[position]
        position += 1
        let size: Int
        switch first {
        case 0x81: size = 2
        case 0x82: size = 4
        case 0x83: size = 8
        case ..<0x80: return Int(first)
        default: return nil
        }
        guard position + size <= bytes.count else { return nil }
        let value = bytes[position..<(position + size)].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        position += size
        return Int(exactly: value)
    }

    private static func contains(_ pattern: [UInt8], in bytes: [UInt8], from start: Int, within distance: Int) -> Int? {
        let end = min(bytes.count - pattern.count, start + distance)
        guard start <= end else { return nil }
        return (start...end).first { bytes[$0] == pattern[0] && bytes[$0..<($0 + pattern.count)].elementsEqual(pattern) }
    }
}
