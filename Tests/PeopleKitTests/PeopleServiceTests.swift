import Foundation
import SyncKit
import SyncKitUI
import Testing
@testable import PeopleKit

/// What the shared screens get from the app.
@MainActor
struct PeopleServiceTests {
    private let owen = phone("0171 2345678")

    private func model(_ sync: PeopleSync) throws -> SyncModel {
        let name = "PeopleServiceTests-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return SyncModel(sync, defaults: defaults)
    }

    /// A device of a build that may not use iCloud.
    private func deviceWithoutCloud(_ name: String, in folder: URL) throws -> (store: PeopleStore, sync: PeopleSync) {
        let suite = "PeopleServiceTests-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite)), secrets = MemorySecrets()
        defaults.removePersistentDomain(forName: suite)
        let store = try makeStore(), place = PeopleSync.Place.make(cloud: nil, reach: LocalFolderReach(), folder: folder.appending(path: "\(name)-service"), secrets: secrets, deviceName: name, defaults: defaults)
        return (store, try PeopleSync(store: store, folder: folder.appending(path: name), place: place, secrets: secrets, deviceName: name, deviceKind: name.lowercased(), usesEnclave: false) { Date() })
    }

    @Test func aBuildWithoutICloudOffersTheOtherPlaces() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "people-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let mac = try deviceWithoutCloud("Mac", in: folder), service = PeopleService(sync: mac.sync), model = try model(mac.sync)
        try mac.store.addPerson(named: "Owen Achebe")
        await model.start()
        #expect(model.hasStarted)
        #expect(!model.isOn)
        #expect(await !service.hasStore)
        #expect(model.offersSync)
        #expect(model.badge == 0)
        let places = try #require(await service.places)
        #expect(!places.hasCloud)
        // Google Drive and OneDrive come once the app has its IDs.
        #expect(places.services?.available == [.nextcloud])
    }

    @Test func aPickedFolderSyncsTwoDevices() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "people-\(UUID().uuidString)"), picked = folder.appending(path: "Shared")
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mac = try deviceWithoutCloud("Mac", in: folder), iphone = try deviceWithoutCloud("iPhone", in: folder), code = RecoveryCode()
        try mac.store.addPerson(named: "Owen Achebe")
        let first = PeopleService(sync: mac.sync), folderOfMac = try #require(await first.places)
        try folderOfMac.tryFolder(picked)
        try folderOfMac.makeFolder()
        try await first.start(savedCode: code, besidesOthers: false)
        folderOfMac.keep()
        try await mac.sync.syncWithFiles()

        let second = PeopleService(sync: iphone.sync), folderOfIPhone = try #require(await second.places)
        try folderOfIPhone.tryFolder(picked)
        #expect(try await second.vaultExists())
        _ = try await second.recover(with: code, keeping: Set(first.devices().map(\.id)), keepingEdits: true, side: nil, acceptingLosses: false)
        folderOfIPhone.keep()
        // Every version of the app looks for this name.
        #expect(try FileManager.default.contentsOfDirectory(atPath: picked.path) == ["People Sync"])
        #expect(try iphone.store.people(now: Date()).map(\.name) == ["Owen Achebe"])
    }

    @Test func syncIsOfferedOnceThereIsSomethingToLose() async throws {
        let clock = TestClock(), device = try TestDevice("Mac", MemoryObjects(), clock: clock), service = PeopleService(sync: device.sync), model = try model(device.sync)
        await model.start()
        #expect(model.foundLibrary == false)
        #expect(!model.offersSync)
        #expect(await service.contents() == nil)
        let id = try device.store.addPerson(named: "Owen Achebe")
        await model.sync()
        #expect(model.offersSync)
        #expect(await service.contents()?.text == "1 person")
        guard case let .addOrRemove(contents) = await service.joinQuestion() else { Issue.record("no question"); return }
        #expect(contents.text == "1 person")
        try device.store.addPerson(named: "Hanna Virtanen")
        try device.store.addNote("Moving to Turku in spring.", about: id, on: clock.now)
        #expect(await service.contents()?.text == "2 people and 1 note")

        try await service.start(savedCode: RecoveryCode(), besidesOthers: false)
        await model.sync()
        #expect(model.isOn)
        #expect(!model.offersSync)
        #expect(try device.store.entities.waitingEdits == 0)
        #expect(await service.joinQuestion() == .none)
    }

    /// The first sync sends the whole library, and the person doesn't wait for it.
    @Test func turningOnSyncReturnsBeforeAnythingIsSent() async throws {
        let objects = MemoryObjects(), device = try TestDevice("Mac", objects, clock: TestClock())
        try device.store.addPerson(named: "Owen Achebe")
        try await PeopleService(sync: device.sync).start(savedCode: RecoveryCode(), besidesOthers: false)
        #expect(await device.sync.phase == .on)
        #expect(await objects.all.isEmpty)
        try await device.sync.sync()
        #expect(await !objects.all.isEmpty)
    }

    @Test func theSizeCountsTheAppsOwnFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "people-\(UUID().uuidString)"), files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let store = try PeopleStore(path: folder.appending(path: "people.db").path, key: nil)
        let service = PeopleService(sync: try TestDevice("Mac", MemoryObjects(), clock: TestClock(), store: store, folder: folder.appending(path: "sync")).sync)
        try store.addPerson(named: "Owen Achebe")
        let own = await service.ownStorage()
        #expect(own.map(\.title) == ["People, messages and photos", "Older copies"])
        #expect(own[0].bytes > 0)
        #expect(own[1].bytes == 0)

        for name in ["before-synckit", "sync-unreadable-20261224T080000Z"] {
            try files.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
            try Data(count: 1000).write(to: folder.appending(path: "\(name)/copy"))
        }
        #expect(await service.ownStorage()[1].bytes == 2000)
        // They never leave the device.
        let synced = await service.localSize().database + own[0].bytes
        #expect(await service.contents()?.bytes == synced)
    }

    @Test func anEmptyDeviceFindsTheLibrary() async throws {
        let vault = try await TestVault(), new = try TestDevice("iPad", vault.objects, clock: vault.clock), model = try model(new.sync)
        await model.start()
        #expect(model.foundLibrary == true)
        #expect(model.badge == 0)
        // It says so under Sync once there's something here.
        try new.store.addPerson(named: "Owen Achebe")
        await model.sync()
        #expect(model.badge == 1)
    }

    /// The edits don't wait for the history, and its progress shows only the
    /// first time.
    @Test func theHistoryComesApartFromTheEdits() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, new = try TestDevice("iPad", vault.objects, clock: vault.clock), service = PeopleService(sync: new.sync)
        try mac.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 11, 1))])
        try await vault.exchange()
        try await vault.mac.add(new, withFiles: false)
        _ = try await service.sync()
        #expect(try new.store.people(now: vault.clock.now).count == 1)
        #expect(try new.store.history.count == 0)

        try await new.sync.listHistory()
        #expect(await service.transfers().download == SyncProgress(done: 0, total: 2, unit: "months of history"))
        try await service.transfer()
        #expect(try new.store.history.count == 2)
        #expect(await service.transfers() == SyncTransfers())

        try mac.history.save([text("3", owen, "Three", at: date(2026, 12, 3))])
        try await vault.exchange([vault.mac])
        _ = try await service.sync()
        try await new.sync.listHistory()
        #expect(await service.transfers().download == nil)
        try await service.transfer()
        #expect(try new.store.history.count == 3)
    }

    @Test func editsGoOutWhileFilesAreOnTheirWay() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        for month in 1...12 { try mac.history.save([text("m\(month)", owen, "Text", at: date(2026, month, 1))]) }
        async let files: Void = vault.mac.sync.transfer()
        for index in 0..<10 {
            try mac.addPerson(named: "Person \(index)")
            try await vault.mac.sync.sync()
            try await vault.iphone.sync.syncWithFiles()
        }
        try await files
        try await vault.exchange()
        #expect(try vault.iphone.store.people(now: vault.clock.now).count == 10)
        #expect(try vault.iphone.store.history.count == 12)
        #expect(try mac.entities.waitingEdits == 0)
        try vault.expectSame()
    }

    /// Each waits for the ones before it, and none waits forever.
    @Test(.timeLimit(.minutes(10))) func manyCallsAtOnceTakeTurns() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, sync = vault.mac.sync
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<30 {
                try mac.addPerson(named: "Person \(index)")
                group.addTask { try await sync.handOver() }
                group.addTask { try await sync.sync() }
                group.addTask { try await sync.transfer() }
            }
            try await group.waitForAll()
        }
        try await vault.exchange()
        #expect(try vault.iphone.store.people(now: vault.clock.now).count == 30)
        #expect(try mac.entities.waitingEdits == 0)
    }

    /// The app asks about it, and the answer on one device is enough.
    @Test func whatCameBackIsTheAppsQuestion() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let owen = try mac.addPerson(named: "Owen Achebe"), note = try mac.addNote("Allergic to nuts.", about: owen, on: vault.clock.now)
        try await vault.exchange()
        try mac.delete(note)
        try iphone.setNote(note, text: "Allergic to nuts and milk.")
        try await vault.exchange()
        for device in [vault.mac, vault.iphone] {
            #expect(try await PeopleService(sync: device.sync).returned().isEmpty)
            #expect(try device.store.reviewItems().count == 1)
        }
        try mac.keep(note)
        try await vault.exchange()
        #expect(try iphone.reviewItems().isEmpty)
    }

    /// A push may come while the app is in the background, where iOS stops it
    /// once it says that it's done.
    @Test func aPushBringsTheHistoryToo() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, model = try model(vault.iphone.sync)
        await model.start()
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        try await vault.exchange([vault.mac])
        await model.syncWithFiles()
        #expect(try vault.iphone.store.history.count == 1)
    }

    @Test func thingsHaveTheirNames() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, service = PeopleService(sync: vault.mac.sync)
        let owen = try mac.addPerson(named: "Owen Achebe"), note = try mac.addNote("Allergic to nuts.", about: owen, on: vault.clock.now)
        try await vault.mac.sync.handOver()
        #expect(await service.title(of: owen.synced) == "Owen Achebe")
        #expect(await service.title(of: note.synced) == "Allergic to nuts.")
        let photo = try #require(photoID("unknown"))
        #expect(await service.title(of: photo) == nil)
    }
}
