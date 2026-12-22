import Foundation
import PeopleKit

/// Reads phone and FaceTime calls from the call history macOS keeps. iPhone
/// calls are only in there when iCloud shares them with the Mac.
public struct CallsReader {
    public static var defaultPath: String { NSHomeDirectory() + "/Library/Application Support/CallHistoryDB/CallHistory.storedata" }

    private let db: Database
    private let region: String

    public init(path: String = defaultPath, region: String) throws {
        db = try Database(path: path, readOnly: true)
        self.region = region
        guard try db.columns(of: "ZCALLRECORD").isSuperset(of: ["ZDATE", "ZDURATION", "ZADDRESS", "ZORIGINATED", "ZANSWERED", "ZCALLTYPE", "ZUNIQUE_ID"]) else {
            throw ImportProblem.unreadable("Calls")
        }
    }

    public func calls() throws -> [HistoryItem] {
        let provider = try db.columns(of: "ZCALLRECORD").contains("ZSERVICE_PROVIDER") ? "ZSERVICE_PROVIDER" : "NULL"
        return try db.query("SELECT ZUNIQUE_ID, ZDATE, ZDURATION, ZADDRESS, ZORIGINATED, ZANSWERED, ZCALLTYPE, \(provider) FROM ZCALLRECORD ORDER BY ZDATE") { row -> HistoryItem? in
            // Other apps can add their calls here too. Those have their own sources.
            if let provider = row.optionalString(7), !provider.hasPrefix("com.apple.") { return nil }
            // The address is stored as text in some versions and as data in others.
            let address = row.optionalString(3) ?? String(decoding: row.data(3), as: UTF8.self)
            guard let identity = Identity(address, region: region) else { return nil }
            let outgoing = row.bool(4), duration = row.double(2)
            let channel: Channel = switch row.int(6) { case 8: .facetime; case 16: .facetimeAudio; default: .phone }
            let missed = duration < 1 && (outgoing || !row.bool(5))
            return HistoryItem(
                id: StableID.make("calls", row.optionalString(0) ?? "\(row.double(1)) \(address)"), channel: channel,
                direction: outgoing ? .outgoing : .incoming, date: Date(timeIntervalSinceReferenceDate: row.double(1)),
                participants: [identity], duration: missed ? nil : duration, missed: missed
            )
        }.compactMap { $0 }
    }
}
