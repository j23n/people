import Automerge
import Foundation
import SyncKit

/// Passes what the person edits to SyncKit, and shows what SyncKit has.
///
/// It also does so before sync is on: SyncKit then holds the entities for this
/// device alone.
public actor PeopleSync {
    static let app = SyncApp(id: "com.j23n.people")

    let store: PeopleStore
    let engine: SyncKit.SyncEngine
    private let clock: @Sendable () -> Date
    var now: Date { clock() }
    private var handingOver: Task<Void, any Error>?
    private var syncing: Task<SyncReport, any Error>?
    var lastReport = SyncReport()
    /// Devices removed each other, and this one can't tell whom to follow.
    var isStuck = false
    var keepingWhatIsHere = true

    init(store: PeopleStore, engine: SyncKit.SyncEngine, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.engine = engine
        self.clock = clock
    }

    // MARK: Edits

    /// Gives SyncKit the edits it doesn't have yet. Works without a
    /// connection. Calls made while one is running wait for it and go on.
    public func handOver() async throws {
        while let running = handingOver { try? await running.value }
        let task = Task { try await handOverAll() }
        handingOver = task
        defer { handingOver = nil }
        try await task.value
    }

    private func handOverAll() async throws {
        // Until this device has read what the vault has, it can't edit it.
        guard await engine.phase != .catchingUp else { return }
        while let batch = try store.entities.nextBatch() {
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

    /// Sends and fetches everything new. `progress` hears how much of the
    /// history is here. Calls made while one is running wait for it and go on.
    @discardableResult
    public func sync(progress: (@Sendable (HistoryProgress) -> Void)? = nil) async throws -> SyncReport {
        while let running = syncing { _ = try? await running.value }
        let task = Task { try await syncAll(progress) }
        syncing = task
        defer { syncing = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func syncAll(_ progress: (@Sendable (HistoryProgress) -> Void)?) async throws -> SyncReport {
        var report = try await exchange()
        guard await engine.phase == .on else { return report }
        try await chooseImporter(report)
        try store.applyExclusions()
        try await loadHistory(progress)
        try await loadPhotos()
        var hasWritten = false
        if try await importsHistory {
            hasWritten = try await writeHistory()
            hasWritten = try await writePhotos() || hasWritten
        }
        // A pack or a photo goes up only after the edit that names it.
        if hasWritten { report = try await exchange() }
        else if try store.entities.waitingEdits > 0 { report = try await exchange() }
        try await uploadFiles()
        return report
    }

    /// Sends and fetches edits.
    private func exchange() async throws -> SyncReport {
        try await handOver()
        let last = try store.entities.lastHandedOver
        do {
            let report = try await engine.sync()
            try remember(report)
            try await show(report)
            if try await !engine.hasUnsentEdits() { try store.entities.sent(through: last) }
            return report
        } catch {
            isStuck = error as? SyncKit.SyncError == .keyringStalemate
            // What came before it failed is there all the same.
            try await show(engine.unhandledChanges())
            throw error
        }
    }

    /// Puts what other devices changed into the store.
    func show(_ report: SyncReport) async throws {
        guard !report.changed.isEmpty else { return try await engine.handled(report) }
        let ids = report.changed.filter { EntityID.Kind(rawValue: $0.kind) != nil }.sorted()
        for start in stride(from: 0, to: ids.count, by: 500) {
            var entities: [SyncedEntity] = []
            for id in ids[start..<min(start + 500, ids.count)] { entities.append(try await entity(id)) }
            try store.entities.receive(entities)
        }
        try await engine.handled(report)
        store.didChange()
    }

    private func entity(_ id: SyncKit.EntityID) async throws -> SyncedEntity {
        let revival = id.isRandom ? try await engine.revival(of: id) : nil
        let content = try await engine.read(id) { try EntityDocument.content(of: id, in: $0, revival: revival) }
        return SyncedEntity(id: id, content: content ?? nil)
    }
}
