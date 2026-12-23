import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum LinkedInError: Error, Equatable, Sendable {
    /// The token is wrong, has expired or was revoked.
    case tokenRefused
    /// The token works, but wasn't made for reading your data.
    case notAllowed
    case offline
    /// LinkedIn has a problem, or wants fewer requests.
    case busy
    /// LinkedIn said no to something else. Carries what it said.
    case failed(String)
    /// LinkedIn said something that isn't what it documents.
    case unexpected
}

/// Whatever LinkedIn sends. It documents few of the fields, and leaves some out.
enum LinkedInValue: Decodable, Equatable {
    case text(String)
    case number(Double)
    case bool(Bool)
    case list([LinkedInValue])
    case fields([String: LinkedInValue])
    case nothing

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) { self = .text(value) }
        else if let value = try? container.decode([String: LinkedInValue].self) { self = .fields(value) }
        else if let value = try? container.decode([LinkedInValue].self) { self = .list(value) }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else { self = .nothing }
    }

    subscript(key: String) -> LinkedInValue? { if case let .fields(fields) = self { fields[key] } else { nil } }
    var list: [LinkedInValue] { if case let .list(values) = self { values } else { [] } }
    var number: Double? { if case let .number(value) = self { value } else { nil } }

    /// Nil when there is nothing in it, or LinkedIn says it couldn't read it.
    var text: String? {
        guard case let .text(value) = self else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text == "Unable_to_process_this_field." ? nil : text
    }
}

/// LinkedIn's Member Data Portability API, which hands members in the EEA and
/// Switzerland their own data. It can only read:
/// https://learn.microsoft.com/en-us/linkedin/dma/member-data-portability/member-data-portability-member
struct LinkedInClient: Sendable {
    typealias Send = @Sendable (URLRequest) async throws -> (data: Data, status: Int)

    /// The kinds of data the app asks for.
    enum Domain: String { case profile = "PROFILE", connections = "CONNECTIONS", inbox = "INBOX" }

    /// The most changes LinkedIn returns at once.
    static let changesAtOnce = 50
    /// LinkedIn keeps changes this long.
    static let changesLast: TimeInterval = 28 * 86400
    private static let mostPages = 2000

    let token: String
    let send: Send
    var pause = Duration.seconds(2)

    /// Keeps nothing on disk, where a cache would hold messages unencrypted.
    static let live: Send = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        return { request in
            do {
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse else { throw LinkedInError.unexpected }
                return (data, response.statusCode)
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                throw LinkedInError.offline
            }
        }
    }()

    /// Who the token belongs to. Nil until LinkedIn has started collecting,
    /// which can take minutes after a token was made.
    func member() async throws -> String? {
        if let member = try await registered() { return member }
        // LinkedIn normally starts by itself. This helps if it didn't, and
        // failing says nothing about the token.
        do { _ = try await request("memberAuthorizations", [:], body: Data("{}".utf8)) } catch LinkedInError.failed, LinkedInError.busy, LinkedInError.notAllowed { return nil }
        return try await registered()
    }

    private func registered() async throws -> String? {
        try await get("memberAuthorizations", ["q": "memberAndApplication"])?["elements"]?.list.first?["memberComplianceAuthorizationKey"]?["member"]?.text
    }

    /// Everything of one kind, or nothing while LinkedIn is still collecting it.
    func snapshot(_ domain: Domain) async throws -> [LinkedInValue] {
        var rows: [LinkedInValue] = []
        // LinkedIn's own count of the pages can be wrong.
        for page in 0..<Self.mostPages {
            try Task.checkCancellation()
            guard let answer = try await get("memberSnapshotData", ["q": "criteria", "domain": domain.rawValue, "start": "\(page)"]) else { break }
            guard let elements = answer["elements"] else { throw LinkedInError.unexpected }
            let found = elements.list.flatMap { $0["snapshotData"]?.list ?? [] }
            if found.isEmpty { break }
            rows += found
        }
        return rows
    }

    /// What happened since a time in milliseconds, including that moment.
    func changes(since start: Int) async throws -> [LinkedInValue] {
        try await get("memberChangeLogs", ["q": "memberAndApplication", "count": "\(Self.changesAtOnce)", "startTime": "\(start)"])?["elements"]?.list ?? []
    }

    /// A picture from LinkedIn's file server, which must not get the token.
    func picture(_ url: URL) async throws -> Data? {
        let (data, status) = try await send(URLRequest(url: url))
        return status == 200 ? data : nil
    }

    private func get(_ path: String, _ query: [String: String]) async throws -> LinkedInValue? {
        var tries = 0
        while true {
            do { return try await request(path, query) } catch LinkedInError.busy where tries < 2 {
                tries += 1
                try await Task.sleep(for: pause * tries)
            }
        }
    }

    /// Nil when LinkedIn has no such data. That is also how a list ends, and
    /// what it says about everything until it has started collecting.
    private func request(_ path: String, _ query: [String: String], body: Data? = nil) async throws -> LinkedInValue? {
        var address = URLComponents()
        (address.scheme, address.host, address.path) = ("https", "api.linkedin.com", "/rest/\(path)")
        if !query.isEmpty { address.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = address.url else { throw LinkedInError.unexpected }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // The only version that works.
        request.setValue("202312", forHTTPHeaderField: "Linkedin-Version")
        request.setValue("2.0.0", forHTTPHeaderField: "X-Restli-Protocol-Version")
        if let body {
            (request.httpMethod, request.httpBody) = ("POST", body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, status) = try await send(request)
        let answer = try? JSONDecoder().decode(LinkedInValue.self, from: data)
        switch status {
        case 200..<300:
            if body != nil { return nil }
            guard let answer else { throw LinkedInError.unexpected }
            return answer
        case 401: throw LinkedInError.tokenRefused
        case 403: throw LinkedInError.notAllowed
        case 404: return nil
        case 429, 500...: throw LinkedInError.busy
        default: throw LinkedInError.failed(answer?["message"]?.text ?? "Error \(status)")
        }
    }
}
