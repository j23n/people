import Crypto
import Foundation
import Testing
@testable import PeopleKit

struct DaysPhotosTests {
    private let now = date(2026, 12, 22, 10)

    /// Keys that are only in memory.
    private final class TestKeys: SharedFolder.Keys, @unchecked Sendable {
        private let lock = NSLock()
        private var keys: [String: Data] = [:]
        func existing(_ service: String) throws -> Data? { lock.withLock { keys[service] } }
        func add(_ key: Data, _ service: String) throws { lock.withLock { keys[service] = key } }
        func forget() { lock.withLock { keys = [:] } }
    }

    /// The App Group's folder, as Days sees it.
    private struct Shared {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), keys = TestKeys()
        var folder: SharedFolder { SharedFolder(folder: url, keys: keys) }

        func write(_ store: PeopleStore, at now: Date, reading read: ((Photo) throws -> Data?)? = nil) throws {
            try folder.write(store.daysSnapshot(now: now, calendar: berlin, notes: false), photos: store.daysPhotos(), reading: read ?? store.photos.data)
        }
        func person(_ id: EntityID) throws -> DaysSnapshot.Person? {
            guard let sealed = try folder.read("people-1.sealed") else { return nil }
            let snapshot: DaysSnapshot? = try SealedFile.open(sealed, as: "people-1.sealed", with: #require(try keys.existing("days")), version: 1)
            return snapshot?.people.first { $0.id == id }
        }
        func picture(_ name: String) throws -> Data {
            try SealedFile.open(#require(try folder.read("photos/\(name)")), as: name, with: #require(try keys.existing("days")))
        }
        var pictures: Set<String> { get throws { try folder.names(in: "photos") } }
        func delete() { try? FileManager.default.removeItem(at: url) }
    }

    private func save(_ number: UInt8, of person: EntityID, in store: PeopleStore) throws {
        try store.photos.save(.contacts, of: Identity(person: person), version: "\(number)") { TestPicture.data(number, side: 600) }
        store.didChange()
    }

    @Test func writesAPictureOnceForWhoHasOne() throws {
        let shared = Shared(), store = try makeStore()
        defer { shared.delete() }
        let ines = try store.addPerson(named: "Ines Cardoso"), jonas = try store.addPerson(named: "Jonas Weber")
        try save(1, of: ines, in: store)
        try shared.write(store, at: now)

        let name = try #require(try shared.person(ines)?.photo)
        #expect(name.count == 39 && name.hasSuffix(".sealed") && name.dropLast(7).allSatisfy { "0123456789abcdef".contains($0) })
        #expect(try shared.person(jonas) != nil && shared.person(jonas)?.photo == nil)
        #expect(try shared.pictures == [name])
        #expect(try !shared.picture(name).isEmpty)

        try store.addNote("Sings", about: ines)
        try shared.write(store, at: now, reading: { _ in Issue.record("read again"); return nil })
        #expect(try shared.person(ines)?.photo == name)
        #expect(try shared.pictures == [name])
    }

    @Test func anotherPictureHasAnotherName() throws {
        let shared = Shared(), store = try makeStore()
        defer { shared.delete() }
        let ines = try store.addPerson(named: "Ines Cardoso")
        try save(1, of: ines, in: store)
        try shared.write(store, at: now)
        let before = try #require(try shared.person(ines)?.photo)

        try save(2, of: ines, in: store)
        try shared.write(store, at: now)
        let after = try #require(try shared.person(ines)?.photo)
        #expect(after != before)
        #expect(try shared.pictures == [after])
    }

    /// Days has to find what `people-1.sealed` names at any time.
    @Test func keepsTheOldPictureUntilThePeopleAreWritten() throws {
        let shared = Shared(), store = try makeStore()
        defer { shared.delete() }
        let ines = try store.addPerson(named: "Ines Cardoso"), jonas = try store.addPerson(named: "Jonas Weber")
        try save(1, of: ines, in: store)
        try shared.write(store, at: now)
        let before = try #require(try shared.person(ines)?.photo)

        struct Stop: Error {}
        try save(2, of: ines, in: store)
        try save(3, of: jonas, in: store)
        var read = 0
        #expect(throws: Stop.self) {
            try shared.write(store, at: now, reading: { photo in
                read += 1
                guard read == 1 else { throw Stop() }
                return try store.photos.data(photo)
            })
        }
        #expect(try shared.person(ines)?.photo == before)
        #expect(try shared.pictures.contains(before) && shared.pictures.count == 2)

        try shared.write(store, at: now)
        #expect(try shared.pictures == [#require(try shared.person(ines)?.photo), #require(try shared.person(jonas)?.photo)])
    }

