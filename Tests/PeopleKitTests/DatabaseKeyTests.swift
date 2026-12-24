import Foundation
import Testing
@testable import PeopleKit

@Suite struct DatabaseKeyTests {
    private let file = FileManager.default.temporaryDirectory.appending(path: "people-\(UUID().uuidString).db")

    @Test func theKeyIsMadeOnceAndStays() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let secrets = MemorySecrets(), key = try secrets.databaseKey(for: file)
        #expect(key.count == 32)
        _ = try PeopleStore(path: file.path, key: key)
        #expect(try secrets.databaseKey(for: file) == key)
        #expect(try MemorySecrets().databaseKey(for: file.appendingPathExtension("other")) != key)
    }

    /// Such as in a build that may not look where another one saved the key.
    @Test func aDatabaseWithoutItsKeyGetsNoNewOne() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let secrets = MemorySecrets()
        _ = try PeopleStore(path: file.path, key: secrets.databaseKey(for: file))
        let before = try Data(contentsOf: file), others = MemorySecrets()
        #expect(throws: DatabaseKeyMissing.self) { try others.databaseKey(for: file) }
        #expect(try others.read("database-key") == nil)
        #expect(try Data(contentsOf: file) == before)
    }
}
