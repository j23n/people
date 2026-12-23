import Foundation
import Testing
@testable import PeopleKit

/// A made-up picture. Nothing looks into it on Linux, and on a Mac it has to be one.
private func picture(_ number: UInt8) -> Data { TestPicture.data(number) }

private extension PeopleStore {
    func save(_ number: UInt8, from source: Photo.Source, of identity: Identity) throws {
        try photos.save(source, of: identity, version: "\(number)") { picture(number) }
        didChange()
    }
    func photo(of person: EntityID) throws -> Photo? { try graph().person(person)?.photo }
}

struct PhotoTests {
    private let mobile = phone("0171 2345678"), profile = Identity(.linkedin, "mara-lind")

    @Test func aPhotoGoesWithItsAccount() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile]), other = try store.addPerson(named: "Mara Berg")
        try store.save(1, from: .linkedin, of: profile)
        #expect(try store.photo(of: mara) == nil)
        try store.link(profile, to: mara)
        #expect(try store.photo(of: mara)?.identity == profile)
        #expect(try store.people().first { $0.id == .person(mara) }?.photo?.identity == profile)
        try store.link(profile, to: other)
        #expect(try store.photo(of: mara) == nil)
        #expect(try store.photo(of: other)?.identity == profile)
        try store.link(profile, to: nil)
        #expect(try store.photo(of: other) == nil)
    }

    @Test func contactsGoBeforeAccounts() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile, profile])
        try store.save(1, from: .linkedin, of: profile)
        try store.save(2, from: .signal, of: mobile)
        #expect(try store.photo(of: mara)?.source == .signal)
        try store.importContacts([ImportedContact(name: "Mara Lind", identities: [(mobile, nil)], photo: picture(3))])
        #expect(try store.photo(of: mara)?.source == .contacts)
        #expect(try store.graph().person(mara)?.accountPhoto?.source == .signal)
        // Merging keeps it.
        let kept = try store.addPerson(named: "Mara")
        try store.merge(mara, into: kept)
        #expect(try store.photo(of: kept)?.source == .contacts)
        // Taken out in Contacts.
        try store.importContacts([ImportedContact(name: "Mara Lind", identities: [(mobile, nil)])])
        #expect(try store.photo(of: kept)?.source == .signal)
    }

    @Test func readsAPictureOnlyWhenItChanged() throws {
        let store = try makeStore()
        #expect(try store.photos.save(.signal, of: mobile, version: "a") { picture(1) })
        #expect(try !store.photos.save(.signal, of: mobile, version: "a") { Issue.record("read again"); return nil })
        #expect(try store.photos.save(.signal, of: mobile, version: "b") { picture(2) })
        // One that can't be read leaves the one before.
        #expect(try !store.photos.save(.signal, of: mobile, version: "c") { nil })
        #expect(try store.photos.all().map(\.version) == ["b"])
    }

    @Test func turnedOffShowsNone() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile])
        try store.save(1, from: .signal, of: mobile)
        try store.setUsesPhotos(false)
        #expect(try store.photo(of: mara) == nil)
        try store.importContacts([ImportedContact(name: "Mara Lind", identities: [(mobile, nil)], photo: picture(2))])
        #expect(try store.photos.all().map(\.source) == [.signal])
        try store.setUsesPhotos(true)
        #expect(try store.photo(of: mara)?.source == .signal)
    }

    // MARK: Contacts

    private func entry(photo: UInt8? = nil, _ identities: Identity...) -> AddressBookEntry {
        AddressBookEntry(id: "1", contact: ImportedContact(name: "Mara Lind", identities: identities.map { ($0, nil) }, hasPhoto: photo != nil))
    }
    private func details(_ store: PeopleStore, _ entry: AddressBookEntry) throws -> ContactDetails? { try AddressBook([entry]).changes(for: store.graph()).first?.details }

    @Test func offersOnlyWhatAContactHasNone() throws {
        let store = try makeStore()
        try store.addPerson(named: "Mara Lind", identities: [mobile, profile])
        try store.save(1, from: .linkedin, of: profile)
        let photo = try #require(try store.photos.all().first)
        #expect(try details(store, entry(mobile)) == ContactDetails(identities: [profile], photo: photo))
        #expect(try details(store, entry(photo: 2, mobile)) == ContactDetails(identities: [profile]))
        // Theirs may be another profile, and stays.
        #expect(try details(store, entry(photo: 2, mobile, Identity(.linkedin, "mara-1990"))) == nil)
        // A profile alone doesn't make a contact worth having.
        let only = try makeStore()
        try only.addPerson(named: "Mara Lind", identities: [profile])
        #expect(try AddressBook([]).changes(for: only.graph()).isEmpty)
    }

    @Test func whatWasTakenOutStaysOut() throws {
        let store = try makeStore()
        try store.addPerson(named: "Mara Lind", identities: [mobile])
        try store.save(1, from: .signal, of: mobile)
        #expect(try details(store, entry(mobile))?.photo != nil)
        try store.importContacts([ImportedContact(name: "Mara Lind", identities: [(mobile, nil)], photo: picture(2))])
        #expect(try details(store, entry(mobile)) == nil)
    }

    /// Otherwise a photo would stay with someone after its account left them.
    @Test func whatTheAppSavedIsNotTheirOwn() throws {
        let store = try makeStore()
        let mara = try store.addPerson(named: "Mara Lind", identities: [mobile, profile])
        try store.save(1, from: .linkedin, of: profile)
        try store.rememberSaved(ContactDetails(photo: #require(try store.photo(of: mara))), of: mara)
        let data = try #require(try store.photos.data(store.photos.all()[0]))
        func read(_ photo: Data) throws { try store.importContacts([ImportedContact(name: "Mara Lind", identities: [(mobile, nil)], photo: photo)]) }
        try read(data)
        #expect(try store.photo(of: mara)?.source == .linkedin)
        try store.link(profile, to: nil)
        try read(data)
        #expect(try store.photo(of: mara) == nil)
        // Someone picked another one in Contacts.
        try read(picture(7))
        #expect(try store.photo(of: mara)?.source == .contacts)
    }

    // MARK: Sync

    private func entities(_ device: TestDevice) async throws -> Int { try await device.sync.engine.entities(kind: "photo").count }

    @Test func photosReachTheOtherDevice() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let mara = try mac.addPerson(named: "Mara Lind", identities: [mobile, profile])
        try mac.save(1, from: .linkedin, of: profile)
        try mac.save(2, from: .signal, of: mobile)
        try await vault.exchange()
        let photo = try #require(try iphone.photo(of: mara))
        #expect(try mac.photo(of: mara) == photo)
        #expect(try iphone.photos.data(photo) == mac.photos.data(photo))
        #expect(try iphone.photos.all() == mac.photos.all())

        let before = await vault.objects.all
        for device in [vault.mac, vault.iphone] { try await device.sync.sync() }
        #expect(await vault.objects.all == before, "a quiet sync sends nothing")

        // Another picture, and one less.
        try mac.save(3, from: .signal, of: mobile)
        try mac.photos.remove(.linkedin)
        try await vault.exchange()
        #expect(try iphone.photos.all().map(\.version) == ["3"])
        #expect(try await entities(vault.iphone) == 1)
        #expect(try await entities(vault.mac) == 1)
    }

    @Test func anotherMacTakesOver() async throws {
        let vault = try await TestVault(), other = try TestDevice("Mac", vault.objects, clock: vault.clock)
        let mara = try vault.mac.store.addPerson(named: "Mara Lind", identities: [mobile])
        try vault.mac.store.save(1, from: .signal, of: mobile)
        try await vault.exchange()
        try await vault.mac.add(other)
        try await other.sync.makeImporter(other.id)
        try await vault.exchange([vault.mac, vault.iphone, other])
        #expect(try other.store.photo(of: mara)?.version == "1")
        try other.store.save(2, from: .signal, of: mobile)
        try await vault.exchange([other, vault.mac, vault.iphone])
        for device in [vault.mac, vault.iphone, other] {
            #expect(try device.store.photos.all().map(\.version) == ["2"])
            #expect(try await entities(device) == 1)
        }
    }

    @Test func aPhotoCutShortIsWrittenAgain() async throws {
        let vault = try await TestVault(), mac = vault.mac
        try mac.store.addPerson(named: "Mara Lind", identities: [mobile])
        try mac.store.save(1, from: .signal, of: mobile)
        let (_, _, entity) = try #require(try mac.store.photos.begin())
        _ = try await mac.sync.engine.attach(picture(1), to: #require(photoID(entity)), as: "image")
        try await vault.exchange()
        #expect(try vault.iphone.store.photos.all().count == 1)
        #expect(try await entities(vault.iphone) == 1)
    }

    @Test func aNewCopyGetsThemAgain() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        try mac.save(1, from: .signal, of: mobile)
        try await vault.exchange()
        try mac.prepareNewCopy()
        #expect(try mac.photos.begin() != nil)
    }
}
