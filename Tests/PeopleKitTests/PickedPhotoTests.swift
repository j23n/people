import Foundation
import Testing
@testable import PeopleKit

/// A made-up picture, ready to keep.
private func picture(_ number: UInt8) throws -> PreparedPhoto { try #require(PreparedPhoto(TestPicture.data(number))) }

private extension PeopleStore {
    func photo(of person: EntityID) throws -> Photo? { try graph().person(person)?.photo }
    func content(of person: EntityID) throws -> Data? { try photo(of: person).flatMap(photos.data) }
    /// How many chosen photos take up room.
    var pickedCount: Int { get throws { try db.query("SELECT COUNT(*) FROM picked_photos") { $0.int(0) }[0] } }
}

/// Photos that were chosen in the app.
struct PickedPhotoTests {
    private let mobile = phone("0171 2345678"), profile = Identity(.linkedin, "mara-lind")
    private func contact(photo: UInt8? = nil) -> ImportedContact { ImportedContact(name: "Mara Lind", identities: [(mobile, nil)], photo: photo.map { TestPicture.data($0) }) }

    @Test func noImportReplacesIt() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        try store.importContacts([contact(photo: 1)])
        try store.setPhoto(picture(2), of: mara)
        #expect(try store.photo(of: mara)?.source == .picked)
        #expect(try store.people().first?.photo == store.photo(of: mara))
        try store.importContacts([contact(photo: 3)])
        try store.photos.save(.signal, of: mobile, version: "4") { TestPicture.data(4) }
        #expect(try store.content(of: mara) == picture(2).data)
        // Another one takes its place, and without one Contacts counts again.
        try store.setPhoto(picture(5), of: mara)
        #expect(try store.content(of: mara) == picture(5).data)
        #expect(try store.pickedCount == 1)
        try store.removePhoto(of: mara)
        #expect(try store.photo(of: mara)?.source == .contacts)
        #expect(try store.pickedCount == 0)
    }

    @Test func turnedOffShowsNone() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind")
        try store.setPhoto(picture(1), of: mara)
        try store.setUsesPhotos(false)
        #expect(try store.photo(of: mara) == nil)
        #expect(try store.graph().person(mara)?.hasPickedPhoto == true)
        try store.setUsesPhotos(true)
        #expect(try store.content(of: mara) == picture(1).data)
    }

    @Test func mergedPeopleHaveOne() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind"), other = try store.addPerson(named: "Mara")
        try store.setPhoto(picture(1), of: other)
        try store.merge(other, into: mara)
        #expect(try store.content(of: mara) == picture(1).data)
        try store.setPhoto(picture(2), of: other)
        #expect(try store.content(of: mara) == picture(2).data)
        try store.removePhoto(of: mara)
        #expect(try store.photo(of: mara) == nil)
    }

    @Test func aDeletedPersonLeavesNone() async throws {
        let device = try TestDevice("Mac", MemoryObjects(), clock: TestClock()), store = device.store
        let mara = try store.addPerson(named: "Mara Lind"), ines = try store.addPerson(named: "Ines Cardoso")
        try store.setPhoto(picture(1), of: mara)
        try await device.sync.handOver()
        try store.setPhoto(picture(2), of: ines)
        #expect(try store.pickedCount == 2)
        try store.deletePeople([mara, ines])
        #expect(try store.pickedCount == 0)
    }

    @Test func anExportHasIt() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        try store.importContacts([contact(photo: 1)])
        #expect(try !Export.vCards(from: store).contains("PHOTO"))
        try store.setPhoto(picture(2), of: mara)
        #expect(try Export.vCards(from: store).replacingOccurrences(of: "\r\n ", with: "").contains("PHOTO;ENCODING=b;TYPE=JPEG:\(picture(2).data.base64EncodedString())\r\n"))
    }

    @Test func theFrameStaysInThePicture() {
        var frame = PhotoFrame(CGSize(width: 300, height: 400))
        #expect(frame.square == CGRect(x: 0, y: 50, width: 300, height: 300))
        frame.move(x: 20, y: -500)
        #expect(frame.square == CGRect(x: 0, y: 0, width: 300, height: 300))
        frame.zoom(to: 2)
        #expect(frame.square == CGRect(x: 75, y: 75, width: 150, height: 150))
        frame.move(x: 500, y: 500)
        #expect(frame.square == CGRect(x: 150, y: 250, width: 150, height: 150))
        // Zooming out at an edge moves it back in.
        frame.zoom(to: 0)
        #expect(frame.square == CGRect(x: 0, y: 100, width: 300, height: 300))
        frame.zoom(to: 100)
        #expect(frame.zoom == PhotoFrame.most)
    }

    // MARK: Contacts

    private func change(_ store: PeopleStore, _ person: EntityID, _ contact: ImportedContact) throws -> ContactChange? {
        let graph = try store.graph(), person = try #require(graph.person(person))
        return AddressBook([AddressBookEntry(id: "1", contact: contact)]).change(for: person, in: graph, adding: ContactDetails(photo: person.photo))
    }
    private func leftover(_ store: PeopleStore, _ person: EntityID) throws -> ContactLeftover? {
        try AddressBook([AddressBookEntry(id: "1", contact: contact(photo: 1))]).leftovers(for: store.graph())[person]
    }

    @Test func aContactWithoutOneIsOfferedIt() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        try store.setPhoto(picture(1), of: mara)
        let photo = try #require(try store.photo(of: mara))
        #expect(try change(store, mara, contact())?.details == ContactDetails(photo: photo))
        // Theirs stays.
        #expect(try change(store, mara, contact(photo: 2)) == nil)
        // One that was taken out there is only offered when it was just chosen.
        try store.importContacts([contact(photo: 2)])
        try store.importContacts([contact()])
        #expect(try AddressBook([AddressBookEntry(id: "1", contact: contact())]).changes(for: store.graph()).isEmpty)
        #expect(try change(store, mara, contact())?.details.photo == photo)
    }

    @Test func removingItAsksAboutTheContact() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        try store.setPhoto(picture(1), of: mara)
        try store.rememberSaved(ContactDetails(photo: store.photo(of: mara)), of: mara)
        #expect(try leftover(store, mara) == nil)
        // The app knows its own when it reads it.
        try store.importContacts([contact(photo: 1)])
        #expect(try store.graph().person(mara)?.photos.map(\.source) == [.picked])
        try store.setUsesPhotos(false)
        #expect(try leftover(store, mara) == nil)
        try store.setUsesPhotos(true)
        try store.removePhoto(of: mara)
        #expect(try leftover(store, mara)?.details.photo?.source == .picked)
    }

    // MARK: Sync

    @Test func anyDeviceChoosesOne() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let mara = try mac.addPerson(named: "Mara Lind", identities: [mobile])
        try mac.importContacts([contact(photo: 9)])
        try await vault.exchange()
        // The iPhone doesn't import, and the Mac keeps what it chose.
        try iphone.setPhoto(picture(1), of: mara)
        #expect(try iphone.content(of: mara) == picture(1).data)
        try await vault.exchange()
        #expect(try mac.content(of: mara) == picture(1).data)
        #expect(try mac.photo(of: mara) == iphone.photo(of: mara))
        try mac.importContacts([contact(photo: 8)])
        try await vault.exchange()
        for store in [mac, iphone] { #expect(try store.content(of: mara) == picture(1).data) }

        let before = await vault.objects.all
        for device in [vault.mac, vault.iphone] { try await device.sync.syncWithFiles() }
        #expect(await vault.objects.all == before, "a quiet sync sends nothing")

        try mac.setPhoto(picture(2), of: mara)
        try await vault.exchange()
        for store in [mac, iphone] {
            #expect(try store.content(of: mara) == picture(2).data)
            #expect(try store.pickedCount == 1)
        }
        try iphone.removePhoto(of: mara)
        try await vault.exchange()
        for store in [mac, iphone] {
            #expect(try store.photo(of: mara)?.source == .contacts)
            #expect(try store.pickedCount == 0)
        }
    }

    @Test func oneFromBeforeSyncGoesAlong() async throws {
        let store = try makeStore(), mara = try store.addPerson(named: "Mara Lind")
        try store.setPhoto(picture(1), of: mara)
        let vault = try await TestVault(mac: store)
        try await vault.exchange()
        #expect(try vault.iphone.store.content(of: mara) == picture(1).data)
    }

    @Test func twoAtOnceAreAQuestion() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let mara = try mac.addPerson(named: "Mara Lind")
        try await vault.exchange()
        try mac.setPhoto(picture(1), of: mara)
        try iphone.setPhoto(picture(2), of: mara)
        try await vault.exchange()
        #expect(try mac.content(of: mara) == iphone.content(of: mara))
        let versions = try #require(try iphone.graph().person(mara)?.conflicts[Field.photo]), other = try #require(versions.last)
        #expect(versions.count == 2)
        let photo = try #require(try iphone.photo(other, of: mara)), content = try iphone.photos.data(photo)
        #expect(try content != iphone.content(of: mara))
        try iphone.use(other, for: Field.photo, of: mara)
        try await vault.exchange()
        for store in [mac, iphone] {
            #expect(try store.content(of: mara) == content)
            #expect(try store.graph().person(mara)?.conflicts[Field.photo] == nil)
            #expect(try store.pickedCount == 1)
        }
    }

    /// SyncKit has the photo already, but the store wasn't told.
    @Test func removingOneThatSyncKitJustGot() async throws {
        let vault = try await TestVault(), mac = vault.mac
        let mara = try mac.store.addPerson(named: "Mara Lind")
        try mac.store.setPhoto(picture(1), of: mara)
        try await mac.sync.engine.edit(mara.synced) { try $0.put(obj: .ROOT, key: Field.name, value: .String("Mara Lind")) }
        _ = try await mac.sync.engine.attach(picture(1).data, to: mara.synced, as: Field.photoBlob)
        try mac.store.removePhoto(of: mara)
        try await vault.exchange()
        for device in [vault.mac, vault.iphone] { #expect(try device.store.photo(of: mara) == nil) }
    }

    @Test func onlyWhatWaitsIsMarkedAsSent() throws {
        let store = try makeStore(), mara = try store.addPerson(named: "Mara Lind")
        try store.setPhoto(picture(1), of: mara)
        // Edits go first.
        #expect(try store.nextPicked() == nil)
        let first = try #require(try store.photos.nextPicked())
        try store.setPhoto(picture(2), of: mara)
        try store.photos.attached(first.number, as: "first")
        #expect(try store.photos.nextPicked()?.data == picture(2).data)
        #expect(try store.waitingEdits == 2)
    }

    @Test func aNewCopyGetsItAgain() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        let mara = try mac.addPerson(named: "Mara Lind")
        try mac.setPhoto(picture(1), of: mara)
        try await vault.exchange()
        try mac.prepareNewCopy()
        #expect(try mac.content(of: mara) == picture(1).data)
        #expect(try mac.photos.waitingPeople() == [mara])
        #expect(try mac.entities.record(mara)?.fields[Field.photo] == nil)
        #expect(try mac.pickedCount == 1)
    }

    @Test func aDamagedFileIsAttachedAgain() async throws {
        let vault = try await TestVault(), mac = vault.mac
        let mara = try mac.store.addPerson(named: "Mara Lind")
        try mac.store.setPhoto(picture(1), of: mara)
        try await mac.sync.sync()
        let files = mac.folder.appending(path: "blobs"), names = try FileManager.default.contentsOfDirectory(atPath: files.path)
        #expect(!names.isEmpty)
        for name in names { try Data("damaged".utf8).write(to: files.appending(path: name)) }
        try await vault.exchange()
        #expect(try vault.iphone.store.content(of: mara) == picture(1).data)
    }
}
