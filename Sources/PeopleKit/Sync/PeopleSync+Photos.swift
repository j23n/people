import Automerge
import Foundation
import SyncKit

/// How photos get to the other devices.
///
/// The Mac that imports writes each to an entity of its own, with the picture
/// as a blob. An entity never changes: another picture gets another one, and
/// the old one is deleted.
extension PeopleSync {
    private static let kind = "photo", content = "image"
    private enum Name { static let source = "source", identity = "identity", version = "version", look = "look" }
    private var photos: PhotoStore { store.photos }

    /// Writes the photos that are only here, and deletes the ones they replace.
    /// Returns whether there was anything to do.
    func writePhotos() async throws -> Bool {
        var changed = false
        for entity in try photos.dropped() {
            try await engine.delete(Self.id(entity))
            try photos.forgetDropped(entity)
            changed = true
        }
        while let (photo, data, entity) = try photos.begin() {
            let id = try Self.id(entity)
            try await engine.edit(id) { document in
                for (key, value) in [(Name.source, photo.source.rawValue), (Name.identity, photo.identity.key), (Name.version, photo.version), (Name.look, photo.look)] {
                    try document.put(obj: .ROOT, key: key, value: .String(value))
                }
            }
            try photos.finish(entity, reference: await engine.attach(data, to: id, as: Self.content).description)
            changed = true
        }
        return changed
    }

    /// Has a photo whose file is damaged written again. Returns whether it was one.
    func rewritePhoto(_ reference: BlobReference) async throws -> Bool {
        guard let entity = try photos.entity(reference: reference.description) else { return false }
        try await engine.delete(Self.id(entity))
        try photos.rewrite(entity)
        return true
    }

    /// Loads the photos that aren't here yet. Those that aren't in the store
    /// yet come another time.
    func loadPhotos() async throws {
        let importsHistory = try await importsHistory, ids = try await engine.entities(kind: Self.kind), known = try photos.known()
        var changed = try photos.dropAllExcept(Set(ids.map(\.name)), importsHistory: importsHistory)
        defer { if changed { store.didChange() } }
        for id in ids where !known.contains(id.name) {
            guard let photo = try await engine.read(id, { try Self.photo(in: $0) }) ?? nil, let reference = try await engine.blobs(of: id)[Self.content] else { continue }
            // What it imported itself counts.
            if importsHistory, try photos.isHere(photo) {
                try photos.drop(id.name)
                continue
            }
            do {
                try await engine.download(reference)
                try photos.load(photo, await engine.read(reference), entity: id.name, reference: reference.description)
                changed = true
            } catch SyncKit.SyncError.notUploadedYet {
                // It never comes when the device that wrote it is gone.
                if importsHistory, let writer = reference.description.split(separator: "/").first, await !engine.devices().contains(where: { $0.id == writer }) { try photos.drop(id.name) }
            } catch is SyncKit.SyncError {}
        }
    }

    /// Nil for one from a source that a later version added.
    private static func photo(in document: Document) throws -> Photo? {
        func text(_ key: String) throws -> String? {
            guard case let .Scalar(.String(text)) = try document.get(obj: .ROOT, key: key) else { return nil }
            return text
        }
        guard let source = try text(Name.source).flatMap(Photo.Source.init), let identity = try text(Name.identity), let version = try text(Name.version), let look = try text(Name.look) else { return nil }
        return Photo(source: source, identity: Identity(key: identity), version: version, look: look)
    }

    private static func id(_ name: String) throws -> SyncKit.EntityID {
        guard let id = SyncKit.EntityID(kind: kind, name: name) else { throw CocoaError(.coderInvalidValue) }
        return id
    }
}
