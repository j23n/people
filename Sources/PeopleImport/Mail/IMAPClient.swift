import Foundation

struct MailFolder: Equatable, Sendable {
    /// As the server spells it, which is how it wants to hear it.
    var name: String
    var delimiter: String?
    /// Such as `\sent`, in lower case.
    var flags: Set<String>
}

/// Speaks the little IMAP that reading emails takes. Folders are opened
/// read-only and emails are peeked at, so nothing in the mailbox changes, not
/// even which emails count as read.
actor IMAPClient {
    /// More than any answer to what is asked here.
    static let largestAnswer = 32 << 20
    static let textsAtOnce = 50
    static let headerFields = "LIST-ID LIST-POST LIST-UNSUBSCRIBE PRECEDENCE AUTO-SUBMITTED"

    private let transport: any MailTransport
    private var buffer: [UInt8] = []
    private var position = 0
    private var commands = 0
    private var capabilities: Set<String> = []

    init(_ transport: any MailTransport) { self.transport = transport }

    /// Whether the server is Gmail, which says what each email is labelled.
    var hasLabels: Bool { capabilities.contains("X-GM-EXT-1") }

    // MARK: Commands

    func signIn(username: String, password: String) async throws {
        try await transport.open()
        let greeting = String(decoding: try await answer(), as: UTF8.self).uppercased()
        guard greeting.hasPrefix("* OK") else { throw greeting.hasPrefix("* BYE") ? MailError.refused(Self.words(greeting)) : .unexpected }
        try await readCapabilities()
        do {
            if capabilities.contains("AUTH=PLAIN") {
                try await send("AUTHENTICATE PLAIN", then: [Data(Data("\0\(username)\0\(password)".utf8).base64EncodedString().utf8)])
            } else if capabilities.contains("LOGINDISABLED") {
                throw MailError.needsOtherSignIn
            } else {
                // Sent by length, so no character needs special treatment.
                try await send("LOGIN {\(username.utf8.count)}", then: [Data("\(username) {\(password.utf8.count)}".utf8), Data(password.utf8)])
            }
        } catch let MailError.refused(text) {
            let isTemporary = ["[UNAVAILABLE]", "[INUSE]", "[LIMIT]", "[SERVERBUG]"].contains { text.uppercased().contains($0) }
            throw isTemporary ? MailError.refused(Self.words(text)) : .signInRefused(Self.words(text))
        }
        // There can be more once signed in.
        try await readCapabilities()
    }

    func signOut() async {
        _ = try? await send("LOGOUT")
        transport.close()
    }

    nonisolated func hangUp() { transport.close() }

    func folders() async throws -> [MailFolder] {
        let marksUse = capabilities.isSuperset(of: ["SPECIAL-USE", "LIST-EXTENDED"])
        return try await send("LIST \"\" \"*\"" + (marksUse ? " RETURN (SPECIAL-USE)" : "")).compactMap { line in
            guard let values = try Self.values(line, of: "LIST"), values.count >= 5, let flags = values[2].list, let name = values[4].string else { return nil }
            return MailFolder(name: name, delimiter: values[3].string, flags: Set(flags.compactMap { $0.word?.lowercased() }))
        }
    }

    /// Opens a folder for reading only.
    func open(_ folder: MailFolder) async throws -> (validity: Int, next: Int?) {
        let name = folder.name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        guard !name.contains(where: \.isNewline) else { throw MailError.refused(folder.name) }
        let lines = try await send("EXAMINE \"\(name)\"").map { String(decoding: $0, as: UTF8.self) }
        func number(_ code: String) -> Int? {
            lines.lazy.compactMap { line in
                line.range(of: "[\(code) ", options: .caseInsensitive).flatMap { Int(line[$0.upperBound...].prefix(while: \.isNumber)) }
            }.first
        }
        return (number("UIDVALIDITY") ?? 0, number("UIDNEXT"))
    }

    /// The numbers of the emails that match, lowest first.
    func search(_ condition: String) async throws -> [Int] {
        try await send("UID SEARCH \(condition)").flatMap { line in
            try Self.values(line, of: "SEARCH")?.dropFirst(2).compactMap { $0.word.flatMap(Int.init) } ?? []
        }.sorted()
    }

    func headers(_ numbers: ArraySlice<Int>) async throws -> [MailHeader] {
        try await fetch("FLAGS INTERNALDATE \(hasLabels ? "X-GM-LABELS " : "")ENVELOPE BODY.PEEK[HEADER.FIELDS (\(Self.headerFields))]", of: numbers).compactMap(MailHeader.init)
    }

    /// What the emails say, by number. Those that say nothing are left out.
    /// Attachments are never asked for.
    func texts(_ numbers: [Int]) async throws -> [Int: String] {
        var parts: [Int: MailPart] = [:]
        for fields in try await fetch("BODYSTRUCTURE", of: numbers.sorted()[...]) {
            if let number = Self.number(fields), let structure = fields.first(where: { $0.list != nil }) { parts[number] = MailPart(structure) }
        }
        var result: [Int: String] = [:]
        for (wanted, parts) in Dictionary(grouping: parts, by: { "BODY.PEEK[\($0.value.section)]<0.\($0.value.limit)>" }) {
            let numbers = parts.map(\.key).sorted()
            for first in stride(from: 0, to: numbers.count, by: Self.textsAtOnce) {
                for fields in try await fetch(wanted, of: numbers[first..<min(first + Self.textsAtOnce, numbers.count)]) {
                    guard let number = Self.number(fields), let bytes = fields.lazy.compactMap(\.bytes).first else { continue }
                    result[number] = parts.first { $0.key == number }?.value.text(bytes)
                }
            }
        }
        return result
    }

    private static func number(_ fields: [IMAPValue]) -> Int? {
        fields.firstIndex { $0.word?.uppercased() == "UID" }.flatMap { $0 + 1 < fields.count ? fields[$0 + 1].word.flatMap(Int.init) : nil }
    }

    /// The names and values that the server lists for each email.
    private func fetch(_ what: String, of numbers: ArraySlice<Int>) async throws -> [[IMAPValue]] {
        guard !numbers.isEmpty else { return [] }
        do {
            return try await send("UID FETCH \(Self.ranges(numbers)) (UID \(what))").compactMap { line in
                // One email the server can't describe properly is skipped.
                guard let values = try? Self.values(line, of: "FETCH", at: 2), values.count >= 4 else { return nil }
                return values[3].list
            }
        } catch MailError.refused where numbers.count > 1 {
            // Some servers refuse a whole request over one damaged email.
            let middle = numbers.startIndex + numbers.count / 2
            return try await fetch(what, of: numbers[..<middle]) + fetch(what, of: numbers[middle...])
        } catch MailError.refused {
            return []
        }
    }

    /// Writes 1, 2, 3, 7 as "1:3,7".
    static func ranges(_ numbers: ArraySlice<Int>) -> String {
        var result: [ClosedRange<Int>] = []
        for number in numbers {
            if let last = result.last, last.upperBound + 1 == number { result[result.count - 1] = last.lowerBound...number } else { result.append(number...number) }
        }
        return result.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound):\($0.upperBound)" }.joined(separator: ",")
    }

    // MARK: Talking to the server

    private func readCapabilities() async throws {
        for line in try await send("CAPABILITY") {
            if let values = try Self.values(line, of: "CAPABILITY") { capabilities = Set(values.compactMap { $0.word?.uppercased() }) }
        }
    }

    /// The values in a line, if it is the kind of answer asked for. Other
    /// lines can arrive at any time and may hold text that doesn't parse.
    private static func values(_ line: [UInt8], of kind: String, at index: Int = 1) throws -> [IMAPValue]? {
        let start = String(decoding: line.prefix(40), as: UTF8.self).split(separator: " ")
        guard start.count > index, start[index].uppercased() == kind else { return nil }
        return try IMAPParser.values(in: line)
    }

    /// Sends a command, and `parts` one by one when the server asks for more.
    /// Returns the lines that came before the server said it was done.
    @discardableResult
    private func send(_ command: String, then parts: [Data] = []) async throws -> [[UInt8]] {
        commands += 1
        let tag = "P\(commands)"
        var parts = parts[...], lines: [[UInt8]] = []
        try await transport.send(Data("\(tag) \(command)\r\n".utf8))
        while true {
            let line = try await answer()
            if line.first == UInt8(ascii: "+") {
                // An empty line gives up on a sign-in that wants something else.
                try await transport.send((parts.popFirst() ?? Data()) + Data("\r\n".utf8))
            } else if line.starts(with: Data("* ".utf8)) {
                lines.append(line)
            } else {
                let text = String(decoding: line, as: UTF8.self)
                guard text.hasPrefix(tag + " ") else { throw MailError.unexpected }
                let result = text.dropFirst(tag.count + 1)
                guard result.uppercased().hasPrefix("OK") else { throw MailError.refused(String(result)) }
                return lines
            }
        }
    }

    /// What a refusal says to a person, without the codes around it.
    static func words(_ answer: String) -> String {
        var text = answer[...]
        for prefix in ["* ", "NO ", "BAD ", "BYE "] where text.uppercased().hasPrefix(prefix) { text = text.dropFirst(prefix.count) }
        while text.hasPrefix("["), let end = text.firstIndex(of: "]") { text = text[text.index(after: end)...].drop { $0 == " " } }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The next line, with any literals that belong to it.
    private func answer() async throws -> [UInt8] {
        var result: [UInt8] = []
        while true {
            let line = try await readLine()
            result += line
            guard line.last == UInt8(ascii: "}"), let start = line.lastIndex(of: UInt8(ascii: "{")),
                  let count = Int(String(decoding: line[(start + 1)..<(line.count - 1)], as: UTF8.self)) else { return result }
            guard count >= 0, result.count + count <= Self.largestAnswer else { throw MailError.unexpected }
            result += [13, 10]
            while buffer.count - position < count { try await readMore() }
            result += buffer[position..<(position + count)]
            position += count
        }
    }

    private func readLine() async throws -> [UInt8] {
        var searched = position
        while true {
            if let end = buffer[searched...].firstIndex(of: 10) {
                let line = buffer[position..<end]
                position = end + 1
                return Array(line.last == 13 ? line.dropLast() : line)
            }
            let found = buffer.count - position
            guard found <= Self.largestAnswer else { throw MailError.unexpected }
            try await readMore()
            searched = position + found
        }
    }

    private func readMore() async throws {
        if position > 0 {
            buffer.removeFirst(position)
            position = 0
        }
        guard let data = try await transport.receive() else { throw MailError.lost }
        buffer += data
    }
}
