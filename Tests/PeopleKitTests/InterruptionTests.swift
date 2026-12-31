import Automerge
import Foundation
import SyncKit
import Testing
@testable import PeopleKit

/// Random sessions in which apps stop in the middle of a step, and devices go
/// back to an older state of their files.
@Suite(.timeLimit(.minutes(30)))
struct InterruptionTests {
    /// A device whose files can be copied and opened again.
    private struct Installed {
        let folder: URL
        var device: TestDevice

        init(_ name: String, _ vault: Vault, folder: URL = Self.newFolder(), secrets: MemorySecrets = MemorySecrets()) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.folder = folder
            device = try TestDevice(name, vault.objects, clock: vault.clock, store: PeopleStore(path: folder.appending(path: "people.db").path, key: nil),
                                    secrets: secrets, folder: folder.appending(path: "sync"))
        }

        static func newFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "people-\(UUID().uuidString)") }

        /// The files as they are now.
        func copy() throws -> URL {
            let copy = Self.newFolder()
            try FileManager.default.copyItem(at: folder, to: copy)
            return copy
        }

        /// Opens the app again, with these files or those it had.
        mutating func reopen(_ vault: Vault, from files: URL? = nil) throws {
            let old = folder
            self = try Installed(device.name, vault, folder: files ?? copy(), secrets: device.secrets)
            try FileManager.default.removeItem(at: old)
        }
    }

    private struct Vault {
        let objects = MemoryObjects(), clock = TestClock()
    }

    /// Stops after SyncKit has edits and before the store knows.
    private func stopWhileHandingOver(_ device: TestDevice) async throws {
        guard await device.sync.engine.phase != .catchingUp, let batch = try device.store.entities.nextBatch() else { return }
        try? await device.sync.make(batch)
    }

    /// Stops while a pack is written.
    private func stopWhileWritingHistory(_ device: TestDevice, attached: Bool) async throws {
        let packs = PackStore(store: device.store)
        guard await device.sync.engine.phase == .on, let month = try packs.openMonths().first, let (pack, items) = try packs.begin(month: month) else { return }
        guard let id = SyncKit.EntityID(kind: "pack", name: pack.name) else { return }
        try await device.sync.engine.edit(id) { try $0.put(obj: .ROOT, key: "month", value: .String(month)) }
        if attached { _ = try await device.sync.engine.attach(Wire.compress(Wire.encode(items)), to: id, as: "items") }
    }

    /// Set PEOPLE_SEEDS to run more sessions than the usual few.
    static let seeds = Int(ProcessInfo.processInfo.environment["PEOPLE_SEEDS"] ?? "") ?? 4

    @Test(arguments: 0..<seeds, [false, true]) func nothingThatWasSyncedIsLost(seed: Int, goingBack: Bool) async throws {
        var random = SeededGenerator(seed: UInt64(seed) + 70_000)
        let vault = Vault()
        var installed = [try Installed("Mac", vault), try Installed("iPhone", vault), try Installed("iPad", vault)]
        defer { for one in installed { try? FileManager.default.removeItem(at: one.folder) } }
        try await installed[0].device.sync.handOver()
        try await installed[0].device.sync.engine.start(savedCode: RecoveryCode())
        for other in installed.dropFirst() { try await installed[0].device.add(other.device) }

        // What each device made since its last sync, and what is safe.
        var fresh = installed.map { _ in Set<String>() }, safe: Set<String> = [], deleted: Set<String> = []
        var backup: (place: Int, files: URL)?
        for step in 0..<90 {
            vault.clock.advance(3600)
            let place = Int.random(in: 0..<3, using: &random), device = installed[place].device, store = device.store
            let graph = try store.graph(), one = graph.people.keys.sorted().randomElement(using: &random)
            let note = graph.notes.values.joined().map(\.id).sorted().randomElement(using: &random)
            switch Int.random(in: 0..<21, using: &random) {
            case 0, 1: fresh[place].insert(try store.addPerson(named: "Person \(step)").rawValue)
            case 2, 3:
                if let one {
                    // Some are about two people.
                    let other = step.isMultiple(of: 3) ? graph.people.keys.sorted().randomElement(using: &random) : nil
                    fresh[place].insert(try store.addNote("Note \(step)", about: one, also: other.map { [$0: step.isMultiple(of: 2)] } ?? [:]).rawValue)
                }
            case 13:
                if let one {
                    try store.setCircle(SocialCircle.allCases.randomElement(using: &random), of: one)
                    try store.setGoodToKnow("Fact \(step)", from: graph.person(one)?.goodToKnow ?? "", of: one)
                }
            case 4: if let note { try store.setNote(note, text: "Edited \(step)") }
            case 5: if let note { try store.delete(note); deleted.insert(note.rawValue) }
            case 6:
                if let one { try store.link(phone("0171 555000\(step % 10)"), to: one) }
                if step.isMultiple(of: 2) { try store.unlink(phone("0171 555000\(step % 7)"), movingTo: step.isMultiple(of: 4) ? one : nil) }
            case 7, 8:
                let id = "message \(step)", month = Int.random(in: 9...12, using: &random)
                _ = try installed[0].device.store.history.save([text(id, phone("0171 5550001"), "Text \(step)", at: date(2026, month, 5))])
                fresh[0].insert(id)
            case 16:
                let photos = installed[0].device.store.photos
                try photos.save(.signal, of: phone("0171 555000\(step % 5)"), version: "\(step)") { TestPicture.data(UInt8(step)) }
                if .random(using: &random) { try photos.remove(.signal, except: [phone("0171 555000\(step % 5)")]) }
            case 17:
                // Stops while a photo is written.
                if await installed[0].device.sync.engine.phase == .on, let (_, data, entity) = try installed[0].device.store.photos.begin(), let id = photoID(entity) {
                    _ = try await installed[0].device.sync.engine.attach(data, to: id, as: "image")
                }
                try installed[0].reopen(vault)
            case 18: if let one { try store.setPhoto(#require(PreparedPhoto(TestPicture.data(UInt8(100 + step)))), of: one) }
            case 19:
                if let one, step.isMultiple(of: 3) { try store.removePhoto(of: one) }
                // Stops after SyncKit has a photo and before the store knows.
                if await device.sync.engine.phase != .catchingUp, let (_, person, data) = try store.nextPicked() { _ = try? await device.sync.engine.attach(data, to: person.synced, as: Field.photoBlob) }
                try installed[place].reopen(vault)
            case 9:
                try await stopWhileHandingOver(device)
                try installed[place].reopen(vault)
            case 10:
                try await stopWhileWritingHistory(installed[0].device, attached: .random(using: &random))
                try installed[0].reopen(vault)
            case 11:
                // SyncKit has news, and the store never hears of it.
                try await device.sync.handOver()
                _ = try? await device.sync.engine.sync()
                try installed[place].reopen(vault)
            case 12:
                await vault.objects.setFailAfter(Int.random(in: 0..<30, using: &random))
                _ = try? await device.sync.syncWithFiles()
                await vault.objects.setFailAfter(nil)
                try installed[place].reopen(vault)
            default:
                // The files go on while the edits sync.
                async let files: Void = device.sync.transfer()
                try await device.sync.sync()
                try await files
                try await device.sync.syncWithFiles()
                guard await device.sync.engine.phase == .on, try await !device.sync.engine.hasUnsentEdits() else { break }
                safe.formUnion(fresh[place])
                fresh[place] = []
            }
            if goingBack, step == 40 { backup = (place, try installed[place].copy()) }
            if step == 70, let backup {
                try installed[backup.place].reopen(vault, from: backup.files)
                fresh[backup.place] = []
            }
        }
        // A device that went back may wait a week for what the store doesn't show.
        for _ in 0..<6 {
            vault.clock.advance(2 * 86400)
            for one in installed { try await one.device.sync.syncWithFiles() }
        }

        let shown = try installed.map { try $0.device.shown() }
        let histories = try installed.map { one in
            var items: Set<String> = []
            try one.device.store.history.forEach { items.insert($0.id) }
            return items
        }
        func picked(_ one: Installed) throws -> [Photo] { try one.device.store.photos.picked(of: one.device.store.entities.records(.person)) }
        for (place, one) in installed.enumerated() {
            let found = histories[place].union(shown[place].map(\.id.rawValue))
            #expect(safe.subtracting(deleted).subtracting(found).isEmpty, "\(one.device.name) lost something")
            #expect(shown[place] == shown[0], "\(one.device.name) shows something else")
            #expect(histories[place] == histories[0], "\(one.device.name) has another history")
            #expect(try one.device.store.photos.all() == installed[0].device.store.photos.all(), "\(one.device.name) has other photos")
            #expect(try picked(one) == picked(installed[0]), "\(one.device.name) has other photos that were chosen")
            // One that hadn't gone up when its device went back is lost.
            let missing = try one.device.store.missingPicked()
            #expect(try await one.device.sync.engine.blobsInStore(missing.compactMap(BlobReference.init)).isEmpty, "\(one.device.name) lacks a photo that is in the store")
            #expect(goingBack || missing.isEmpty)
            #expect(try one.device.store.waitingEdits == 0)
            #expect(try await one.device.sync.historyProgress().isReady)
        }
    }
}
