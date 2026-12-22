import Foundation

/// The old ways email writes dates and letters.
enum MailText {
    static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let zones = ["EST": -5, "EDT": -4, "CST": -6, "CDT": -5, "MST": -7, "MDT": -6, "PST": -8, "PDT": -7]
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// Reads "Tue, 22 Dec 2026 13:35:00 +0100 (CET)" and "22-Dec-2026 13:35:00 +0100".
    static func date(_ text: String) -> Date? {
        var words = text.prefix { $0 != "(" }.split { $0.isWhitespace || $0 == "," }.map(String.init)
        if let first = words.first, first.contains(where: \.isLetter), !first.contains("-") { words.removeFirst() }
        if let first = words.first, first.contains("-") { words.replaceSubrange(0..<1, with: first.split(separator: "-").map(String.init)) }
        guard words.count >= 4, let day = Int(words[0]), (1...31).contains(day), let month = months.firstIndex(of: words[1].prefix(3).lowercased()),
              var year = Int(words[2]) else { return nil }
        if year < 100 { year += year < 50 ? 2000 : 1900 }
        let time = words[3].split(separator: ":").map { Int($0) ?? 0 }
        guard time.count >= 2, (1970...9999).contains(year) else { return nil }
        let zone = words.count > 4 ? words[4] : ""
        var offset = (zones[zone.uppercased()] ?? 0) * 3600
        if zone.count == 5, let digits = Int(zone.dropFirst()), "+-".contains(zone.prefix(1)) {
            offset = (digits / 100 * 3600 + digits % 100 * 60) * (zone.hasPrefix("-") ? -1 : 1)
        }
        let parts = DateComponents(year: year, month: month + 1, day: day, hour: time[0], minute: time[1], second: time.count > 2 ? time[2] : 0)
        return calendar.date(from: parts)?.addingTimeInterval(-Double(offset))
    }

    /// The way a search wants a day, such as "1-Dec-2026".
    static func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.day ?? 1)-\(months[(parts.month ?? 1) - 1].capitalized)-\(parts.year ?? 1970)"
    }

    /// Turns "=?utf-8?Q?Gr=C3=BC=C3=9Fe?=" into "Grüße", on one line.
    static func decode(_ text: String) -> String {
        var result = "", charset = "", bytes: [UInt8] = []
        func flush() {
            if !bytes.isEmpty { result += string(bytes, charset: charset) }
            bytes = []
        }
        var rest = text[...]
        while let start = rest.range(of: "=?") {
            let plain = rest[..<start.lowerBound]
            let parts = rest[start.upperBound...].split(separator: "?", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4, parts[3].hasPrefix("="), let content = content(parts[2], as: parts[1]) else {
                flush()
                result += rest[..<start.upperBound]
                rest = rest[start.upperBound...]
                continue
            }
            // Spaces between two encoded words only separate them. A letter
            // can start in one and end in the next.
            if bytes.isEmpty || !plain.allSatisfy(\.isWhitespace) {
                flush()
                result += plain
            }
            let name = parts[0].prefix { $0 != "*" }.lowercased()
            if name != charset { flush() }
            charset = name
            bytes += content
            rest = parts[3].dropFirst()
        }
        flush()
        return (result + rest).split { $0.isWhitespace || $0.unicodeScalars.allSatisfy { $0.properties.generalCategory == .control } }.joined(separator: " ")
    }

    private static func content(_ text: Substring, as encoding: Substring) -> [UInt8]? {
        switch encoding.lowercased() {
        case "b":
            let letters = text.filter { $0 != "=" }
            return Data(base64Encoded: letters + String(repeating: "=", count: (4 - letters.count % 4) % 4)).map(Array.init)
        case "q":
            var result: [UInt8] = [], bytes = Array(text.utf8)[...]
            while let byte = bytes.popFirst() {
                if byte == UInt8(ascii: "="), bytes.count >= 2, let value = UInt8(String(decoding: bytes.prefix(2), as: UTF8.self), radix: 16) {
                    result.append(value)
                    bytes = bytes.dropFirst(2)
                } else {
                    result.append(byte == UInt8(ascii: "_") ? UInt8(ascii: " ") : byte)
                }
            }
            return result
        default: return nil
        }
    }

    static func string(_ bytes: [UInt8], charset: String) -> String {
        // Foundation on Linux knows more encodings by way of NSString.
        encoding(charset).flatMap { NSString(data: Data(bytes), encoding: $0.rawValue) }.map { $0 as String } ?? String(decoding: bytes, as: UTF8.self)
    }

    private static func encoding(_ charset: String) -> String.Encoding? {
        switch charset {
        case "utf-8", "utf8", "us-ascii", "ascii": return .utf8
        // Often says Latin 1 and means the Windows version, which has more.
        case "iso-8859-1", "latin1", "windows-1252", "cp1252": return .windowsCP1252
        case "iso-8859-2": return .isoLatin2
        case "windows-1250": return .windowsCP1250
        case "windows-1251": return .windowsCP1251
        case "iso-2022-jp": return .iso2022JP
        default:
            #if canImport(Darwin)
            let known = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            return known == kCFStringEncodingInvalidId ? nil : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(known))
            #else
            return nil
            #endif
        }
    }

    /// Folder names have an encoding of their own: "Entw&APw-rfe".
    static func folderName(_ name: String) -> String {
        var result = "", rest = name[...]
        while let start = rest.firstIndex(of: "&"), let end = rest[start...].firstIndex(of: "-") {
            result += rest[..<start]
            let code = rest[rest.index(after: start)..<end].replacingOccurrences(of: ",", with: "/")
            if code.isEmpty {
                result += "&"
            } else if let data = Data(base64Encoded: code + String(repeating: "=", count: (4 - code.count % 4) % 4)) {
                result += String(data: data, encoding: .utf16BigEndian) ?? ""
            }
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }
}
