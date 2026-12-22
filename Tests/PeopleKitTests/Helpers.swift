import Foundation
@testable import PeopleKit

func makeStore() throws -> PeopleStore { try PeopleStore(path: ":memory:", key: nil) }

let berlin: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
}()

func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
    berlin.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

func phone(_ number: String) -> Identity { Identity(number, region: "DE")! }

func text(_ id: String, _ who: Identity, _ text: String, at date: Date, outgoing: Bool = false, group: String? = nil) -> HistoryItem {
    HistoryItem(id: id, channel: .message, direction: outgoing ? .outgoing : .incoming, date: date, participants: [who], group: group, text: text)
}

/// Passes one store's waiting edits to others the way the log does.
func exchange(_ stores: [PeopleStore], number: Int) throws {
    let batches = try stores.map { ($0.device, try $0.entities.takeOutbox(limit: .max, number: number)) }
    for store in stores {
        for (device, operations) in batches where device != store.device {
            try store.entities.apply(operations, from: device, number: number)
        }
        store.didChange()
    }
}
