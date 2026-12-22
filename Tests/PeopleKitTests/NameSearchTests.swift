import Foundation
import Testing
@testable import PeopleKit

@Suite struct NameSearchTests {
    private func names(_ text: String, among people: [String], limit: Int = .max) throws -> [String] {
        let store = try makeStore()
        for name in people { try store.addPerson(named: name) }
        return try store.graph().people(named: text, limit: limit).map(\.name)
    }

    @Test func everyTypedWordStartsAWordOfTheName() throws {
        let people = ["Clara Nováková", "Clark Ito", "Marc Clarke", "Declan Moss"]
        #expect(try names("cla", among: people) == ["Clara Nováková", "Clark Ito", "Marc Clarke"])
        #expect(try names("novak cl", among: people) == ["Clara Nováková"])
        #expect(try names("  ", among: people).isEmpty)
        #expect(try names("clara x", among: people).isEmpty)
    }

    @Test func punctuationDoesNotMatter() throws {
        let people = ["Ann Smith-Jones", "Pat O’Brien"]
        #expect(try names("jones", among: people) == ["Ann Smith-Jones"])
        #expect(try names("smith-j", among: people) == ["Ann Smith-Jones"])
        #expect(try names("obrien", among: people) == ["Pat O’Brien"])
        #expect(try names("O'Br", among: people) == ["Pat O’Brien"])
        #expect(try names("brien", among: people) == ["Pat O’Brien"])
        #expect(try names("-", among: people).isEmpty)
    }

    @Test func theWholeNameComesFirst() throws {
        #expect(try names("mara", among: ["Mara Abel", "Tamsin Mara", "Mara"]) == ["Mara", "Mara Abel", "Tamsin Mara"])
        #expect(try names("mara", among: ["Mara Abel", "Tamsin Mara", "Mara"], limit: 1) == ["Mara"])
    }

    @Test func leavesPeopleOutEvenAfterAMerge() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind"), other = try store.addPerson(named: "Mara L")
        try store.merge(other, into: mara)
        #expect(try store.graph().people(named: "mara").map(\.id) == [mara])
        #expect(try store.graph().people(named: "mara", excluding: [other]).isEmpty)
    }
}