    @Test func sharesThePictureThatIsShownAlsoFromPellicola() throws {
        let shared = Shared(), store = try makeStore()
        defer { shared.delete() }
        let ines = try store.addPerson(named: "Ines Cardoso")
        try save(1, of: ines, in: store)
        try shared.write(store, at: now)
        let contacts = try #require(try shared.person(ines)?.photo)

        let album = PellicolaPhotos.Album(id: ines, photos: 3, link: try #require(URL(string: "com.j23n.x://a")), portrait: "2", chosen: true)
        try store.takePortraits(.init([album]), reading: { _ in TestPicture.data(2) })
        #expect(try store.daysPhotos()[ines]?.source == .pellicola)
        try shared.write(store, at: now)
        #expect(try shared.person(ines)?.photo != contacts)

        try store.takePortraits(nil, reading: { _ in nil })
        try shared.write(store, at: now)
        #expect(try shared.person(ines)?.photo == contacts)
        #expect(try shared.pictures == [contacts])
    }

    @Test func removesPicturesThatShouldNotBeThere() throws {
        let shared = Shared(), store = try makeStore()
        defer { shared.delete() }
        let ines = try store.addPerson(named: "Ines Cardoso"), jonas = try store.addPerson(named: "Jonas Weber")
        try save(1, of: ines, in: store)
        try save(2, of: jonas, in: store)
        try shared.write(store, at: now)
        #expect(try shared.pictures.count == 2)

        // Days doesn't get who died.
        try store.edit(jonas) { $0.set(Field.deathday, "--02-14") }
        try shared.write(store, at: now)
        #expect(try shared.pictures == [#require(try shared.person(ines)?.photo)])

        try store.setUsesPhotos(false)
        try shared.write(store, at: now)
        #expect(try shared.person(ines) != nil && shared.person(ines)?.photo == nil)
        #expect(try shared.pictures.isEmpty)

        try store.setUsesPhotos(true)
        try shared.write(store, at: now)
        #expect(try shared.pictures.count == 1)
        try shared.folder.removeDaysSnapshot()
        #expect(try FileManager.default.contentsOfDirectory(atPath: shared.url.path).isEmpty)
        try shared.folder.removeDaysSnapshot()
    }

    @Test func aPictureThatCannotBeReadIsLeftOut() throws {
        let shared = Shared(), store = try makeStore()
        defer { shared.delete() }
        let ines = try store.addPerson(named: "Ines Cardoso")
        try save(1, of: ines, in: store)
        try shared.write(store, at: now, reading: { _ in nil })
        #expect(try shared.person(ines) != nil && shared.person(ines)?.photo == nil)
        #expect(try shared.pictures.isEmpty)
    }

    /// The old files can't be opened with the new key.
    @Test func aNewKeyMeansNewFiles() throws {
        let shared = Shared(), store = try makeStore()
        defer { shared.delete() }
        let ines = try store.addPerson(named: "Ines Cardoso")
        try save(1, of: ines, in: store)
        try shared.write(store, at: now)
        let before = try shared.pictures
        shared.keys.forget()
        try shared.write(store, at: now)
        #expect(try shared.pictures.isDisjoint(with: before))
        #expect(try !shared.picture(#require(try shared.person(ines)?.photo)).isEmpty)
    }

    /// The example in docs/days.md, which Days tests against too.
    @Test func opensTheExample() throws {
        let key = Data(0..<32), name = "0f8e2c5ab1d94736a2c07be4915d3f68.sealed"
        let people = try #require(Data(base64Encoded: """
        eHl6e3x9fn+AgYKDanSCv/hDtOQLymuChSMWe/axAVultaKGGR02b6mUZm/5Co4ZBRTgJMdWtmCP2ihZUWoMWNwuvi6yhXG4Dw9rG25SXj3YJJdnd/099oZ1\
        HUmTVFSB63sW/uc83nbVSmZuufNtUkAm3508AvUYJECV4AoqbzYXvfvOtkMVuPGyKzPz6RLgOaP6Q+WK4wxuRQo4b25bRjhmOUv9TivheWS/rZUKCaGqlhB5\
        FS455Thj/TY5TFV/Vdw7BlCLB6xZ9eljDJD/JbYEOe9hFzzMh69Yu1AQ7v7EcUQU/1UaC5ECPVU7uJIsMpbK6saXVO3wPeHWgnIAdzZbzYEU/uZfwSXX8quE\
        zuYpQrVQih7sfY6elVNwV5Nnx1t1xrXN7dv6b33RCam2AdMSi96vRS9WUqUH8T93nUWL9TjxIO00VaM=
        """))
        let photo = try #require(Data(base64Encoded: """
        ZGVmZ2hpamtsbW5vt8Mhhnn5HNh3JF/p22Vq/ELDBgp0t/Mxp8q+XOy3tFOD/1feUAm7LL/YUBrYapv1Jmvah3UvJXevrPe8lxgk4HkcqFWLzo6DG/FO6Lwh\
        VmbYsaWSYFwlbXsO7cQ4ElJPkFmxViVmkzAXlIOrBqkcTIaPJLtl3R2QFt03FX4QrGOWOzwMzZbmj23t8qEtJPgmMmNZ4vTvIjaVNdrpRLVaOpAgL1wQ3GHj\
        anqh9f11oN+XDgmpIrNTzngBEUjCgB/Oyi8G6qgVdAK9u2t3VTvyCEBIlgKHWAy98hgC1Ozl7i9OMqP6o4UrPhqsXNGoVYDRUNYHq/c7KcvT4RtrIj76m3dz\
        ioB9KZTWvQjWeyKmEhOpi087pi5wWtnjT0XvekRz0/QVa3hlvehgmFac8/fWqwcRW+lJBU7YGtluGtbQbCmgUe3xGwgR7ILYAzWaeWclt+gLP4UC7di01quG\
        L7bOFtqE1p5oFzj4sZG05VoF6XgGyaRXn8bvtwYX/Efhgp0IOghS11Xd9iv4XieWLQ==
        """))
        let snapshot: DaysSnapshot = try #require(try SealedFile.open(people, as: "people-1.sealed", with: key, version: 1))
        #expect(snapshot.people.map(\.name) == ["Ines Cardoso", "Jonas Weber"])
        #expect(snapshot.people.map(\.photo) == [name, nil])
        let picture = try SealedFile.open(photo, as: name, with: key)
        #expect(Data(SHA256.hash(data: picture)).hex == "3177d1366871bc464a13a5e912f641b17581469d6e9a6bbe2581b3c42dae7f6a")
        #if canImport(ImageIO)
        let image = try #require(PhotoImage.read(picture, side: 1000))
        #expect(image.width == 128 && image.height == 128)
        #endif
    }

    #if canImport(ImageIO)
    @Test func isSmall() throws {
        func width(_ side: Int) throws -> Int? { try PhotoImage.read(#require(PreparedPhoto.small(TestPicture.data(1, side: side), side: DaysPhotos.side)), side: 4000)?.width }
        #expect(try width(512) == 128)
        #expect(try width(64) == 64)
        #expect(try #require(PreparedPhoto.small(TestPicture.data(1, side: 512), side: DaysPhotos.side)).count < 20_000)
    }
    #endif
}
