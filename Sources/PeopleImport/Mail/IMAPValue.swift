import Foundation

/// One piece of a server's answer.
enum IMAPValue: Equatable {
    case word(String)
    case text([UInt8])
    case list([IMAPValue])
    case none

    var list: [IMAPValue]? { if case let .list(values) = self { values } else { nil } }
    var bytes: [UInt8]? { if case let .text(bytes) = self { bytes } else { nil } }
    var word: String? { if case let .word(word) = self { word } else { nil } }

    /// The characters of a word or text. Old mail isn't always valid UTF-8.
    var string: String? {
        switch self {
        case let .word(word): word
        case let .text(bytes): String(bytes: bytes, encoding: .utf8) ?? MailText.string(bytes, charset: "windows-1252")
        case .list, .none: nil
        }
    }
}

struct IMAPParser {
    private static let deepest = 100

    private let bytes: [UInt8]
    private var position = 0
    private var depth = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    /// Every value in the line, one after the other.
    static func values(in bytes: [UInt8]) throws -> [IMAPValue] {
        var parser = IMAPParser(bytes), result: [IMAPValue] = []
        while let value = try parser.next() { result.append(value) }
        return result
    }

    private var current: UInt8? { position < bytes.count ? bytes[position] : nil }

    private mutating func next() throws -> IMAPValue? {
        while current == UInt8(ascii: " ") { position += 1 }
        switch current {
        case nil: return nil
        case UInt8(ascii: "("): return try list()
        case UInt8(ascii: "\""): return try quoted()
        case UInt8(ascii: "{"): return try literal()
        default: return try word()
        }
    }

    private mutating func list() throws -> IMAPValue {
        depth += 1
        guard depth <= Self.deepest else { throw MailError.unexpected }
        defer { depth -= 1 }
        position += 1
        var values: [IMAPValue] = []
        while true {
            while current == UInt8(ascii: " ") { position += 1 }
            if current == UInt8(ascii: ")") {
                position += 1
                return .list(values)
            }
            guard let value = try next() else { throw MailError.unexpected }
            values.append(value)
        }
    }

    private mutating func quoted() throws -> IMAPValue {
        position += 1
        var result: [UInt8] = []
        while let byte = current {
            position += 1
            if byte == UInt8(ascii: "\"") { return .text(result) }
            if byte == UInt8(ascii: "\\"), let escaped = current {
                position += 1
                result.append(escaped)
            } else {
                result.append(byte)
            }
        }
        throw MailError.unexpected
    }

    /// `{5}`, a line break, then five bytes of anything.
    private mutating func literal() throws -> IMAPValue {
        guard let end = bytes[position...].firstIndex(of: UInt8(ascii: "}")),
              let count = Int(String(decoding: bytes[(position + 1)..<end], as: UTF8.self)),
              count >= 0, count <= bytes.count - end - 3 else { throw MailError.unexpected }
        let start = end + 3
        position = start + count
        return .text(Array(bytes[start..<position]))
    }

    private mutating func word() throws -> IMAPValue {
        let start = position
        var brackets = 0
        while let byte = current {
            // BODY[HEADER.FIELDS (LIST-ID)] is one word.
            if byte == UInt8(ascii: "[") { brackets += 1 }
            if byte == UInt8(ascii: "]") { brackets -= 1 }
            if brackets <= 0, [UInt8(ascii: " "), UInt8(ascii: "("), UInt8(ascii: ")")].contains(byte) { break }
            position += 1
        }
        // A closing bracket that nothing opened.
        guard position > start else { throw MailError.unexpected }
        let word = String(decoding: bytes[start..<position], as: UTF8.self)
        return word.uppercased() == "NIL" ? .none : .word(word)
    }
}
