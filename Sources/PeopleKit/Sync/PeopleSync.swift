import Automerge
import Foundation
import SyncKit

/// Runs one thing after the other, in the order in which they came.
private struct OneByOne {
    private var last: Task<Void, Never>?

    mutating func add<Result: Sendable>(_ work: @escaping @Sendable () async throws -> Result) -> Task<Result, any Error> {
        let before = last
        let task = Task {
            await before?.value
            return try await work()
        }
        last = Task { _ = await task.result }
        return task
    }
}

/// Passes what the person edits to SyncKit, and shows what SyncKit has.
///
/// It also does so before sync is on: SyncKit then holds the entities for this
/// device alone.
public actor PeopleSync {
    static let app = SyncApp(id: "com.j23n.people")

    let store: PeopleStore
    let engine: SyncKit.SyncEngine
    public nonisolated let place: Place
    private let clock: @Sendable () -> Date
    var now: Date { clock() }
    private var handingOver = OneByOne(), syncing = OneByOne(), transferring = OneByOne()
    var keepingWhatIsHere = true

    init(store: PeopleStore, engine: SyncKit.SyncEngine, place: Place, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.engine = engine
        self.place = place
        self.clock = clock
    }

    // MARK: Edits

    /// Gives SyncKit the edits it doesn't have yet. Works without a
    /// connection. Calls made while one is running wait for it and go on.
    public func handOver() async throws { try await handingOver.add { try await self.handOverAll() }.value }

    private func handOverAll() async throws {
        // Until this device has read what the vault has, it can't edit it.
        guard await engine.phase != .catchingUp else { return }
        while true {
            guard let batch = try store.entities.nextBatch() else {
                guard try await attachNextPhoto() else { return }
                continue
            }
            var gone: Set<SyncKit.EntityID> = []
            while true {
                do {
                    try await make(batch, except: gone)
                    break
                } catch let SyncKit.SyncError.deleted(id) where gone.insert(id).inserted {
                    // Another device deleted it before this edit got here.
                }
            }
            var entities: [SyncedEntity] = []
            for id in Set(batch.edits.map(\.id.synced) + batch.deletions.map(\.synced)) { entities.append(try await entity(id)) }
            try store.entities.handedOver(through: batch.number, entities)
            // Before sync is on, nobody waits for them.
            if await engine.phase == .off { try store.entities.sent(through: batch.number) }
            store.didChange()
        }
    }

    /// Has SyncKit make the edits, all or none.
    func make(_ batch: EntityStore.Batch, except gone: Set<SyncKit.EntityID> = []) async throws {
        try await engine.edit(batch.edits.filter { !gone.contains($0.id.synced) }.map { id, steps in
            (id: id.synced, change: { try EntityDocument.apply(steps, to: $0, of: id) })
        }, deleting: batch.deletions.map(\.synced))
    }

    // MARK: What others did

    /// Sends and fetches everything new but files. Calls made while one is
    /// running wait for it and go on.
    @discardableResult
    public func sync() async throws -> SyncReport {
        let task = syncing.add { try await self.syncAll() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func syncAll() async throws -> SyncReport {
        let report = try await exchange()
        guard await engine.phase == .on else { return report }
        try await chooseImporter(report)
        try store.applyExclusions()
        return try store.waitingEdits > 0 ? await exchange() : report
    }

    /// Sends and fetches the imported history and the photos. The first time
    /// may take long, and ``sync()`` can run meanwhile. Calls made while one is
    /// running wait for it and go on.
    public func transfer() async throws {
        let task = transferring.add { try await self.transferAll() }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func transferAll() async throws {
        guard await engine.phase == .on else { return }
        try await loadHistory()
        try await loadPhotos()
        if try await importsHistory {
            var hasWritten = try await writeHistory()
            hasWritten = try await writePhotos() || hasWritten
            // A pack or a photo goes up only after the edit that names it.
            if hasWritten { try await sync() }
        }
        try await uploadFiles()
    }

    /// Sends and fetches edits.
    private func exchange() async throws -> SyncReport {
        try await handOver()
        let last = try store.entities.lastHandedOver
        do {
            let report = try await engine.sync()
            try await show(report)
            if try await !engine.hasUnsentEdits() { try store.entities.sent(through: last) }
            return report
        } catch {
            // What came before it failed is there all the same.
            try await show(engine.unhandledChanges())
            throw error
        }
    }

    /// Puts what other devices changed into the store.
    func show(_ report: SyncReport) async throws {
        let ids = report.changed.filter { EntityID.Kind(rawValue: $0.kind) != nil }.sorted()
        for start in stride(from: 0, to: ids.count, by: 500) {
            var entities: [SyncedEntity] = []
            for id in ids[start..<min(start + 500, ids.count)] { entities.append(try await entity(id)) }
            try store.entities.receive(entities)
        }
        var shown = report
        // The person hasn't read that yet (``acknowledgeCodeChange()``).
        shown.recoveryCodeChanged = false
        try await engine.handled(shown)
        // The store asks about what came back (`report.revived`), and the
        // answer is an edit. SyncKit's `keep(_:)` would answer for the person,
        // on every device.
        if !report.changed.isEmpty { store.didChange() }
    }

    /// What SyncKit has of an entity, or nil when it isn't one that is shown.
    func record(of id: SyncKit.EntityID) async throws -> EntityRecord? {
        guard EntityID.Kind(rawValue: id.kind) != nil else { return nil }
        return try await entity(id).content?.record
    }

    func entity(_ id: SyncKit.EntityID) async throws -> SyncedEntity {
        let revival = id.isRandom ? try await engine.revival(of: id) : nil
        let content = try await engine.read(id) { try EntityDocument.content(of: id, in: $0, revival: revival) }
        return SyncedEntity(id: id, content: content ?? nil)
    }
}
