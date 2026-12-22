import Foundation
import Testing
@testable import PeopleKit

@Test func exportHoldsEverything() throws {
    let store = try makeStore()
    let owen = phone("0171 2345678")
    let id = try store.addPerson(named: "Owen Achebe", identities: [owen])
    try store.edit(id) { try $0.set(Field.birthday, "--02-14") }
    try store.addNote("Likes tea; not coffee,\nmet at the harbour, looking for a flat that is close to the late train", about: id)
    try store.history.save([text("1", owen, "Hello", at: date(2026, 12, 1))])

    let card = try Export.vCards(from: store)
    #expect(card.hasPrefix("BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Owen Achebe\r\nN:Achebe;Owen;;;\r\n"))
    #expect(card.contains("TEL:+491712345678\r\n"))
    #expect(card.contains("BDAY:--02-14\r\n"))
    #expect(card.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
    #expect(card.replacingOccurrences(of: "\r\n ", with: "").contains("NOTE:Likes tea\\; not coffee\\,\\nmet at the harbour"))

    let json = try #require(try JSONSerialization.jsonObject(with: Export.json(from: store)) as? [String: Any])
    #expect((json["people"] as? [[String: Any]])?.first?["name"] as? String == "Owen Achebe")
    #expect((json["history"] as? [[String: Any]])?.first?["text"] as? String == "Hello")
}
