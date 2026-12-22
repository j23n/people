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

    @Test func theCodeSettlesWhichDevicesStay() async throws {
        let vault = try await TestVault(), third = try TestDevice("iPad", vault.objects, clock: vault.clock)
        try await vault.mac.add(third)
        try await vault.exchange([vault.mac, vault.iphone, third])
        // Neither sees the other's removal in time.
        let before = await vault.objects.all, mac = await vault.mac.id, iphone = await vault.iphone.id
        try await vault.mac.sync.remove(iphone)
        let after = await vault.objects.all
        await vault.objects.replace(with: before)
        try await vault.iphone.sync.remove(mac)
        await vault.objects.add(after)
        await #expect(throws: SyncError.keyringStalemate) { try await third.sync.sync() }
        #expect(try await third.sync.overview().questions == [.removedEachOther(stopsSync: true)])
        try await vault.mac.sync.sync()
        #expect(try await vault.mac.sync.overview().questions == [.removedEachOther(stopsSync: false)])

        let sides = try await third.sync.sides(with: vault.code), side = try #require(sides.first { $0.devices.contains { $0.id == mac } })
        #expect(sides.count == 2)
        try await third.sync.recover(with: vault.code, side: side)
        try await vault.exchange([third], rounds: 2)
        #expect(try await third.sync.overview().questions.isEmpty)
        await #expect(throws: SyncError.removed) { try await vault.iphone.sync.sync() }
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
