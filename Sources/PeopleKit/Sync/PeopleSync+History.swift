import Automerge
import Crypto
import Foundation
import SyncKit

/// How imported history gets to the other devices.
///
/// One Mac imports. It writes the history to packs, each an entity of its own
/// with its content as a blob, and replaces them as the history changes. A
/// deleted entity leaves hardly anything behind, so that costs little.
extension PeopleSync {
    private static let kind = "pack", month = "month", content = "items"
    private var packs: PackStore { PackStore(store: store) }

    // MARK: Which Mac imports

    /// Whether what this device imports gets to the others. The others
    /// shouldn't import. True while this device has no sync.
    public var importsHistory: Bool {
        get async throws {
            switch await engine.phase {
            case .off, .removed: true
            case .on, .catchingUp: try await importer == thisDevice
            }
        }
    }

    /// The ID of the device that imports.
    public var importer: String? { get throws { try store.entities.record(.importer)?[string: Field.importer] } }

    /// Lets another device import from now on.
    public func makeImporter(_ device: String) async throws {
        guard try importer != device else { return }
        try store.change { _ = try store.entities.edit(.importer) { $0.set(Field.importer, device) } }
        try await handOver()
    }

    var thisDevice: String? { get async { await engine.devices().first(where: \.isThisDevice)?.id } }

    /// The first Mac imports, and any other once that one is gone.
    func chooseImporter(_ report: SyncReport) async throws {
        let devices = await engine.devices()
        guard let me = devices.first(where: \.isThisDevice), !report.isLeftOut, !report.isWaitingForKeyring, report.behind.isEmpty else { return }
        if let importer = try importer {
            // SyncKit gives a device a new ID when its data went back to a
            // backup, and when it joins again after sync was turned off. Then
            // the old one may still be listed.
            if await engine.writer(importer)?.isThisDevice == true { return try await makeImporter(me.id) }
            if devices.contains(where: { $0.id == importer }) { return }
        }
        if me.kind == "mac" { try await makeImporter(me.id) }
    }

    // MARK: Writing

    /// Writes what is in no pack yet, the newest first, and deletes the packs
    /// it replaces. Returns whether there was anything to do.
    func writeHistory() async throws -> Bool {
        var changed = false
        for pack in try packs.unfinished() {
            try await drop(pack)
            changed = true
        }
        try packs.openOldPacks(now: now)
        for month in try packs.openMonths() {
            while let (pack, items) = try packs.begin(month: month) {
                try await write(pack, Wire.encode(items))
                changed = true
            }
        }
        for pack in try packs.unused() {
            try await drop(pack)
            changed = true
        }
        return try await writeNames() || changed
    }

    private func writeNames() async throws -> Bool {
        let names = try store.history.names(), old = try packs.namePacks()
        let content = try Wire.encode(Dictionary(uniqueKeysWithValues: names.map { ($0.key.key, $0.value) }))
        let hash = Data(SHA256.hash(data: content))
        if try old.isEmpty ? names.isEmpty : old.count == 1 && store.setting("history.names") == hash { return false }
        let pack = PackStore.Pack(name: UUID().uuidString.lowercased(), month: PackStore.names, reference: nil, bytes: content.count)
        try packs.begin(pack)
        try await write(pack, content)
        try store.setSetting("history.names", to: hash)
        for pack in old { try await drop(pack) }
        return true
    }

    private func write(_ pack: PackStore.Pack, _ content: Data) async throws {
        let id = try Self.id(pack.name), month = pack.month
        try await engine.edit(id) { try $0.put(obj: .ROOT, key: Self.month, value: .String(month)) }
        let reference = try await engine.attach(Wire.compress(content), to: id, as: Self.content)
        try packs.finish(pack, reference: reference.description)
    }

    /// Deletes a pack everywhere. Items still in it are written again.
    private func drop(_ pack: PackStore.Pack) async throws {
        try await engine.delete(Self.id(pack.name))
        try packs.open(pack.name)
    }

    /// Sends the packs and the photos. One whose file is damaged is written
    /// again next time.
    func uploadFiles() async throws {
        while true {
            do {
                try await engine.uploadBlobs()
                return
            } catch let SyncKit.SyncError.contentLost(reference) {
                if let pack = try packs.pack(reference: reference.description) { try await drop(pack) } else {
                    var isWrittenAgain = try await rewritePhoto(reference)
                    if !isWrittenAgain { isWrittenAgain = try await attachAgain(reference) }
                    guard isWrittenAgain else { return }
                }
            }
        }
    }

    // MARK: Reading

    /// Loads the packs that aren't here yet, the newest first. Those that
    /// aren't in the store yet come another time.
    func loadHistory() async throws {
        try await listHistory()
        let importsHistory = try await importsHistory
        for pack in try packs.missing() {
            guard let reference = pack.reference.flatMap({ BlobReference($0) }) else { continue }
            do {
                try await engine.download(reference)
                let content = try await Wire.decompress(engine.read(reference))
                if pack.hasNames {
                    let names = try Wire.decode([String: String].self, from: content)
                    try packs.load(pack, Dictionary(uniqueKeysWithValues: names.map { (Identity(key: $0.key), $0.value) }), importsHistory: importsHistory)
                } else {
                    try packs.load(pack, Wire.decode([HistoryItem].self, from: content), importsHistory: importsHistory)
                }
                store.didChange()
            } catch SyncKit.SyncError.notUploadedYet {
                // It never comes when the device that wrote it is gone.
                if importsHistory, let writer = pack.reference?.split(separator: "/").first, await !engine.devices().contains(where: { $0.id == writer }) { try await drop(pack) }
            } catch is SyncKit.SyncError {} catch is DecodingError {}
        }
        if try packs.dropWhatIsGone(importsHistory: importsHistory) { store.didChange() }
        let progress = try historyProgress()
        if progress.isReady, !progress.months.isEmpty { try store.setSetting(Self.arrived, to: true) }
    }

    /// Set once all of the history was here. After that, only new messages
    /// come, which is nothing to tell the person about.
    private static let arrived = "history.arrived"

    /// How much of the history is here, on a device that gets it for the first
    /// time.
    var firstHistory: HistoryProgress? {
        get throws {
            guard try store.setting(Self.arrived, as: Bool.self) != true else { return nil }
            let progress = try historyProgress()
            return progress.isReady ? nil : progress
        }
    }

    /// This device gets the history of another library.
    func expectHistory() throws { try store.setSetting(Self.arrived, to: nil as Bool?) }

    /// Finds out which packs there are.
    func listHistory() async throws {
        let ids = try await engine.entities(kind: Self.kind), known = try packs.known()
        for id in ids where !known.contains(id.name) {
            let month = try await engine.read(id) { document -> String? in
                guard case let .Scalar(.String(month)) = try document.get(obj: .ROOT, key: Self.month) else { return nil }
                return month
            }
            guard let month = month ?? nil, let reference = try await engine.blobs(of: id)[Self.content] else { continue }
            try packs.list(id.name, month: month, reference: reference.description)
        }
        for name in known.subtracting(ids.map(\.name)) { try packs.unlist(name) }
    }

    /// How much of the history is here.
    public func historyProgress() throws -> HistoryProgress { try packs.progress() }

    private static func id(_ name: String) throws -> SyncKit.EntityID {
        guard let id = SyncKit.EntityID(kind: kind, name: name) else { throw CocoaError(.coderInvalidValue) }
        return id
    }
}
