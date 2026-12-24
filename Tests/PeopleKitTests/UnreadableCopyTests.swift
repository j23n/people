import Foundation
import SyncKit
import Testing
@testable import PeopleKit

/// SyncKit's copy on a device can't be read any more, and the app opens with a
/// new one.
struct UnreadableCopyTests {
    private let owen = phone("0171 2345678")

    /// Opens a device again whose copy has lost its key.
    private func reopen(_ device: TestDevice, _ vault: TestVault) async throws -> TestDevice {
        await device.sync.engine.close()
        let secrets = MemorySecrets()
        func open() throws -> TestDevice { try TestDevice(device.name, vault.objects, clock: vault.clock, store: device.store, secrets: secrets, folder: device.folder) }
        #expect(throws: SyncError.unreadableCopy) { try open() }
        try PeopleSync.setCopyAside(device.store, folder: device.folder, now: vault.clock.now)
        let parent = device.folder.deletingLastPathComponent(), old = device.folder.lastPathComponent + "-unreadable-"
        let kept = try #require(try FileManager.default.contentsOfDirectory(atPath: parent.path).first { $0.hasPrefix(old) })
        #expect(FileManager.default.fileExists(atPath: parent.appending(path: kept).appending(path: "sync.sqlite").path))
        try FileManager.default.removeItem(at: parent.appending(path: kept))
        return try open()
    }

    @Test func nothingIsLostWithoutSync() async throws {
        let clock = TestClock(), objects = MemoryObjects(), mac = try TestDevice("Mac", objects, clock: clock)
        let id = try mac.store.addPerson(named: "Owen Achebe", identities: [owen])
        try await mac.sync.handOver()
        try mac.store.addNote("Not handed over", about: id, on: clock.now)
        try mac.store.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        let shown = try mac.shown()

        await mac.sync.engine.close()
        #expect(throws: SyncError.unreadableCopy) { try TestDevice("Mac", objects, clock: clock, store: mac.store, folder: mac.folder) }
        // It stopped before the old copy was moved.
        try mac.store.prepareNewCopy()
        try PeopleSync.setCopyAside(mac.store, folder: mac.folder, now: clock.now)
        let again = try TestDevice("Mac", objects, clock: clock, store: mac.store, folder: mac.folder), code = RecoveryCode()
        #expect(try again.shown() == shown)
        try await again.sync.start(savedCode: code)
        try await again.sync.syncWithFiles()
        let iphone = try TestDevice("iPhone", objects, clock: clock)
        try await again.add(iphone)
        #expect(try iphone.shown() == again.shown())
        #expect(try iphone.store.people(now: clock.now).map(\.name) == ["Owen Achebe"])
        #expect(try iphone.store.history.count == 1)
    }

    @Test(arguments: [true, false]) func itIsAddedAgain(theMac: Bool) async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        let id = try mac.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.addNote("Moving to Turku in spring.", about: id, on: vault.clock.now)
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 11, 1))])
        try await vault.exchange()
        // Not sent before the copy broke.
        let broken = theMac ? vault.mac : vault.iphone, other = theMac ? vault.iphone : vault.mac, old = await broken.id
        try broken.store.addPerson(named: "Hanna Virtanen")
        try await broken.sync.handOver()

        let again = try await reopen(broken, vault)
        #expect(await again.sync.phase == .off)
        #expect(try again.store.people(now: vault.clock.now).count == 2)
        try await other.add(again)
        try await other.sync.remove(old)
        try await vault.exchange([again, other], rounds: 3)
        for device in [again, other] {
            #expect(try device.store.people(now: vault.clock.now).count == 2)
            #expect(try device.store.graph().notes.values.flatMap { $0 }.map(\.text) == ["Moving to Turku in spring."])
            #expect(try device.store.history.count == 2)
            #expect(try device.store.reviewItems().isEmpty)
        }
        #expect(try await again.sync.importer == (theMac ? again.id : other.id))
        try vault.expectSame([again, other])
    }
}
