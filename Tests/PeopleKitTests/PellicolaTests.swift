import Crypto
import Foundation
import Testing
@testable import PeopleKit

/// docs/pellicola.md is the specification.
struct PellicolaTests {
    private let now = date(2026, 12, 22, 10), key = Data(repeating: 7, count: 32)

    private func names(_ store: PeopleStore) throws -> [PellicolaNames.Person] { try store.pellicolaNames(now: now).people }

    private func photos(_ json: String, as name: String = "photos-1.sealed") throws -> PellicolaPhotos {
        let sealed = try #require(try AES.GCM.seal(Data(json.utf8), using: SymmetricKey(data: key), authenticating: Data(name.utf8)).combined)
        return try PellicolaPhotos(sealed: sealed, key: key)
    }

    @Test func sharesOnlyNames() throws {
        let store = try makeStore()
        try store.importContacts([ImportedContact(name: "Inês Cardoso", identities: [(phone("0171 2345678"), nil)])])
        let id = try #require(try store.graph().people.keys.first)
        try store.edit(id) {
            $0.set(Field.name, "Ines Cardoso")
            $0.set(Field.howMet, "At a funeral")
            $0.set(Field.organisation, "Renner & Co")
        }
        try store.addNote("Allergic to nuts", about: id, on: now)
        #expect(try names(store) == [.init(id: id, joined: [], name: "Ines Cardoso", contactNames: ["Inês Cardoso"])])
    }

    /// There are still photos of someone who died.
    @Test func leavesOutOnlyWhoHasNoName() throws {
        let store = try makeStore()
        try store.addPerson(named: "", identities: [phone("0171 2345678")])
        let id = try store.addPerson(named: "Jonas Weber")
        try store.edit(id) { $0.set(Field.deathday, "--02-14") }
        #expect(try names(store).map(\.id) == [id])
    }

    @Test func aJoinedPersonKeepsTheirID() throws {
        let store = try makeStore()
        let kept = try store.addPerson(named: "Ines Cardoso"), other = try store.addPerson(named: "Ines C.")
        try store.merge(other, into: kept)
        #expect(try names(store) == [.init(id: kept, joined: [other], name: "Ines Cardoso", contactNames: [])])
        try store.separate(other)
        #expect(Set(try names(store).map(\.id)) == [kept, other])
    }

    /// What Pellicola reads. A change here needs one there.
    @Test func writesWhatPellicolaReads() throws {
        let shared = PellicolaNames(madeAt: now, people: [
            .init(id: EntityID(.person, "abc"), joined: [EntityID(.person, "def")], name: "Ines Cardoso", contactNames: ["Inês Cardoso"]),
            .init(id: EntityID(.person, "ghi"), joined: [], name: "Jonas Weber", contactNames: []),
        ])
        let box = try AES.GCM.SealedBox(combined: shared.sealed(with: key))
        let json = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data("names-1.sealed".utf8))
        #expect(String(decoding: json, as: UTF8.self) == #"{"madeAt":"2026-12-22T09:00:00Z","people":[{"contactNames":["Inês Cardoso"],"id":"person:abc","joined":["person:def"],"name":"Ines Cardoso"},{"contactNames":[],"id":"person:ghi","joined":[],"name":"Jonas Weber"}],"version":1}"#)
    }

    @Test func findsTheirPhotos() throws {
        let store = try makeStore()
        let kept = try store.addPerson(named: "Ines Cardoso"), other = try store.addPerson(named: "Ines C."), nobody = try store.addPerson(named: "Jonas Weber")
        let link = "com.j23n.localgallery.next://person?people=\(other)"
        let shared = try photos(#"{"version":1,"madeAt":"2026-12-22T09:00:00Z","later":true,"people":[{"id":"\#(other)","photos":128,"link":"\#(link)"}]}"#)
        #expect(shared.count == 1)
        // Pellicola wrote it before the two were joined.
        try store.merge(other, into: kept)
        let graph = try store.graph()
        #expect(shared.album(of: try #require(graph.person(kept))) == .init(id: other, photos: 128, link: try #require(URL(string: link))))
        #expect(shared.album(of: try #require(graph.person(nobody))) == nil)
    }

    @Test(arguments: ["https://example.com", "tel:5550100", "photos"])
    func opensOnlyOurOwnApps(_ link: String) throws {
        #expect(try photos(#"{"version":1,"people":[{"id":"person:abc","photos":3,"link":"\#(link)"}]}"#).count == 0)
    }

    @Test func saysWhyItCantRead() throws {
        #expect(throws: PellicolaPhotos.Newer.self) { try photos(#"{"version":2,"albums":[]}"#) }
        #expect(throws: PellicolaPhotos.Damaged.self) { try photos(#"{"version":1}"#) }
        #expect(throws: PellicolaPhotos.Damaged.self) { try photos(#"{"version":1,"people":[]}"#, as: "names-1.sealed") }
    }
}
