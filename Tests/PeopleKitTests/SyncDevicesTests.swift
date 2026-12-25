import Foundation
import Testing
@testable import PeopleKit

struct SyncDevicesTests {
    private let owen = phone("0171 2345678")

    private func join(_ new: TestDevice, to old: TestDevice, clock: TestClock, keeping: Bool) async throws {
        let code = PairingCode(app: PeopleSync.app.id), offered = clock.now
        try await new.sync.requestToJoin(with: #require(PairingCode(code.qrContent, app: PeopleSync.app.id)), keepingWhatIsHere: keeping)
        #expect(try await new.sync.continueJoining(with: code) == .waiting)
        _ = try await old.sync.engine.joinRequest(for: code, offeredAt: offered)
        guard case let .confirm(number) = try await new.sync.continueJoining(with: code) else { Issue.record("no number"); return }
        let request = try #require(try await old.sync.engine.joinRequest(for: code, offeredAt: offered))
        #expect(request.confirmation == number)
        try await old.sync.engine.approve(request, for: code, offeredAt: offered)
        try await new.sync.engine.confirmJoining(with: code)
        #expect(try await new.sync.continueJoining(with: code) == .joined)
        try await new.sync.syncWithFiles()
    }

    @Test(arguments: [true, false]) func aNewDeviceKeepsWhatItHasOrNot(keeping: Bool) async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        try mac.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        try await vault.exchange()

        let new = try TestDevice("iPhone", vault.objects, clock: vault.clock)
        try new.store.addPerson(named: "Hanna Virtanen")
        try new.store.history.save([text("2", owen, "Two", at: date(2026, 12, 2))])
        try await join(new, to: vault.mac, clock: vault.clock, keeping: keeping)
        try await vault.exchange([new, vault.mac, vault.iphone])
        #expect(try Set(new.store.people(now: vault.clock.now).map(\.name)) == (keeping ? ["Owen Achebe", "Hanna Virtanen"] : ["Owen Achebe"]))
        #expect(try new.store.history.count == (keeping ? 2 : 1))
        try vault.expectSame([new, vault.mac, vault.iphone])
        #expect(try await vault.mac.sync.overview().devices.count == 3)
    }

    /// The edits wait while the device reads what the vault has.
    @Test func editsWaitWhileItCatchesUp() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        try mac.addPerson(named: "Owen Achebe")
        try await vault.exchange()
        let new = try TestDevice("iPhone", vault.objects, clock: vault.clock), code = PairingCode(app: PeopleSync.app.id), offered = vault.clock.now
        try await new.sync.requestToJoin(with: code, keepingWhatIsHere: true)
        _ = try await new.sync.continueJoining(with: code)
        _ = try await vault.mac.sync.engine.joinRequest(for: code, offeredAt: offered)
        _ = try await new.sync.continueJoining(with: code)
        try await vault.mac.sync.engine.approve(#require(await vault.mac.sync.engine.joinRequest(for: code, offeredAt: offered)), for: code, offeredAt: offered)
        try await new.sync.engine.confirmJoining(with: code)
        #expect(try await new.sync.continueJoining(with: code) == .joined)
        #expect(await new.sync.phase == .catchingUp)
        try new.store.addPerson(named: "Hanna Virtanen")
        try await vault.exchange([new, vault.mac])
        #expect(try mac.people(now: vault.clock.now).count == 2)
        #expect(try new.store.entities.waitingEdits == 0)
    }

