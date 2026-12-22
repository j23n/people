import Foundation

public enum ObjectStoreError: Error, Equatable {
    case alreadyExists(String)
    case notFound(String)
    /// No connection, or no iCloud account. Worth trying again later.
    case unavailable(String)
}

/// Where sealed objects live. Objects are created, read, listed and deleted,
/// but never changed, so two devices can't damage each other's.
public protocol ObjectStore: Sendable {
    /// Names starting with `prefix`, in no particular order.
    func list(_ prefix: String) async throws -> [String]
    func get(_ name: String) async throws -> Data
    /// Throws `alreadyExists` instead of overwriting. Exactly one of two
    /// devices creating the same name at once may succeed.
    func create(_ name: String, _ data: Data) async throws
    /// Does nothing when the object is already gone.
    func delete(_ name: String) async throws
}

/// Keeps objects as files in a folder. Meant for trying sync between two copies
/// of the app on one Mac, without an iCloud container.
public struct FolderObjectStore: ObjectStore {
    let folder: URL

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func url(_ name: String) -> URL { folder.appending(path: name.replacingOccurrences(of: "/", with: "~")) }

    public func list(_ prefix: String) async throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .map { $0.replacingOccurrences(of: "~", with: "/") }
            .filter { $0.hasPrefix(prefix) }
    }

    public func get(_ name: String) async throws -> Data {
        guard let data = try? Data(contentsOf: url(name)) else { throw ObjectStoreError.notFound(name) }
        return data
    }

    public func create(_ name: String, _ data: Data) async throws {
        // Written beside its final name first, so a reader never sees half of it.
        let temporary = folder.appending(path: ".\(UUID().uuidString)")
        try data.write(to: temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try FileManager.default.linkItem(at: temporary, to: url(name))
        } catch {
            if FileManager.default.fileExists(atPath: url(name).path) { throw ObjectStoreError.alreadyExists(name) }
            throw error
        }
    }

    public func delete(_ name: String) async throws {
        do { try FileManager.default.removeItem(at: url(name)) } catch {
            if FileManager.default.fileExists(atPath: url(name).path) { throw error }
        }
    }
}
