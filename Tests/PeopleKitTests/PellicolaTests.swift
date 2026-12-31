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

    @Test func asksForPicturesOnlyWhenTheyAreWanted() throws {
        let store = try makeStore()
        func json(portraits: Bool) throws -> String {
            let sealed = try store.pellicolaNames(now: now, portraits: portraits).sealed(with: key)
            return String(decoding: try SealedFile.open(sealed, as: "names-1.sealed", with: key), as: UTF8.self)
        }
        #expect(try json(portraits: false) == #"{"madeAt":"2026-12-22T09:00:00Z","people":[],"version":1}"#)
        #expect(try json(portraits: true) == #"{"madeAt":"2026-12-22T09:00:00Z","people":[],"portraits":true,"version":1}"#)
    }

    /// It becomes part of a file's name.
    @Test(arguments: [("5f0a3c9d1b7e42688c1d0e9f3a7b2c46", true), ("../../../../../../../etc/passwd", false), ("5F0A3C9D1B7E42688C1D0E9F3A7B2C46", false), ("", false)])
    func aVersionIsOnlyDigits(_ version: String, _ isOne: Bool) throws {
        let shared = try photos(#"{"version":1,"people":[{"id":"person:abc","photos":3,"link":"com.j23n.x://a","portrait":"\#(version)","chosen":true}]}"#)
        #expect(shared.people.map(\.portrait) == [isOne ? version : nil])
        #expect(shared.people.first?.chosen == true)
    }
}

struct PellicolaPortraitTests {
    private let mobile = phone("0171 2345678")

    private func album(_ id: EntityID, _ portrait: String?, chosen: Bool? = true) throws -> PellicolaPhotos.Album {
        .init(id: id, photos: 3, link: try #require(URL(string: "com.j23n.x://a")), portrait: portrait, chosen: chosen)
    }
    private func pictures(_ version: String) -> Data? { Int(version).flatMap { TestPicture.data(UInt8($0)) } }
    private func source(_ store: PeopleStore, _ id: EntityID) throws -> Photo.Source? { try store.graph().person(id)?.photo?.source }

    @Test func goesBeforeContactsOnlyWhenChosen() throws {
        let store = try makeStore()
        let ines = try store.addPerson(named: "Ines Cardoso", identities: [mobile]), jonas = try store.addPerson(named: "Jonas Weber")
        try store.photos.save(.contacts, of: Identity(person: ines), version: "a") { TestPicture.data(1) }

        try store.takePortraits(.init([album(ines, "2"), album(jonas, "3", chosen: nil)]), reading: pictures)
        #expect(try source(store, ines) == .pellicola)
        #expect(try source(store, jonas) == .pellicolaAutomatic)
        // The same picture, but nobody chose it any more.
        try store.takePortraits(.init([album(ines, "2", chosen: nil)]), reading: { _ in Issue.record("read again"); return nil })
        #expect(try source(store, ines) == .contacts)
        #expect(try source(store, jonas) == nil)

        try store.takePortraits(.init([album(ines, "2")]), reading: pictures)
        try store.setPhoto(#require(PreparedPhoto(TestPicture.data(4))), of: ines)
        #expect(try source(store, ines) == .picked)
    }

    @Test func turningItOffBringsBackThePhotoFromBefore() throws {
        let store = try makeStore()
        let ines = try store.addPerson(named: "Ines Cardoso", identities: [mobile])
        try store.photos.save(.signal, of: mobile, version: "a") { TestPicture.data(1) }
        try store.takePortraits(.init([album(ines, "2")]), reading: pictures)
        let photo = try #require(try store.graph().person(ines)?.photo)
        #expect(photo.source == .pellicola)
        #expect(try store.photos.data(photo) != nil)

        try store.takePortraits(nil, reading: pictures)
        #expect(try source(store, ines) == .signal)
        #expect(try store.photos.data(photo) == nil)
    }

    @Test func whatCannotBeReadChangesNothing() throws {
        let store = try makeStore()
        let ines = try store.addPerson(named: "Ines Cardoso"), jonas = try store.addPerson(named: "Jonas Weber")
        try store.takePortraits(.init([album(ines, "2")]), reading: pictures)
        #expect(throws: PeopleStore.MissingPortraits.self) {
            try store.takePortraits(.init([album(ines, "5"), album(jonas, "3")])) { $0 == "5" ? nil : pictures($0) }
        }
        #expect(try store.graph().person(ines)?.photo?.version == "2")
        #expect(try store.graph().person(jonas)?.photo?.version == "3")
    }

    @Test func neverGoesToContactsOrOtherDevices() throws {
        let store = try makeStore()
        let ines = try store.addPerson(named: "Ines Cardoso", identities: [mobile])
        try store.takePortraits(.init([album(ines, "2")]), reading: pictures)
        #expect(try store.graph().person(ines)?.ownPhoto == nil)
        try store.photos.save(.signal, of: mobile, version: "a") { TestPicture.data(1) }
        store.didChange()
        #expect(try store.graph().person(ines)?.ownPhoto?.source == .signal)
        // What sync writes.
        #expect(try store.photos.all().map(\.source) == [.signal])
        #expect(try store.photos.nextPicked() == nil)
    }

    @Test func goesWithWhoeverIsDeleted() throws {
        let store = try makeStore()
        let ines = try store.addPerson(named: "Ines Cardoso"), kept = try store.addPerson(named: "Ines C.")
        try store.takePortraits(.init([album(ines, "2")]), reading: pictures)
        try store.merge(ines, into: kept)
        #expect(try source(store, kept) == .pellicola)
        try store.deletePeople([kept])
        #expect(try store.photos.portraits().isEmpty)
        // Pellicola hasn't noticed yet.
        try store.takePortraits(.init([album(ines, "2")]), reading: pictures)
        #expect(try store.photos.portraits().isEmpty)
    }
}
