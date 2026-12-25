import Foundation

/// The part of an email that holds what someone wrote.
struct MailPart: Equatable, Sendable {
    /// What the server calls it, such as "1.2".
    var section: String
    var isHTML: Bool
    var charset: String
    var encoding: String
    /// Whether lines that end in a space go on in the next one.
    var isFlowed: Bool
    var size: Int

    /// The server never sends more than this of one part. HTML can be mostly
    /// markup.
    var limit: Int { isHTML ? 1 << 18 : 1 << 16 }

    /// Picks from what the server lists as an email's structure. Attachments
    /// are left out, and plain text wins over the same in HTML.
    init?(_ structure: IMAPValue) {
        guard let part = Self.find(in: structure, at: []) else { return nil }
        self = part
    }

    private init(section: String, isHTML: Bool, charset: String, encoding: String, isFlowed: Bool, size: Int) {
        (self.section, self.isHTML, self.charset, self.encoding, self.isFlowed, self.size) = (section, isHTML, charset, encoding, isFlowed, size)
    }

    private var isEmpty: Bool { size <= 2 }

    private static func find(in value: IMAPValue, at path: [Int]) -> MailPart? {
        guard let fields = value.list, let first = fields.first else { return nil }
        if first.list != nil {
            let children = fields.prefix { $0.list != nil }
            let found = children.enumerated().compactMap { find(in: $1, at: path + [$0 + 1]) }.filter { !$0.isEmpty }
            let isChoice = fields.dropFirst(children.count).first?.string?.lowercased() == "alternative"
            return (isChoice ? found.first { !$0.isHTML } : nil) ?? found.first
        }
        guard fields.count >= 7, first.string?.lowercased() == "text", let kind = fields[1].string?.lowercased(), ["plain", "html"].contains(kind),
              !fields.dropFirst(8).contains(where: { $0.list?.first?.string?.lowercased() == "attachment" }) else { return nil }
        let settings = fields[2].list ?? []
        func setting(_ name: String) -> String {
            stride(from: 0, to: settings.count - 1, by: 2).first { settings[$0].string?.lowercased() == name }.flatMap { settings[$0 + 1].string?.lowercased() } ?? ""
        }
        return MailPart(section: path.isEmpty ? "1" : path.map(String.init).joined(separator: "."), isHTML: kind == "html", charset: setting("charset"),
                        encoding: fields[5].string?.lowercased() ?? "", isFlowed: setting("format") == "flowed", size: fields[6].string.flatMap(Int.init) ?? 0)
    }

    /// What someone wrote in it, or nil if that's nothing.
    func text(_ bytes: [UInt8]) -> String? {
        let text = MailText.string(MailBody.decode(bytes, encoding), charset: charset)
        return MailBody.written(isHTML ? MailBody.plain(html: text) : text, isFlowed: isFlowed && !isHTML)
    }
}

/// Turns what an email holds into what its sender wrote.
enum MailBody {
    /// More characters than this are cut off. That's about four pages.
    static let longest = 10_000

    static func decode(_ bytes: [UInt8], _ encoding: String) -> [UInt8] {
        switch encoding {
        case "base64":
            // It can end anywhere, because only the beginning was asked for.
            let letters = bytes.filter { $0 > 32 && $0 != UInt8(ascii: "=") }
            let whole = letters.count % 4 == 1 ? letters.dropLast() : letters[...]
            return Data(base64Encoded: Data(whole + Array(repeating: UInt8(ascii: "="), count: (4 - whole.count % 4) % 4))).map(Array.init) ?? []
        case "quoted-printable":
            var result: [UInt8] = [], index = 0
            result.reserveCapacity(bytes.count)
            while index < bytes.count {
                guard bytes[index] == UInt8(ascii: "=") else {
                    result.append(bytes[index])
                    index += 1
                    continue
                }
                if index + 2 < bytes.count, let value = UInt8(String(decoding: bytes[(index + 1)...(index + 2)], as: UTF8.self), radix: 16) {
                    result.append(value)
                    index += 3
                } else if let end = bytes[index...].prefix(80).firstIndex(of: 10) {
                    // The line goes on.
                    index = end + 1
                } else {
                    index += 1
                }
            }
            return result
        default: return bytes
        }
    }

