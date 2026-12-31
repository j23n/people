import Crypto
import Foundation

/// The pictures for Days. Each is in a file of its own, so that a change to
/// someone doesn't write them all again (docs/days.md).
enum DaysPhotos {
    static let folder = "photos"
    /// Three times the largest one in Days, and a bit more.
    static let side = 128

    /// The name of a picture's file. It isn't encrypted, so nobody without the
    /// key can learn from it which picture this is, or whose.
    static func fileName(_ photo: Photo, key: Data) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data("\(photo.id) \(photo.version) \(photo.look)".utf8), using: SymmetricKey(data: key))
        return Data(code.prefix(16)).hex + ".sealed"
    }

    static func path(_ name: String) -> String { "\(folder)/\(name)" }
}

extension PeopleStore {
    /// The pictures for Days: the ones that this app shows.
    public func daysPhotos() throws -> [EntityID: Photo] { try graph().people.compactMapValues(\.photo) }
}

extension SharedFolder {
    /// Writes the new pictures, then the people, and then deletes the pictures
    /// that nobody has any more. Whoever reads meanwhile finds what they look for.
    func write(_ snapshot: DaysSnapshot, photos: [EntityID: Photo], reading read: (Photo) throws -> Data?) throws {
        var snapshot = snapshot, used: Set<String> = []
        let key = try key("days"), here = try names(in: DaysPhotos.folder)
        for index in snapshot.people.indices {
            guard let photo = photos[snapshot.people[index].id] else { continue }
            let name = DaysPhotos.fileName(photo, key: key)
            if !here.contains(name), !used.contains(name) {
                // Without it, Days shows the initials.
                guard let data = try read(photo), let small = PreparedPhoto.small(data, side: DaysPhotos.side) else { continue }
                try write(DaysPhotos.path(name), key: "days") { try SealedFile.seal(small, as: name, with: $0) }
            }
            snapshot.people[index].photo = name
            used.insert(name)
        }
        try write(DaysSnapshot.fileName, key: "days") { try snapshot.sealed(with: $0) }
        for name in here.subtracting(used) { try remove(DaysPhotos.path(name)) }
    }

    func removeDaysSnapshot() throws {
        try remove(DaysSnapshot.fileName)
        try remove(DaysPhotos.folder)
    }
}
