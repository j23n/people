import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PeopleImport
@testable import PeopleKit

private let now = Date(timeIntervalSince1970: 1_797_930_000)
/// When the made-up messages were sent, in seconds.
private let start = 1_797_800_000
private let mara = Identity(.linkedin, "mara-lindqvist"), noa = Identity(.linkedin, "noa-berg-51b")

private let picture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

/// Answers the way LinkedIn does, from what is put into it.
private final class FakeLinkedIn: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    var domains: [String: [[[String: String]]]] = [:]
    var changes: [String] = []
    var member: String? = "urn:li:person:me"
    /// Whether you are signed up yet, which can take minutes after a token was made.
    var isReady = true
    /// What to answer instead, by path or kind of data.
    var statuses: [String: Int] = [:]
    var files: [String: Data] = [:]

    var requests: [String] { lock.withLock { log.map { "\($0.httpMethod ?? "GET") \($0.url?.path.replacingOccurrences(of: "/rest/", with: "") ?? "")\(Self.query($0)["domain"].map { " \($0)" } ?? "")" } } }
    var last: URLRequest? { lock.withLock { log.last } }
    func sent(_ path: String) -> URLRequest? { lock.withLock { log.last { $0.url?.path == path } } }
    func forget() { lock.withLock { log = [] } }

    private static func query(_ request: URLRequest) -> [String: String] {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func answer(_ request: URLRequest) throws -> (data: Data, status: Int) {
        lock.withLock { log.append(request) }
        let path = request.url?.lastPathComponent ?? "", query = Self.query(request)
        if let file = files[request.url?.path ?? ""] { return (file, 200) }
        func reply(_ text: String, _ status: Int = 200) -> (data: Data, status: Int) { (Data(text.utf8), status) }
        if let status = statuses[query["domain"] ?? path] ?? statuses[path] { return reply(#"{"code":"","message":"No","status":\#(status)}"#, status) }
        if !isReady { return reply(#"{"message":"com.linkedin.restli.server.RestLiServiceException [HTTP Status:404]","status":404}"#, 404) }
        switch path {
        case "memberAuthorizations":
            if request.httpMethod == "POST" { member = "urn:li:person:me"; return reply("", 201) }
            return reply(#"{"elements":[\#(member.map { #"{"memberComplianceAuthorizationKey":{"member":"\#($0)"},"regulatedAt":1}"# } ?? "")]}"#)
        case "memberSnapshotData":
            let pages = domains[query["domain"] ?? ""] ?? [], page = Int(query["start"] ?? "") ?? 0
            guard page < pages.count else { return reply(#"{"code":"","message":"No data found for this domain and memberId.","status":404}"#, 404) }
            let rows = String(decoding: try JSONEncoder().encode(pages[page]), as: UTF8.self)
            // The total is wrong on purpose.
            return reply(#"{"paging":{"start":\#(page),"total":1},"elements":[{"snapshotDomain":"\#(query["domain"] ?? "")","snapshotData":\#(rows)}]}"#)
        case "memberChangeLogs":
            let from = Int(query["startTime"] ?? "") ?? 0
            let found = changes.filter { change in
                let time = change.range(of: #""processedAt":\d+"#, options: .regularExpression).flatMap { Int(change[$0].drop { !$0.isNumber }) }
                return time ?? 0 >= from
            }.prefix(Int(query["count"] ?? "") ?? 10)
            return reply(#"{"elements":[\#(found.joined(separator: ","))]}"#)
        default: return reply("", 404)
        }
    }
}

private func url(_ profile: String) -> String { "https://www.linkedin.com/in/\(profile)" }

private func row(_ offset: Int, _ text: String, from: String, to: [String], in conversation: String = "2-A==", _ more: [String: String] = [:]) -> [String: String] {
    let names = ["me-myself": "Me Myself", "mara-lindqvist": "Mara Lindqvist", "noa-berg-51b": "Noa Berg"]
    let dates = LinkedInRow.dates()
    return ["CONVERSATION ID": conversation, "CONVERSATION TITLE": "", "FROM": names[from] ?? "", "SENDER PROFILE URL": from.isEmpty ? "" : url(from),
            "TO": to.compactMap { names[$0] }.joined(separator: ","), "RECIPIENT PROFILE URLS": to.map(url).joined(separator: ","),
            "DATE": dates.string(from: Date(timeIntervalSince1970: Double(start + offset))), "SUBJECT": "", "CONTENT": text, "FOLDER": "INBOX",
            "ATTACHMENTS": "", "IS MESSAGE DRAFT": "No"].merging(more) { $1 }
}

private func person(_ id: String, _ profile: String, _ first: String, _ last: String) -> String {
    #"{"identity":"urn:li:person:\#(id)","identity~":{"id":"\#(id)","vanityName":"\#(profile)","localizedFirstName":"\#(first)","localizedLastName":"\#(last)"}}"#
}
private let everyone = [person("me", "me-myself", "Me", "Myself"), person("mara", "mara-lindqvist", "Mara", "Lindqvist")]

/// A change in the shape LinkedIn documents.
private func change(_ message: String, _ offset: Int, _ text: String, by author: String = "mara", in conversation: String = "2-A==", method: String = "CREATE",
                    members: [String] = everyone, at processed: Int? = nil) -> String {
    let time = start + offset
    let body = method == "DELETE" ? "{}" : """
    {"owner":"urn:li:person:me","createdAt":\(time)123,"author":"urn:li:person:\(author)","thread":"urn:li:messagingThread:\(conversation)",
    "thread~":{"membership":[\(members.joined(separator: ","))]},"content":{"format":"TEXT","fallback":"\(text)","content":{"string":"\(text)"}},"attachments":[]}
    """
    return """
    {"id":\(offset),"owner":"urn:li:person:me","actor":"urn:li:person:\(author)","resourceName":"messages","resourceId":"\(message)","method":"\(method)",
    "activityStatus":"SUCCESS","processedAt":\(processed ?? time * 1000 + 900),"activity":{},"processedActivity":\(body)}
    """
}

private struct LinkedInSetup {
    let server = FakeLinkedIn()
    let secrets = Secrets()
    let store: PeopleStore
    let importer: LinkedInImporter

    init() throws {
        store = try PeopleStore(path: ":memory:", key: nil)
        let server = server
        var importer = try LinkedInImporter(store: store, secrets: secrets) { try server.answer($0) }
        importer.pause = .zero
        self.importer = importer
        server.domains["PROFILE"] = [[["First Name": "Me", "Last Name": "Myself"]]]
    }

    /// Connects and reads, with this in the inbox.
    @discardableResult
    func read(_ rows: [[String: String]], connections: [[String: String]] = []) async throws -> Int {
        if !rows.isEmpty { server.domains["INBOX"] = [rows] }
        if !connections.isEmpty { server.domains["CONNECTIONS"] = [connections] }
        try await importer.connect(token: "token", now: now)
        return try await importer.update(now: now)
    }

    var items: [HistoryItem] { get throws { try store.db.query("SELECT \(HistoryStore.columns) FROM items ORDER BY at, id") { HistoryStore.item($0) } } }
}

struct LinkedInAccountTests {
    private let linkedIn: LinkedInSetup
    init() throws { linkedIn = try LinkedInSetup() }

    @Test func keepsATokenThatWorks() async throws {
        #expect(try linkedIn.importer.summary() == nil)
        try await linkedIn.importer.connect(token: " Bearer abc\n", now: now)
        #expect(linkedIn.secrets.values["linkedin"] == Data("abc".utf8))
        #expect(linkedIn.server.last?.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
        #expect(linkedIn.server.last?.value(forHTTPHeaderField: "Linkedin-Version") == "202312")
        #expect(linkedIn.server.last?.url?.absoluteString == "https://api.linkedin.com/rest/memberAuthorizations?q=memberAndApplication")
        #expect(try linkedIn.importer.summary() == LinkedInSummary(connectedAt: now, isPreparing: true))
    }

    @Test func refusesATokenThatDoesNot() async throws {
        await #expect(throws: LinkedInError.tokenRefused) { try await linkedIn.importer.connect(token: "two words") }
        #expect(linkedIn.server.requests.isEmpty)
        linkedIn.server.statuses["memberAuthorizations"] = 401
        await #expect(throws: LinkedInError.tokenRefused) { try await linkedIn.importer.connect(token: "old") }
        linkedIn.server.statuses["memberAuthorizations"] = 403
        await #expect(throws: LinkedInError.notAllowed) { try await linkedIn.importer.connect(token: "other") }
        #expect(linkedIn.secrets.values.isEmpty)
        #expect(try linkedIn.importer.summary() == nil)
    }

    @Test func asksLinkedInToStartCollecting() async throws {
        linkedIn.server.member = nil
        try await linkedIn.importer.connect(token: "token")
        #expect(linkedIn.server.requests == ["GET memberAuthorizations", "POST memberAuthorizations", "GET memberAuthorizations"])
        #expect(try linkedIn.importer.state()?.member == "urn:li:person:me")
    }

    @Test func waitsWhileLinkedInPrepares() async throws {
        #expect(try await linkedIn.read([]) == 0)
        #expect(try linkedIn.importer.summary()?.isPreparing == true)
        linkedIn.server.domains["INBOX"] = [[row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"])]]
        #expect(try await linkedIn.importer.update(now: now.addingTimeInterval(3600)) == 1)
        #expect(try linkedIn.importer.summary()?.isPreparing == false)
    }

    @Test func connectsBeforeLinkedInIsReady() async throws {
        linkedIn.server.isReady = false
        #expect(try await linkedIn.read([row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"])]) == 0)
        #expect(linkedIn.secrets.values["linkedin"] == Data("token".utf8))
        #expect(try linkedIn.importer.summary()?.isPreparing == true)
        // Until there is something, it looks again every time.
        linkedIn.server.isReady = true
        #expect(try await linkedIn.importer.update(now: now.addingTimeInterval(15 * 60)) == 1)
        #expect(try linkedIn.importer.state()?.member == "urn:li:person:me")
    }

    @Test func doesNotBlameTheTokenTooEarly() async throws {
        linkedIn.server.statuses = ["memberAuthorizations": 404, "memberChangeLogs": 403]
        await #expect(throws: LinkedInError.notAllowed) { try await linkedIn.read([]) }
        #expect(try linkedIn.importer.summary()?.needsToken == false)
        linkedIn.server.statuses["memberAuthorizations"] = nil
        await #expect(throws: LinkedInError.notAllowed) { try await linkedIn.importer.update(now: now) }
        #expect(try linkedIn.importer.summary()?.needsToken == true)
    }

    @Test func looksOnceAnHour() async throws {
        try await linkedIn.read([row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"])], connections: [["First Name": "Mara", "URL": url("mara-lindqvist")]])
        linkedIn.server.forget()
        try await linkedIn.importer.update(now: now.addingTimeInterval(15 * 60))
        #expect(linkedIn.server.requests.isEmpty)
        try await linkedIn.importer.update(now: now.addingTimeInterval(15 * 60), isAsked: true)
        #expect(linkedIn.server.requests == ["GET memberChangeLogs"])
        linkedIn.server.forget()
        // Everything is read again a day later.
        try await linkedIn.importer.update(now: now.addingTimeInterval(86400))
        #expect(linkedIn.server.requests == ["GET memberSnapshotData CONNECTIONS", "GET memberSnapshotData CONNECTIONS", "GET memberSnapshotData INBOX", "GET memberSnapshotData INBOX", "GET memberChangeLogs"])
    }

    @Test func asksForANewTokenOnce() async throws {
        try await linkedIn.read([row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"])])
        linkedIn.server.statuses["memberChangeLogs"] = 401
        await #expect(throws: LinkedInError.tokenRefused) { try await linkedIn.importer.update(now: now, isAsked: true) }
        #expect(try linkedIn.importer.summary()?.needsToken == true)
        linkedIn.server.forget()
        await #expect(throws: LinkedInError.tokenRefused) { try await linkedIn.importer.update(now: now, isAsked: true) }
        #expect(linkedIn.server.requests.isEmpty)
        // The same account goes on where it stopped.
        linkedIn.server.statuses = [:]
        let before = try linkedIn.importer.state()
        try await linkedIn.importer.connect(token: "new", now: now)
        #expect(try linkedIn.importer.summary()?.needsToken == false)
        #expect(try linkedIn.importer.state()?.inboxAt == before?.inboxAt)
        // Another one starts over.
        linkedIn.server.member = "urn:li:person:else"
        try await linkedIn.importer.connect(token: "other", now: now)
        #expect(try linkedIn.importer.state()?.inboxAt == nil)
    }

    @Test func onePartFailingKeepsTheRest() async throws {
        linkedIn.server.statuses["CONNECTIONS"] = 500
        await #expect(throws: LinkedInError.busy) { try await linkedIn.read([row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"])]) }
        #expect(try linkedIn.items.count == 1)
        #expect(linkedIn.server.requests.count { $0 == "GET memberSnapshotData CONNECTIONS" } == 3)
        linkedIn.server.statuses["CONNECTIONS"] = 400
        await #expect(throws: LinkedInError.failed("No")) { try await linkedIn.importer.update(now: now) }
    }

    @Test func disconnects() async throws {
        let id = try linkedIn.store.addPerson(named: "Mara Lindqvist", identities: [mara])
        let rows = [row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"])], connections = [["First Name": "Mara", "Company": "Quay Studio", "URL": url("mara-lindqvist")]]
        try await linkedIn.read(rows, connections: connections)
        #expect(try linkedIn.store.graph().person(id)?.organisation == "Quay Studio")
        try linkedIn.importer.disconnect(deletingMessages: false)
        #expect(linkedIn.secrets.values.isEmpty)
        #expect(try linkedIn.importer.summary() == nil)
        #expect(try linkedIn.items.count == 1)
        #expect(try await linkedIn.importer.update(now: now) == 0)
        try await linkedIn.read(rows, connections: connections)
        #expect(try linkedIn.items.count == 1)
        try linkedIn.importer.disconnect(deletingMessages: true)
        #expect(try linkedIn.items.isEmpty)
        #expect(try linkedIn.store.history.names().isEmpty)
        #expect(try linkedIn.store.graph().person(id)?.organisation == nil)
        #expect(try linkedIn.store.graph().person(id)?.identities == [mara])
    }
}

struct LinkedInInboxTests {
    private let linkedIn: LinkedInSetup
    init() throws { linkedIn = try LinkedInSetup() }

    @Test func savesBothSides() async throws {
        let rows = [row(60, "Yes, Friday", from: "me-myself", to: ["mara-lindqvist"]), row(0, "Lunch this week?", from: "mara-lindqvist", to: ["me-myself"])]
        #expect(try await linkedIn.read(rows) == 2)
        let items = try linkedIn.items
        #expect(items.map(\.text) == ["Lunch this week?", "Yes, Friday"])
        #expect(items.map(\.direction) == [.incoming, .outgoing])
        #expect(items.allSatisfy { $0.participants == [mara] && $0.channel == .linkedin && $0.group == nil })
        #expect(items[0].date == Date(timeIntervalSince1970: Double(start)))
        #expect(try linkedIn.store.history.names() == [mara: "Mara Lindqvist"])
        // Reading everything again adds nothing.
        #expect(try await linkedIn.importer.update(now: now.addingTimeInterval(86400)) == 0)
        #expect(try linkedIn.items == items)
        #expect(try linkedIn.importer.summary()?.messages == 2)
        #expect(try linkedIn.importer.summary()?.name == "Me Myself")
    }

    @Test func readsEveryPage() async throws {
        linkedIn.server.domains["INBOX"] = (0..<3).map { page in (0..<40).map { row(page * 100 + $0, "Message \(page) \($0)", from: "mara-lindqvist", to: ["me-myself"]) } }
        #expect(try await linkedIn.read([]) == 120)
    }

    @Test func leavesOutWhatIsNotContact() async throws {
        try await linkedIn.read([
            row(0, "Win a prize", from: "noa-berg-51b", to: ["me-myself"], in: "2-B==", ["FOLDER": "SPAM"]),
            row(1, "Not finished", from: "me-myself", to: ["mara-lindqvist"], ["IS MESSAGE DRAFT": "Yes"]),
            row(2, #"<p class="spinmail-quill-editor__spin-break">Buy this</p>"#, from: "noa-berg-51b", to: ["me-myself"], in: "2-C=="),
            row(3, "From a closed account", from: "", to: ["me-myself"], in: "2-D=="),
            row(4, "", from: "mara-lindqvist", to: ["me-myself"]),
            row(5, "Hello", from: "mara-lindqvist", to: ["me-myself"]),
        ])
        #expect(try linkedIn.items.map(\.text) == ["Hello"])
    }

    @Test func keepsGroupsApart() async throws {
        try await linkedIn.read([
            row(0, "Welcome", from: "me-myself", to: ["mara-lindqvist", "noa-berg-51b"], ["CONVERSATION TITLE": "Reunion"]),
            row(1, "Hi all", from: "noa-berg-51b", to: ["me-myself", "mara-lindqvist"], ["CONVERSATION TITLE": "Reunion"]),
        ])
        let items = try linkedIn.items
        #expect(items.map(\.participants) == [[], [noa]])
        #expect(items.allSatisfy { $0.group == "linkedin:2-A==" && $0.title == "Reunion" })
        #expect(try linkedIn.store.history.latestDirect(until: now).isEmpty)
    }

    @Test func keepsSubjectsAndAttachments() async throws {
        try await linkedIn.read([
            row(0, "I have a question", from: "mara-lindqvist", to: ["me-myself"], ["SUBJECT": "Your talk"]),
            row(1, "", from: "mara-lindqvist", to: ["me-myself"], ["ATTACHMENTS": "https://www.linkedin.com/x"]),
        ])
        #expect(try linkedIn.items.map(\.title) == ["Your talk", "Attachment"])
    }

    @Test func respectsWhatIsLeftOut() async throws {
        try linkedIn.store.exclude(mara)
        try await linkedIn.read([row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"])])
        #expect(try linkedIn.items.isEmpty)
    }

    @Test func findsYourProfile() {
        let dates = LinkedInRow.dates()
        func own(_ rows: [[String: String]], name: String? = nil, connections: Set<String> = []) -> String? {
            LinkedInRow.own(in: rows.compactMap { LinkedInRow(.fields($0.mapValues { .text($0) }), dates: dates) }, name: name, connections: connections)
        }
        let received = row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"]), sent = row(1, "Hi", from: "me-myself", to: ["mara-lindqvist"])
        // By your name, by not being a connection, or by only ever receiving.
        #expect(own([received, sent], name: "Me Myself") == "me-myself")
        #expect(own([received, sent], connections: ["mara-lindqvist"]) == "me-myself")
        #expect(own([received]) == "me-myself")
        #expect(own([received, sent, row(2, "Hey", from: "noa-berg-51b", to: ["me-myself"], in: "2-B==")]) == "me-myself")
        #expect(own([]) == nil)
    }

    @Test func showsOnlyPeopleYouAnswered() async throws {
        try await linkedIn.read([
            row(0, "Exciting opportunity", from: "noa-berg-51b", to: ["me-myself"], in: "2-B=="),
            row(1, "Hello", from: "mara-lindqvist", to: ["me-myself"]), row(2, "Hi!", from: "me-myself", to: ["mara-lindqvist"]),
        ])
        #expect(try linkedIn.store.unnamed(now: now).map(\.name) == ["Mara Lindqvist"])
        #expect(try linkedIn.store.log(now: now).entries.map(\.name) == ["Mara Lindqvist"])
    }
}

struct LinkedInChangeTests {
    private let linkedIn: LinkedInSetup
    init() throws { linkedIn = try LinkedInSetup() }

    private func update(_ hours: Double) async throws -> Int { try await linkedIn.importer.update(now: now.addingTimeInterval(hours * 3600)) }

    @Test func addsNewMessages() async throws {
        try await linkedIn.read([row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"])])
        linkedIn.server.changes = [
            #"{"id":1,"resourceName":"socialActions/likes","method":"CREATE","processedAt":\#(start)000,"activity":{}}"#,
            change("m1", 100, "Are you there?"), change("m2", 200, "Yes", by: "me"),
        ]
        #expect(try await update(1) == 2)
        #expect(try linkedIn.items.map(\.direction) == [.incoming, .incoming, .outgoing])
        #expect(try linkedIn.items.allSatisfy { $0.participants == [mara] })
        // The last one is always handed out again.
        #expect(try await update(2) == 0)
        #expect(try linkedIn.items.count == 3)
    }

    @Test func countsAMessageOnceFromBothSources() async throws {
        linkedIn.server.changes = [change("m1", 100, "Are you there?"), change("m2", 200, "Yes", by: "me")]
        // The inbox has the second one a moment later.
        let rows = [row(100, "Are you there?", from: "mara-lindqvist", to: ["me-myself"]), row(201, "Yes", from: "me-myself", to: ["mara-lindqvist"])]
        #expect(try await linkedIn.read(rows) == 2)
        #expect(try await update(24) == 0)
        #expect(try linkedIn.items.count == 2)

        let other = try LinkedInSetup()
        other.server.changes = linkedIn.server.changes
        #expect(try await other.read([]) == 2)
        other.server.domains["INBOX"] = [rows]
        #expect(try await other.importer.update(now: now.addingTimeInterval(3600)) == 0)
        #expect(try other.items == linkedIn.items.map { item in
            var item = item
            if item.text == "Yes" { (item.id, item.date) = (try other.items[1].id, Date(timeIntervalSince1970: Double(start + 200))) }
            return item
        })
    }

    @Test func followsEditsAndDeletions() async throws {
        linkedIn.server.changes = [change("m1", 100, "Fryday?"), change("m2", 200, "Never mind")]
        try await linkedIn.read([row(0, "Hello", from: "mara-lindqvist", to: ["me-myself"])])
        linkedIn.server.changes += [change("m1", 300, "Friday?", method: "UPDATE"), change("m2", 400, "", method: "DELETE"), change("unknown", 500, "", method: "DELETE")]
        #expect(try await update(1) == 0)
        #expect(try linkedIn.items.map(\.text) == ["Hello", "Friday?"])
        #expect(try linkedIn.items[1].date == Date(timeIntervalSince1970: Double(start + 100)))
        // An inbox that still has the deleted one doesn't bring it back.
        linkedIn.server.domains["INBOX"]?[0] += [row(100, "Friday?", from: "mara-lindqvist", to: ["me-myself"]), row(200, "Never mind", from: "mara-lindqvist", to: ["me-myself"])]
        #expect(try await update(24) == 0)
        #expect(try linkedIn.items.map(\.text) == ["Hello", "Friday?"])
    }

    @Test func loadsThePhotoOfWhoeverWrote() async throws {
        func photo(_ host: String, _ asset: String) -> String {
            let sizes = [100, 400, 800].map { #"{"data":{"com.linkedin.digitalmedia.mediaartifact.StillImage":{"storageSize":{"width":\#($0)}}},"identifiers":[{"identifier":"https://\#(host)/\#(asset)/\#($0)?e=1"}]}"# }
            return #","profilePicture":{"displayImage":"urn:li:digitalmediaAsset:\#(asset)","displayImage~":{"elements":[\#(sizes.joined(separator: ","))]}}}}"#
        }
        func members(_ photo: String) -> [String] { [everyone[0], String(everyone[1].dropLast(2)) + photo] }
        linkedIn.server.files = ["/A/400": picture, "/B/400": picture]
        linkedIn.server.changes = [change("m1", 100, "Hi", members: members(photo("media.licdn.com", "A")))]
        try await linkedIn.read([])
        #expect(try linkedIn.store.photos.all().map(\.identity) == [mara])
        let request = try #require(linkedIn.server.sent("/A/400"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)

        // The same one isn't loaded again, and nothing from anywhere else.
        linkedIn.server.forget()
        linkedIn.server.changes.append(change("m2", 200, "There?", members: members(photo("media.licdn.com", "A"))))
        linkedIn.server.changes.append(change("m3", 300, "Hello?", members: members(photo("example.com", "B"))))
        _ = try await update(1)
        #expect(linkedIn.server.sent("/A/400") == nil && linkedIn.server.sent("/B/400") == nil)

        try linkedIn.importer.disconnect(deletingMessages: true)
        #expect(try linkedIn.store.photos.all().isEmpty)
    }

    @Test func waitsForTheInboxWhenPeopleAreUnknown() async throws {
        // LinkedIn doesn't always say whose identifier it is.
        let hidden = [everyone[0], #"{"identity":"urn:li:person:noa","identity~":{"message":"Unable to process this field."}}"#]
        linkedIn.server.changes = [change("m1", 100, "New here", by: "noa", in: "2-B==", members: hidden), change("m2", 200, "Still there?", by: "noa", members: hidden)]
        // In a conversation the inbox has, it doesn't matter.
        #expect(try await linkedIn.read([row(0, "Hello", from: "noa-berg-51b", to: ["me-myself"])]) == 2)
        #expect(try linkedIn.items.map(\.text) == ["Hello", "Still there?"])
        #expect(try linkedIn.items.allSatisfy { $0.participants == [noa] })
        linkedIn.server.domains["INBOX"]?[0].append(row(100, "New here", from: "noa-berg-51b", to: ["me-myself"], in: "2-B=="))
        #expect(try await update(24) == 1)
    }

    @Test func getsThroughManyAtOnce() async throws {
        // More in one moment than LinkedIn returns at once must not go round in circles.
        linkedIn.server.changes = (0..<60).map { change("a\($0)", $0, "First \($0)", at: start * 1000) } + (0..<60).map { change("b\($0)", 100 + $0, "Second \($0)") }
        #expect(try await linkedIn.read([]) == 110)
        #expect(try await update(1) == 0)
    }
}

struct LinkedInPeopleTests {
    private let linkedIn: LinkedInSetup
    init() throws { linkedIn = try LinkedInSetup() }

    private func connection(_ first: String, _ last: String, _ profile: String, company: String = "", position: String = "", email: String = "") -> [String: String] {
        ["First Name": first, "Last Name": last, "URL": url(profile), "Email Address": email, "Company": company, "Position": position, "Connected On": "23 Oct 2026"]
    }

    @Test func addsNobodyButOffersMatches() async throws {
        let id = try linkedIn.store.addPerson(named: "Mara Lindqvist")
        try await linkedIn.read([], connections: [connection("Mara", "Lindqvist", "mara-lindqvist", company: "Quay Studio", position: "Architect"), connection("Noa", "Berg", "noa-berg-51b")])
        let graph = try linkedIn.store.graph()
        #expect(graph.people.count == 1)
        #expect(graph.person(id)?.organisation == nil)
        let person = try #require(graph.person(id))
        #expect(try linkedIn.store.reviewItems() == [.knownName(mara, name: "Mara Lindqvist", person)])
        #expect(try linkedIn.importer.summary()?.connections == 2)

        // Once it is linked, the job is known too.
        try linkedIn.store.link(mara, to: id)
        try await linkedIn.importer.update(now: now.addingTimeInterval(3600))
        #expect(try linkedIn.store.graph().person(id)?.organisation == "Quay Studio")
        #expect(try linkedIn.store.graph().person(id)?.jobTitle == "Architect")
    }

    @Test func linksByAddressUnlessUnlinked() async throws {
        let email = Identity(.email, "mara@example.com"), id = try linkedIn.store.addPerson(named: "M. Lindqvist", identities: [email])
        let connections = [connection("Mara", "Lindqvist", "mara-lindqvist", email: "Mara@example.com")]
        try await linkedIn.read([], connections: connections)
        #expect(try linkedIn.store.graph().owner(of: mara) == id)
        try linkedIn.store.link(mara, to: nil)
        try await linkedIn.importer.update(now: now.addingTimeInterval(3600))
        #expect(try linkedIn.store.graph().owner(of: mara) == nil)
    }

    @Test func keepsWhatYouOrContactsSay() async throws {
        let id = try linkedIn.store.addPerson(named: "Mara Lindqvist", identities: [mara])
        try linkedIn.store.edit(id) { $0.set(Field.organisation, "Her own studio") }
        try await linkedIn.read([], connections: [connection("Mara", "Lindqvist", "mara-lindqvist", company: "Quay Studio", position: "Architect")])
        let person = try #require(try linkedIn.store.graph().person(id))
        #expect(person.organisation == "Her own studio")
        // Architect may be from another job.
        #expect(person.jobTitle == nil)
    }

    @Test func keepsJobsLinkedInStopsGiving() async throws {
        let id = try linkedIn.store.addPerson(named: "Mara Lindqvist", identities: [mara])
        try await linkedIn.read([], connections: [connection("Mara", "Lindqvist", "mara-lindqvist", company: "Quay Studio")])
        linkedIn.server.domains["CONNECTIONS"] = [[["First Name": "Mara", "Last Name": "Lindqvist", "URL": url("mara-lindqvist")]]]
        try await linkedIn.importer.update(now: now.addingTimeInterval(86400))
        #expect(try linkedIn.store.graph().person(id)?.organisation == "Quay Studio")
    }

    @Test func changesNothingWithoutNews() async throws {
        try linkedIn.store.addPerson(named: "Mara Lindqvist", identities: [mara])
        try await linkedIn.read([], connections: [connection("Mara", "Lindqvist", "mara-lindqvist", company: "Quay Studio")])
        let edits = try linkedIn.store.entities.waitingEdits
        try await linkedIn.importer.update(now: now.addingTimeInterval(86400))
        #expect(try linkedIn.store.entities.waitingEdits == edits)
    }

    @Test func readsProfileLinks() {
        #expect(Reaching.linkedInProfile("https://www.linkedin.com/in/José-Álvarez/") == "jos%c3%a9-%c3%a1lvarez")
        #expect(Reaching.linkedInProfile("https://de.linkedin.com/in/jos%C3%A9-%C3%81lvarez?x=1") == "jos%c3%a9-%c3%a1lvarez")
        #expect(Identity(.linkedin, "jos%c3%a9-%c3%a1lvarez").formatted == "josé-álvarez")
        #expect(Reaching.linkedInProfile("https://www.linkedin.com/in/ACoAABcDeF") == "ACoAABcDeF")
    }
}
