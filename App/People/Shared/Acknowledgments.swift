import SwiftUI

/// The packages in the app, with their licenses. `License-<package>.txt` holds
/// each one, by the name it has in Package.resolved.
struct AcknowledgmentsPage: View {
    let back: () -> Void
    @State private var opened: Package?

    private struct Package: Hashable {
        let name: String, detail: String, id: String

        var license: String {
            guard let file = Bundle.main.url(forResource: "License-\(id)", withExtension: "txt") else { return "" }
            return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        }
    }

    private static let packages = [
        Package(name: "SQLCipher", detail: "Encrypts the databases", id: "sqlcipher.swift"),
        Package(name: "SyncKit", detail: "Syncs between your devices", id: "synckit"),
        Package(name: "Automerge", detail: "Merges edits", id: "automerge-swift"),
        Package(name: "Swift Crypto", detail: "Used by SyncKit", id: "swift-crypto"),
        Package(name: "SwiftASN1", detail: "Used by Swift Crypto", id: "swift-asn1"),
        Package(name: "PhoneNumberKit", detail: "Reads phone numbers", id: "phonenumberkit"),
        Package(name: "libphonenumber", detail: "Used by PhoneNumberKit", id: "libphonenumber"),
    ]

    var body: some View {
        if let opened { page(opened.name, back: "Acknowledgments") { self.opened = nil } content: { license(opened) } } else {
            page("Acknowledgments", back: "Settings", action: back) {
                Card { ForEach(Self.packages, id: \.id) { package in LinkRow(title: package.name, value: package.detail) { opened = package } } }.padding(.top, 14)
            }
        }
    }

    private func license(_ package: Package) -> some View {
        Text(package.license).font(.system(size: 13, design: .monospaced)).fontDesign(.monospaced).foregroundStyle(Theme.ink).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16).onCard(hasShadow: false).padding(.top, 14)
    }

    private func page(_ title: String, back: String, action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BackButton(back, action: action)
                PageTitle(title: title)
                content()
            }
            .frame(maxWidth: 640)
            .padding(AppModel.isMac ? 32 : 16)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
    }
}