    // MARK: HTML

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ",
        "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß",
        "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "aring": "å", "aelig": "æ", "ccedil": "ç",
        "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë", "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï", "ntilde": "ñ",
        "ograve": "ò", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "oslash": "ø", "ugrave": "ù", "uacute": "ú", "ucirc": "û",
        "Agrave": "À", "Aacute": "Á", "Aring": "Å", "AElig": "Æ", "Ccedil": "Ç", "Egrave": "È", "Eacute": "É", "Oslash": "Ø", "Ntilde": "Ñ",
        "hellip": "…", "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„",
        "laquo": "«", "raquo": "»", "bull": "•", "middot": "·", "euro": "€", "pound": "£", "copy": "©", "reg": "®", "trade": "™", "deg": "°",
        "times": "×", "sect": "§", "iexcl": "¡", "iquest": "¿", "shy": "", "zwnj": "", "zwj": "\u{200D}",
    ]
    private static let lines: Set = ["br", "div", "tr", "table", "ul", "ol", "hr", "section", "article", "header", "footer", "address", "pre", "dt", "dd"]
    private static let paragraphs: Set = ["p", "h1", "h2", "h3", "h4", "h5", "h6"]

    /// The words, without anything that would have to be loaded. A quote
    /// becomes a single ">".
    static func plain(html: String) -> String {
        let source = Array(html.unicodeScalars)
        var result = String.UnicodeScalarView(), index = 0, quotes = 0, breaks = 0, needsSpace = false, isTight = false

        func write(_ scalars: some Sequence<UnicodeScalar>) {
            guard quotes == 0 else { return }
            for scalar in scalars {
                if scalar.properties.isWhitespace {
                    needsSpace = true
                    continue
                }
                if !result.isEmpty {
                    if breaks > 0 { result.append(contentsOf: String(repeating: "\n", count: breaks).unicodeScalars) } else if needsSpace { result.append(" ") }
                }
                (breaks, needsSpace) = (0, false)
                result.append(scalar)
            }
        }
        func find(_ text: String, from start: Int) -> Int? {
            let wanted = Array(text.unicodeScalars)
            var position = start
            while position + wanted.count <= source.count {
                if source[position] == wanted[0], (0..<wanted.count).allSatisfy({ source[position + $0].properties.lowercaseMapping.unicodeScalars.first == wanted[$0] }) { return position }
                position += 1
            }
            return nil
        }

        while index < source.count {
            let scalar = source[index]
            if scalar == "&" {
                let name = source[(index + 1)...].prefix(10).prefix { $0.isASCII && ($0.properties.isAlphabetic || $0 == "#" || ("0"..."9").contains($0)) }
                if let text = entity(name) {
                    write(text.unicodeScalars)
                    index += name.count + 1
                    if index < source.count, source[index] == ";" { index += 1 }
                    continue
                }
            }
            guard scalar == "<", index + 1 < source.count, source[index + 1].properties.isAlphabetic || ["/", "!", "?"].contains(source[index + 1]) else {
                write(CollectionOfOne(scalar))
                index += 1
                continue
            }
            if source[index...].starts(with: "<!--".unicodeScalars) {
                index = find("-->", from: index + 4).map { $0 + 3 } ?? source.count
                continue
            }
            // The rest was cut off.
            guard let end = source[index...].firstIndex(of: ">") else { break }
            let isEnd = source[index + 1] == "/"
            let tag = source[(index + (isEnd ? 2 : 1))..<end]
            let name = String(String.UnicodeScalarView(tag.prefix { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0)) })).lowercased()
            index = end + 1
            switch name {
            case "script", "style", "title":
                if !isEnd { index = find("</\(name)", from: index) ?? source.count }
            case "blockquote" where isEnd: quotes = max(quotes - 1, 0)
            case "blockquote":
                breaks = max(breaks, 1)
                write(">".unicodeScalars)
                quotes += 1
            case "li" where !isEnd:
                breaks = max(breaks, 1)
                write("- ".unicodeScalars)
            case "td", "th": needsSpace = true
            case _ where paragraphs.contains(name):
                // Outlook makes every line a paragraph.
                if !isEnd { isTight = String(String.UnicodeScalarView(tag.prefix(200))).contains("MsoNormal") }
                breaks = isEnd && !isTight ? 2 : max(breaks, 1)
            case "br": breaks = min(breaks + 1, 2)
            case _ where lines.contains(name): breaks = max(breaks, 1)
            default: break
            }
            if name == "blockquote" { breaks = max(breaks, 1) }
        }
        return String(result)
    }

    private static func entity(_ name: ArraySlice<UnicodeScalar>) -> String? {
        let name = String(String.UnicodeScalarView(name))
        guard name.hasPrefix("#") else { return entities[name] }
        let digits = name.dropFirst(), number = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return number.flatMap(UnicodeScalar.init).map { String($0) }
    }

    // MARK: What is new in it

    /// Leaves out the emails it answers, which are in the history themselves,
    /// and the signature. An email with nothing else, such as a forwarded one,
    /// stays whole.
    static func written(_ text: String, isFlowed: Bool = false) -> String? {
        var lines = clean(text).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if isFlowed { lines = flow(lines) }
        return shorten(new(in: lines)) ?? shorten(lines.filter { $0 != ">" })
    }

    private static func clean(_ text: String) -> String {
        let invisible: Set<UnicodeScalar> = ["\0", "\u{AD}", "\u{34F}", "\u{200B}", "\u{FEFF}", "\u{FFFC}"]
        return String(String.UnicodeScalarView(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars.filter { !invisible.contains($0) }))
    }

    private static func flow(_ lines: [String]) -> [String] {
        var result: [String] = [], goesOn = false
        for line in lines {
            let isQuote = line.hasPrefix(">")
            if goesOn, !isQuote, line != "-- ", let last = result.popLast() { result.append(last + line) } else { result.append(line) }
            goesOn = line.hasSuffix(" ") && line != "-- " && !isQuote
        }
        return result
    }

    private static let dividers = ["original message", "ursprüngliche nachricht", "originalnachricht", "message d'origine", "message d’origine", "mensaje original"]
    private static let forwarded = ["forwarded message", "weitergeleitete nachricht", "message transféré", "mensaje reenviado"]
    private static let senders = ["from:", "von:", "de:"], dates = ["sent:", "date:", "gesendet:", "datum:", "envoyé", "enviado", "fecha:"]

    private static func new(in lines: [String]) -> [String] {
        var result: [String] = [], isForwarded = false
        /// Takes back "On 1 December, Owen wrote:", which can be two lines.
        func dropIntroduction() {
            while result.last?.allSatisfy(\.isWhitespace) == true { result.removeLast() }
            guard let last = result.last?.trimmingCharacters(in: .whitespaces), last.hasSuffix(":") else { return }
            let isStart = { (line: String) in ["On ", "Am ", "Le ", "El ", "Il ", "Op "].contains { line.hasPrefix($0) } }
            if !isStart(last), result.count > 1, isStart(result[result.count - 2]) {
                result.removeLast(2)
            } else if isStart(last) || last.contains("@") || last.contains(where: \.isNumber) {
                result.removeLast()
            }
        }
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces), lower = trimmed.lowercased()
            if trimmed.hasPrefix(">") {
                dropIntroduction()
                continue
            }
            if line == "-- " || trimmed == "--" { break }
            if trimmed.hasPrefix("---"), dividers.contains(where: lower.contains) { break }
            // Outlook puts the head of the email it answers above it.
            if forwarded.contains(where: lower.contains) { isForwarded = true }
            if !isForwarded, senders.contains(where: lower.hasPrefix), lines[(index + 1)...].prefix(3).contains(where: { next in dates.contains { next.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix($0) } }) {
                if let last = result.last, last.count > 4, last.allSatisfy({ $0 == "_" }) { result.removeLast() }
                break
            }
            result.append(line)
        }
        return result
    }

    private static func shorten(_ lines: [String]) -> String? {
        var kept: [String] = []
        for line in lines {
            var line = line[...]
            while line.last?.isWhitespace == true { line = line.dropLast() }
            if line.isEmpty, kept.last?.isEmpty ?? true { continue }
            kept.append(String(line))
        }
        while kept.last?.isEmpty == true { kept.removeLast() }
        let text = kept.joined(separator: "\n")
        guard let end = text.index(text.startIndex, offsetBy: longest, limitedBy: text.endIndex), end < text.endIndex else { return text.isEmpty ? nil : text }
        return text[..<end] + "…"
    }
}
