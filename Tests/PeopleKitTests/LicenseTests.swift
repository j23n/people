import Foundation
import Testing

struct LicenseTests {
    private struct Resolved: Decodable {
        struct Pin: Decodable { let identity: String }
        let pins: [Pin]
    }

    /// The app shows the license of every package in it.
    @Test func everyPackageHasItsLicense() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pins = try JSONDecoder().decode(Resolved.self, from: Data(contentsOf: root.appending(path: "Package.resolved"))).pins.map(\.identity)
        let page = try String(contentsOf: root.appending(path: "App/People/Shared/Acknowledgments.swift"), encoding: .utf8)
        #expect(!pins.isEmpty)
        for package in pins {
            #expect(page.contains("id: \"\(package)\""), "\(package) isn't listed")
            let license = try String(contentsOf: root.appending(path: "App/People/Licenses/License-\(package).txt"), encoding: .utf8)
            #expect(license.contains("Copyright") || license.contains("Apache License"), "\(package)")
        }
    }
}
