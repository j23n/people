// swift-tools-version: 6.2
import Foundation
import PackageDescription

let apple: [Platform] = [.macOS, .iOS]

// Automerge ships a prebuilt library for Apple platforms only. On Linux, where
// the tests can also run, Scripts/setup-linux.sh builds the same one from source.
let linuxAutomerge: [LinkerSetting] = [
    .unsafeFlags(["-L\(Context.packageDirectory)/.deps", "-luniffi_automerge"], .when(platforms: [.linux]))
]
#if os(Linux)
let linuxLinkerSettings = linuxAutomerge
#else
let linuxLinkerSettings: [LinkerSetting] = []
#endif

let package = Package(
    name: "People",
    defaultLocalization: "en",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "PeopleKit", targets: ["PeopleKit"]),
        .library(name: "PeopleImport", targets: ["PeopleImport"]),
        .executable(name: "people-scan", targets: ["people-scan"]),
    ],
    dependencies: [
        // The first commit with `bookmark()`, and the one Localcal and LocalGallery have.
        .package(url: "https://github.com/j23n/synckit.git", revision: "5ba607fa3802dff9ecbcf669b3632bd5b194519d"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.4.0"),
        .package(url: "https://github.com/automerge/automerge-swift.git", exact: "0.7.2"),
        .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", from: "4.22.0"),
        .package(url: "https://github.com/marmelroy/PhoneNumberKit.git", from: "4.3.0"),
    ],
    targets: [
        // SyncKit has a CZlib, and two packages can't share a target's name.
        .systemLibrary(name: "CPeopleZlib", providers: [.apt(["zlib1g-dev"])]),
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(
            name: "PeopleKit",
            dependencies: [
                .product(name: "SyncKit", package: "synckit"),
                .product(name: "SyncKitUI", package: "synckit"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Automerge", package: "automerge-swift"),
                .product(name: "SQLCipher", package: "SQLCipher.swift", condition: .when(platforms: apple)),
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
                "CPeopleZlib",
                "PhoneNumberKit",
            ],
            linkerSettings: linuxLinkerSettings
        ),
        .target(name: "PeopleImport", dependencies: ["PeopleKit"]),
        .executableTarget(name: "people-scan", dependencies: ["PeopleKit", "PeopleImport"]),
        .testTarget(name: "PeopleKitTests", dependencies: ["PeopleKit"]),
        .testTarget(name: "PeopleImportTests", dependencies: ["PeopleImport", "PeopleKit"]),
    ]
)