    @Test func aChangedCodeIsToldUntilSeen() async throws {
        let vault = try await TestVault(), new = RecoveryCode(), mac = PeopleService(sync: vault.mac.sync), iphone = PeopleService(sync: vault.iphone.sync)
        await #expect(throws: SyncError.wrongCode) { try await mac.changeRecoveryCode(from: RecoveryCode(), to: new) }
        try await mac.changeRecoveryCode(from: vault.code, to: new)
        try await vault.exchange()
        #expect(try await !mac.sync().recoveryCodeChanged)
        for _ in 0..<2 { #expect(try await iphone.sync().recoveryCodeChanged) }
        try await iphone.acknowledgeCodeChange()
        #expect(try await !iphone.sync().recoveryCodeChanged)

        // An earlier version noted it in the store.
        try vault.mac.store.setSetting("sync.codeChanged", to: vault.clock.now)
        #expect(try await mac.sync().recoveryCodeChanged)
        try await mac.acknowledgeCodeChange()
        #expect(try await !mac.sync().recoveryCodeChanged)
    }

    @Test(arguments: [true, false]) func syncIsSetUpAgainWithoutTheCode(onTheMac: Bool) async throws {
        let vault = try await TestVault(), new = RecoveryCode(), first = onTheMac ? vault.mac : vault.iphone, second = onTheMac ? vault.iphone : vault.mac
        try vault.mac.store.addPerson(named: "Owen Achebe", identities: [owen])
        try vault.mac.store.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 11, 1))])
        try await vault.exchange()
        // Not sent before sync is set up again.
        try second.store.addPerson(named: "Hanna Virtanen")

        try await first.sync.startOver(savedCode: new)
        try await first.sync.syncWithFiles()
        #expect(try await first.sync.overview().devices.count == 1)
        await #expect(throws: SyncError.removed) { try await second.sync.syncWithFiles() }
        try await join(second, to: first, clock: vault.clock, keeping: true)
        try await vault.exchange(rounds: 3)
        #expect(try first.store.people(now: vault.clock.now).count == 2)
        for device in [vault.mac, vault.iphone] { #expect(try device.store.history.count == 2) }
        #expect(try await vault.iphone.sync.importer == vault.mac.id)
        try vault.expectSame()

        let third = try TestDevice("iPhone", vault.objects, clock: vault.clock)
        await #expect(throws: SyncError.wrongCode) { try await third.sync.recover(with: RecoveryCode(), keeping: []) }
        try await third.sync.recover(with: new, keeping: [vault.mac.id, vault.iphone.id])
        try await vault.exchange([third, vault.mac])
        #expect(try third.store.people(now: vault.clock.now).count == 2)
        #expect(try third.store.history.count == 2)
    }

    /// What was edited while sync was off goes along when the device joins
    /// again, and what others deleted meanwhile stays deleted.
    @Test func turningSyncOffKeepsEverything() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store, now = vault.clock.now
        let old = try mac.addPerson(named: "Owen Achebe", identities: [owen]), gone = try mac.addNote("Allergic to nuts.", about: old, on: now)
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        try await vault.exchange()
        // Not sent before sync is off.
        try iphone.addPerson(named: "Hanna Virtanen")
        try await PeopleService(sync: vault.iphone.sync).turnOff()
        #expect(await vault.iphone.sync.phase == .off)
        #expect(try iphone.entities.waitingEdits == 0)
        #expect(try iphone.people(now: now).count == 2)
        #expect(try iphone.history.count == 1)

        try iphone.setDetails([.address: "5 Mill Lane"], of: old)
        try await vault.iphone.sync.handOver()
        #expect(try iphone.entities.waitingEdits == 0)
        try mac.delete(gone)
        try mac.history.save([text("2", owen, "Two", at: date(2026, 12, 2))])
        try await vault.exchange([vault.mac])
        #expect(try mac.people(now: now).count == 1)

        try await join(vault.iphone, to: vault.mac, clock: vault.clock, keeping: true)
        try await vault.exchange()
        for store in [mac, iphone] {
            #expect(try store.people(now: now).count == 2)
            #expect(try store.graph().person(old)?.address == "5 Mill Lane")
            #expect(try store.graph().notes[old] == nil)
            #expect(try store.history.count == 2)
            #expect(try store.reviewItems().isEmpty)
        }
        try vault.expectSame()
    }

    /// The other devices still list the ID that it had before.
    @Test func aMacImportsAgainAfterSyncWasOff() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, before = await vault.mac.id
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        try await vault.exchange()
        #expect(try await vault.mac.sync.importer == before)
        try await vault.mac.sync.turnOff()
        #expect(try await vault.mac.sync.importsHistory)
        try mac.history.save([text("2", owen, "Two", at: date(2026, 12, 2))])
        try await join(vault.mac, to: vault.iphone, clock: vault.clock, keeping: true)
        try await vault.exchange()
        let after = await vault.mac.id
        #expect(after != before)
        #expect(try await vault.iphone.sync.overview().devices.map(\.id).contains(before))
        #expect(try await vault.iphone.sync.importer == after)
        for store in [mac, vault.iphone.store] { #expect(try store.history.count == 2) }
        try vault.expectSame()

        try await vault.iphone.sync.remove(before)
        try await vault.exchange()
        #expect(try await vault.mac.sync.importsHistory)
        #expect(try mac.history.count == 2)
    }

    /// The code opens the library that only this device was in.
    @Test func theOnlyDeviceComesBackWithTheCode() async throws {
        let clock = TestClock(), objects = MemoryObjects(), mac = try TestDevice("Mac", objects, clock: clock), code = RecoveryCode()
        try mac.store.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.store.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        try await mac.sync.start(savedCode: code)
        try await mac.sync.syncWithFiles()
        try await mac.sync.turnOff()
        try mac.store.addPerson(named: "Hanna Virtanen")
        try await mac.sync.recover(with: code, keeping: [])
        try await mac.sync.syncWithFiles()
        #expect(try await mac.sync.importsHistory)
        #expect(try await mac.sync.overview().devices.count == 1)

        let new = try TestDevice("iPhone", objects, clock: clock)
        try await mac.add(new)
        #expect(try new.store.people(now: clock.now).count == 2)
        #expect(try new.store.history.count == 1)
    }

    /// Has two devices remove each other, before either sees that the other did.
    private func removeEachOther(_ vault: TestVault) async throws {
        let before = await vault.objects.all, mac = await vault.mac.id, iphone = await vault.iphone.id
        try await vault.mac.sync.remove(iphone)
        let after = await vault.objects.all
        await vault.objects.replace(with: before)
        try await vault.iphone.sync.remove(mac)
        await vault.objects.add(after)
    }

    @Test func aThirdDeviceSettlesWhichOneStays() async throws {
        let vault = try await TestVault(), third = try TestDevice("iPad", vault.objects, clock: vault.clock), service = PeopleService(sync: third.sync)
        try await vault.mac.add(third)
        try await vault.exchange([vault.mac, vault.iphone, third])
        try await removeEachOther(vault)
        try third.store.addPerson(named: "Hanna Virtanen")
        let mac = await vault.mac.id, iphone = await vault.iphone.id
        #expect(try await service.sync().heldFor == [mac, iphone])
        #expect(try third.store.entities.waitingEdits == 1)

        _ = try await service.remove(iphone)
        try await service.trust(mac)
        try await vault.exchange([third, vault.mac], rounds: 3)
        #expect(try await service.sync().heldFor.isEmpty)
        #expect(try vault.mac.store.people(now: vault.clock.now).count == 1)
        await #expect(throws: SyncError.removed) { try await vault.iphone.sync.sync() }
    }

    @Test func theCodeSettlesWhichDevicesStay() async throws {
        let vault = try await TestVault()
        try await removeEachOther(vault)
        #expect(try await vault.mac.sync.sync().isKeyringDisputed)

        let new = try TestDevice("Mac", vault.objects, clock: vault.clock), mac = await vault.mac.id
        let sides = try await PeopleService(sync: new.sync).keyringSides(with: vault.code)
        #expect(sides.count == 2)
        let side = try #require(sides.first { $0.devices.contains { $0.id == mac } })
        try await new.sync.recover(with: vault.code, keeping: side.onEverySide, side: side.id)
        try await vault.exchange([new])
        #expect(try await !new.sync.sync().isKeyringDisputed)
        await #expect(throws: SyncError.removed) { try await vault.iphone.sync.sync() }
    }

    /// Has both devices change the recovery code, before either sees that the
    /// other did. Returns the new codes.
    private func changeBothCodes(_ vault: TestVault, removing: Bool = false) async throws -> (mac: RecoveryCode, iphone: RecoveryCode) {
        let codes = (mac: RecoveryCode(), iphone: RecoveryCode()), before = await vault.objects.all, mac = await vault.mac.id, iphone = await vault.iphone.id
        if removing { try await vault.mac.sync.remove(iphone) }
        try await vault.mac.sync.engine.changeRecoveryCode(from: vault.code, to: codes.mac)
        let after = await vault.objects.all
        await vault.objects.replace(with: before)
        if removing { try await vault.iphone.sync.remove(mac) }
        try await vault.iphone.sync.engine.changeRecoveryCode(from: vault.code, to: codes.iphone)
        await vault.objects.add(after)
        return codes
    }

    @Test func addingADeviceAgainSettlesTwoCodes() async throws {
        let vault = try await TestVault(), codes = try await changeBothCodes(vault), old = await vault.iphone.id
        try vault.mac.store.addPerson(named: "Owen Achebe")
        try vault.iphone.store.addPerson(named: "Hanna Virtanen")
        for device in [vault.mac, vault.iphone] {
            #expect(try await device.sync.syncWithFiles().isKeyringDisputed)
        }
        // The iPhone is still listed with its old code.
        await #expect(throws: SyncError.notReady) { try await vault.mac.sync.keepThisCode() }

        try await join(vault.iphone, to: vault.mac, clock: vault.clock, keeping: true)
        try await vault.mac.sync.remove(old)
        try await vault.exchange(rounds: 3)
        for device in [vault.mac, vault.iphone] {
            #expect(try await !device.sync.sync().isKeyringDisputed)
            #expect(try await device.sync.overview().devices.count == 2)
            #expect(try device.store.people(now: vault.clock.now).count == 2)
        }
        try vault.expectSame()
        let new = try TestDevice("iPad", vault.objects, clock: vault.clock)
        #expect(try await new.sync.engine.keyringSides(with: codes.mac).count == 1)
    }

    /// The iPhone is lost, or stays as it is.
    @Test func keepingOneOfTwoCodesSettlesThem() async throws {
        let vault = try await TestVault()
        _ = try await changeBothCodes(vault, removing: true)
        try vault.mac.store.addPerson(named: "Owen Achebe")
        #expect(try await vault.mac.sync.sync().isKeyringDisputed)
        try await vault.mac.sync.keepThisCode()
        try await vault.exchange([vault.mac])
        #expect(try await !vault.mac.sync.sync().isKeyringDisputed)
        #expect(try await vault.mac.sync.overview().devices.count == 1)
    }

    /// The recovery code settles it then, and nothing else.
    @Test func keepingTheCodeSettlesNoRemovals() async throws {
        let vault = try await TestVault()
        try await removeEachOther(vault)
        try await vault.mac.sync.sync()
        await #expect(throws: SyncError.notReady) { try await vault.mac.sync.keepThisCode() }
        #expect(try await vault.mac.sync.sync().isKeyringDisputed)
    }

    /// The devices that are still there stay.
    @Test(arguments: [true, false]) func theCodeAddsADevice(keeping: Bool) async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        try mac.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        try await vault.exchange()
        let new = try TestDevice("Mac", vault.objects, clock: vault.clock), service = PeopleService(sync: new.sync)
        try new.store.addPerson(named: "Hanna Virtanen")
        try new.store.history.save([text("2", owen, "Two", at: date(2026, 12, 2))])
        await #expect(throws: SyncError.wrongCode) { try await service.keyringSides(with: RecoveryCode()) }
        let sides = try await service.keyringSides(with: vault.code)
        #expect(sides.count == 1)
        _ = try await service.recover(with: vault.code, keeping: sides[0].onEverySide, keepingEdits: keeping, side: nil, acceptingLosses: false)
        let everyone = [new, vault.mac, vault.iphone]
        try await vault.exchange(everyone)
        #expect(try await new.sync.overview().devices.count == 3)
        #expect(try mac.people(now: vault.clock.now).count == (keeping ? 2 : 1))
        #expect(try new.store.history.count == (keeping ? 2 : 1))
        #expect(try await !new.sync.importsHistory)
        try vault.expectSame(everyone)
    }

    /// Conflicts name the device they came from, also once it's gone.
    @Test func devicesHaveNames() async throws {
        let vault = try await TestVault(), mac = vault.mac.store, iphone = vault.iphone.store
        let hanna = try mac.addPerson(named: "Hanna Virtanen")
        try await vault.exchange()
        try mac.edit(hanna) { $0.set(Field.address, "3 Harbour Street") }
        try iphone.edit(hanna) { $0.set(Field.address, "8 Mill Lane") }
        try await vault.exchange()
        let id = await vault.iphone.id
        try await vault.mac.sync.remove(id)
        let names = try await vault.mac.sync.overview().names
        #expect(names[id] == .init(name: "iPhone", isThisDevice: false))
        #expect(names.values.contains { $0.isThisDevice })
    }
}
