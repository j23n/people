import Foundation
import PeopleKit

/// How well recent one-to-one messages match a known person and can be read.
public struct Coverage: Sendable, Equatable {
    public var total = 0
    public var matched = 0
    public var readable = 0
    public var both = 0

    public init(store: PeopleStore, since: Date) throws {
        let graph = try store.graph()
        try store.history.forEach { item in
            guard item.channel == .message, item.group == nil, item.date >= since else { return }
            let isMatched = item.participants.contains { graph.owner(of: $0) != nil }
            let isReadable = item.text != nil || item.title != nil
            total += 1
            matched += isMatched ? 1 : 0
            readable += isReadable ? 1 : 0
            both += isMatched && isReadable ? 1 : 0
        }
    }

    public func percent(_ part: Int) -> String { total == 0 ? "none" : "\(part * 100 / total)%" }
}
