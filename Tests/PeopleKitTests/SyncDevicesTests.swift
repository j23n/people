import Foundation
import Testing
@testable import PeopleKit

struct SyncDevicesTests {
    private let owen = phone("0171 2345678")

    private func join(_ new: TestDevice, to old: TestDevice, clock: TestClock, keeping: Bool) async throws {
        let code = PairingCode(), offered = clock.now
        try await new.sync.requestToJoin(with: #require(PairingCode(code.qrContent)), keepingWhatIsHere: keeping)
        #expect(try await new.sync.continueJoining(with: code) == .waiting)
        _ = try await old.sync.joinRequest(for: code, offeredAt: offered)
        guard case let .confirm(number) = try await new.sync.continueJoining(with: code) else { Issue.record("no number"); return }
        let request = try #require(try await old.sync.joinRequest(for: code, offeredAt: offered))
        #expect(request.confirmation == number)
        try await old.sync.approve(request, for: code, offeredAt: offered)
        try await new.sync.confirmJoining(with: code)
        #expect(try await new.sync.continueJoining(with: code) == .joined)
        try await new.sync.sync()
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
        let new = try TestDevice("iPhone", vault.objects, clock: vault.clock), code = PairingCode(), offered = vault.clock.now
        try await new.sync.requestToJoin(with: code, keepingWhatIsHere: true)
        _ = try await new.sync.continueJoining(with: code)
        _ = try await vault.mac.sync.joinRequest(for: code, offeredAt: offered)
        _ = try await new.sync.continueJoining(with: code)
        try await vault.mac.sync.approve(#require(await vault.mac.sync.joinRequest(for: code, offeredAt: offered)), for: code, offeredAt: offered)
        try await new.sync.confirmJoining(with: code)
        #expect(try await new.sync.continueJoining(with: code) == .joined)
        #expect(await new.sync.phase == .catchingUp)
        try new.store.addPerson(named: "Hanna Virtanen")
        try await vault.exchange([new, vault.mac])
        #expect(try mac.people(now: vault.clock.now).count == 2)
        #expect(try new.store.entities.waitingEdits == 0)
    }

    @Test func aChangedCodeIsToldUntilSeen() async throws {
        let vault = try await TestVault(), new = RecoveryCode()
        await #expect(throws: SyncError.wrongCode) { try await vault.mac.sync.changeRecoveryCode(from: RecoveryCode(), to: new) }
        try await vault.mac.sync.changeRecoveryCode(from: vault.code, to: new)
        try await vault.exchange()
        #expect(try await vault.mac.sync.overview().questions.isEmpty)
        guard case .codeChanged = try await vault.iphone.sync.overview().questions.first else { Issue.record("not told"); return }
        try await vault.iphone.sync.confirmCodeChange()
        try await vault.exchange()
        #expect(try await vault.iphone.sync.overview().questions.isEmpty)
    }

    @Test(arguments: [true, false]) func syncIsSetUpAgainWithoutTheCode(onTheMac: Bool) async throws {
        let vault = try await TestVault(), new = RecoveryCode(), first = onTheMac ? vault.mac : vault.iphone, second = onTheMac ? vault.iphone : vault.mac
        try vault.mac.store.addPerson(named: "Owen Achebe", identities: [owen])
        try vault.mac.store.history.save([text("1", owen, "One", at: date(2026, 12, 1)), text("2", owen, "Two", at: date(2026, 11, 1))])
        try await vault.exchange()
        // Not sent before sync is set up again.
        try second.store.addPerson(named: "Hanna Virtanen")

        try await first.sync.startOver(savedCode: new)
        try await first.sync.sync()
        #expect(try await first.sync.overview().devices.count == 1)
        #expect(try await first.sync.overview().questions.isEmpty)
        await #expect(throws: SyncError.removed) { try await second.sync.sync() }
        try await join(second, to: first, clock: vault.clock, keeping: true)
        try await vault.exchange(rounds: 3)
        #expect(try first.store.people(now: vault.clock.now).count == 2)
        for device in [vault.mac, vault.iphone] { #expect(try device.store.history.count == 2) }
        #expect(try await vault.iphone.sync.importer == vault.mac.id)
        try vault.expectSame()

        let third = try TestDevice("iPhone", vault.objects, clock: vault.clock)
        await #expect(throws: SyncError.wrongCode) { _ = try await third.sync.recover(with: RecoveryCode(), side: #require(third.sync.sides(with: RecoveryCode()).first)) }
        try await third.sync.recover(with: new, side: #require(third.sync.sides(with: new).first))
        try await vault.exchange([third, vault.mac])
        #expect(try third.store.people(now: vault.clock.now).count == 2)
        #expect(try third.store.history.count == 2)
    }

    @Test func aQuietDeviceIsAskedAbout() async throws {
        let vault = try await TestVault(), id = await vault.iphone.id
        for _ in 0..<13 {
            vault.clock.advance(7 * 86400)
            try await vault.mac.sync.sync()
        }
        let questions = try await vault.mac.sync.overview().questions
        guard case .quiet(id, "iPhone", _) = questions.first else { Issue.record("not asked"); return }
        #expect(!questions[0].stopsSync)
        try await vault.mac.sync.keep(id)
        #expect(try await vault.mac.sync.overview().questions.isEmpty)
        vault.clock.advance(PeopleSync.quietTime + 1)
        try await vault.mac.sync.sync()
        #expect(try await vault.mac.sync.overview().questions.count == 1)
        try await vault.mac.sync.remove(id)
        try await vault.mac.sync.sync()
        #expect(try await vault.mac.sync.overview().questions.isEmpty)
        await #expect(throws: SyncError.removed) { try await vault.iphone.sync.sync() }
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
        let vault = try await TestVault(), third = try TestDevice("iPad", vault.objects, clock: vault.clock)
        try await vault.mac.add(third)
        try await vault.exchange([vault.mac, vault.iphone, third])
        try await removeEachOther(vault)
        try third.store.addPerson(named: "Hanna Virtanen")
        try await third.sync.sync()
        let questions = try await third.sync.overview().questions, mac = await vault.mac.id, iphone = await vault.iphone.id
        #expect(Set(questions.map(\.id)) == ["there \(mac)", "there \(iphone)"])
        #expect(questions.allSatisfy { $0.stopsSync })
        #expect(try third.store.entities.waitingEdits == 1)

        try await third.sync.remove(iphone)
        for question in try await third.sync.overview().questions { if question.id == "there \(mac)" { try await third.sync.keep(mac) } }
        try await vault.exchange([third, vault.mac], rounds: 3)
        #expect(try await third.sync.overview().questions.isEmpty)
        #expect(try vault.mac.store.people(now: vault.clock.now).count == 1)
        await #expect(throws: SyncError.removed) { try await vault.iphone.sync.sync() }
    }

    @Test func theCodeSettlesWhichDevicesStay() async throws {
        let vault = try await TestVault()
        try await removeEachOther(vault)
        try await vault.mac.sync.sync()
        #expect(try await vault.mac.sync.overview().questions == [.disagreement(stopsSync: false)])

        let new = try TestDevice("Mac", vault.objects, clock: vault.clock), mac = await vault.mac.id
        let sides = try await new.sync.sides(with: vault.code)
        #expect(sides.count == 2)
        let side = try #require(sides.first { $0.devices.contains { $0.id == mac } })
        try await new.sync.recover(with: vault.code, side: side)
        try await vault.exchange([new])
        #expect(try await new.sync.overview().questions.isEmpty)
        await #expect(throws: SyncError.removed) { try await vault.iphone.sync.sync() }
    }

    /// Has both devices change the recovery code, before either sees that the
    /// other did. Returns the new codes.
    private func changeBothCodes(_ vault: TestVault, removing: Bool = false) async throws -> (mac: RecoveryCode, iphone: RecoveryCode) {
        let codes = (mac: RecoveryCode(), iphone: RecoveryCode()), before = await vault.objects.all, mac = await vault.mac.id, iphone = await vault.iphone.id
        if removing { try await vault.mac.sync.remove(iphone) }
        try await vault.mac.sync.changeRecoveryCode(from: vault.code, to: codes.mac)
        let after = await vault.objects.all
        await vault.objects.replace(with: before)
        if removing { try await vault.iphone.sync.remove(mac) }
        try await vault.iphone.sync.changeRecoveryCode(from: vault.code, to: codes.iphone)
        await vault.objects.add(after)
        return codes
    }

    @Test func addingADeviceAgainSettlesTwoCodes() async throws {
        let vault = try await TestVault(), codes = try await changeBothCodes(vault), old = await vault.iphone.id
        try vault.mac.store.addPerson(named: "Owen Achebe")
        try vault.iphone.store.addPerson(named: "Hanna Virtanen")
        for device in [vault.mac, vault.iphone] {
            try await device.sync.sync()
            #expect(try await device.sync.overview().questions == [.disagreement(stopsSync: false)])
        }
        // The iPhone is still listed with its old code.
        await #expect(throws: SyncError.notReady) { try await vault.mac.sync.keepThisCode() }

        try await join(vault.iphone, to: vault.mac, clock: vault.clock, keeping: true)
        try await vault.mac.sync.remove(old)
        try await vault.exchange(rounds: 3)
        for device in [vault.mac, vault.iphone] {
            #expect(try await device.sync.overview().questions.isEmpty)
            #expect(try await device.sync.overview().devices.count == 2)
            #expect(try device.store.people(now: vault.clock.now).count == 2)
        }
        try vault.expectSame()
        let new = try TestDevice("iPad", vault.objects, clock: vault.clock)
        #expect(try await new.sync.sides(with: codes.mac).count == 1)
    }

    /// The iPhone is lost, or stays as it is.
    @Test func keepingOneOfTwoCodesSettlesThem() async throws {
        let vault = try await TestVault()
        _ = try await changeBothCodes(vault, removing: true)
        try vault.mac.store.addPerson(named: "Owen Achebe")
        try await vault.mac.sync.sync()
        #expect(try await vault.mac.sync.overview().questions == [.disagreement(stopsSync: false)])
        try await vault.mac.sync.keepThisCode()
        #expect(try await vault.mac.sync.overview().questions.isEmpty)
        try await vault.exchange([vault.mac])
        #expect(try await vault.mac.sync.overview().questions.isEmpty)
        #expect(try await vault.mac.sync.overview().devices.count == 1)
    }

    /// The recovery code settles it then, and nothing else.
    @Test func keepingTheCodeSettlesNoRemovals() async throws {
        let vault = try await TestVault()
        try await removeEachOther(vault)
        try await vault.mac.sync.sync()
        await #expect(throws: SyncError.notReady) { try await vault.mac.sync.keepThisCode() }
        #expect(try await vault.mac.sync.overview().questions == [.disagreement(stopsSync: false)])
    }

    /// The devices that are still there stay.
    @Test func theCodeAddsADevice() async throws {
        let vault = try await TestVault(), mac = vault.mac.store
        try mac.addPerson(named: "Owen Achebe", identities: [owen])
        try mac.history.save([text("1", owen, "One", at: date(2026, 12, 1))])
        try await vault.exchange()
        let new = try TestDevice("Mac", vault.objects, clock: vault.clock)
        try new.store.addPerson(named: "Hanna Virtanen")
        await #expect(throws: SyncError.wrongCode) { try await new.sync.sides(with: RecoveryCode()) }
        let sides = try await new.sync.sides(with: vault.code)
        #expect(sides.count == 1)
        try await new.sync.recover(with: vault.code, side: sides[0])
        let everyone = [new, vault.mac, vault.iphone]
        try await vault.exchange(everyone)
        #expect(try await new.sync.overview().devices.count == 3)
        #expect(try mac.people(now: vault.clock.now).count == 2)
        #expect(try new.store.history.count == 1)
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
