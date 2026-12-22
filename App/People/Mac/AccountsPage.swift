#if os(macOS)
import PeopleKit
import SwiftUI

/// Everything this Mac reads that needs signing in, one section per service.
struct AccountsPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageTitle(title: "Accounts")
                if isImporter {
                    EmailAccounts()
                } else {
                    Text("Your other Mac reads these.").foregroundStyle(Theme.muted).padding(4).padding(.top, 14)
                }
            }
            .frame(maxWidth: 640)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
    }

    /// Only one Mac brings in history.
    private var isImporter: Bool { !model.syncStatus.isJoined || model.devices.first { $0.isThisDevice }?.importsHistory != false }
}
#endif
