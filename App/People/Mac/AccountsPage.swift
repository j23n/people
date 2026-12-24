#if os(macOS)
import PeopleImport
import PeopleKit
import SwiftUI

/// Everything this Mac reads, one section per service.
struct AccountsPage: View {
    @Environment(AppModel.self) private var model
    @State private var mailbox: MailAccount?
    @State private var signal: SignalPage.Place?
    @State private var linkedIn: LinkedInPage.Place?

    var body: some View {
        if let mailbox {
            MailboxPage(account: mailbox) { self.mailbox = nil }
        } else if signal != nil {
            SignalPage(place: $signal)
        } else if linkedIn != nil {
            LinkedInPage(place: $linkedIn)
        } else {
            overview
                #if DEBUG
                .onAppear {
                    if UserDefaults.standard.bool(forKey: "mailbox") { mailbox = model.mail.accounts.first }
                    signal = UserDefaults.standard.string(forKey: "signal").flatMap(SignalPage.Place.init)
                    linkedIn = UserDefaults.standard.string(forKey: "linkedin").flatMap(LinkedInPage.Place.init)
                }
                #endif
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    PageTitle(title: "Accounts", subtitle: model.importedSoFar == nil ? model.lastUpdated(model.importedAt) : "Updating…", isOnOneLine: true)
                    if isImporter {
                        Button("Update now") { Task { await model.importNow(isAsked: true) } }.buttonStyle(.pill()).disabled(model.importedSoFar != nil)
                    }
                }
                if isImporter {
                    HStack(alignment: .top, spacing: 20) {
                        ThisMac().frame(maxWidth: .infinity)
                        VStack(spacing: 0) {
                            EmailAccounts { mailbox = $0 }
                            SignalSection { signal = $0 }
                            LinkedInSection { linkedIn = $0 }
                        }.frame(maxWidth: .infinity)
                    }
                } else {
                    Text("Your other Mac reads these.").foregroundStyle(Theme.muted).padding(4).padding(.top, 14)
                }
            }
            .pagePadding()
        }
        .background(Theme.page)
    }

    /// Only one Mac brings in history.
    private var isImporter: Bool { !model.syncStatus.isJoined || model.overview.importer == nil || model.overview.importer == model.devices.first { $0.isThisDevice }?.id }
}

/// One account. It turns yellow when it needs the person.
struct AccountRow<Action: View>: View {
    var symbol = ""
    /// Shows the app's own sign, not a symbol.
    var channel: Channel?
    let title: String
    let detail: String
    var needsYou = false
    /// Whether a click on the row opens a page.
    var opens = false
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: 10) {
            Group { if let channel { ChannelIcon(channel: channel, size: 14) } else { Image(systemName: symbol).font(.system(size: 14, weight: .medium)) } }
                .foregroundStyle(needsYou ? Hue.yellow.ink : Hue.plum.ink)
                .frame(width: 30, height: 30)
                .background(needsYou ? Hue.yellow.mid : Hue.plum.tint, in: .rect(cornerRadius: 9))
            TwoLines(title: title, detail: detail)
            Spacer(minLength: 0)
            action
            if opens { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).accessibilityHidden(true) }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .contentShape(.rect)
    }
}

/// Marks an account that works.
struct Connected: View {
    var body: some View { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent).accessibilityLabel("Connected") }
}

/// What macOS keeps, which needs permission but no sign-in.
private struct ThisMac: View {
    @Environment(AppModel.self) private var model
    @State private var counts: [Channel: Int] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("This Mac")
            Card {
                row("person", "Contacts", .contacts, count(model.importReport?.contacts ?? model.graph.people.count, "person", "people"), pane: "Privacy_Contacts")
                if problems[.messages] == .notAllowed || problems[.calls] == .notAllowed {
                    AccountRow(symbol: "bubble.left", title: "Messages and calls", detail: "Needs Full Disk Access. Reopen the app after.", needsYou: true) { settings("Privacy_AllFiles") }
                } else {
                    row("bubble.left", "Messages", .messages, count(counts[.message] ?? 0, "message"))
                    row("phone", "Calls", .calls, count([.phone, .facetime, .facetimeAudio].reduce(0) { $0 + (counts[$1] ?? 0) }, "call"))
                }
                row("calendar", "Calendar", .calendar, count(counts[.meeting] ?? 0, "meeting"), pane: "Privacy_Calendars")
            }
        }
        .task(id: model.revision) {
            let store = model.store
            counts = await Task.detached { (try? store.history.counts()) ?? [:] }.value
        }
    }

    private var problems: [ImportSource: ImportProblem] { model.importReport?.problems ?? [:] }

    private func count(_ number: Int, _ one: String, _ many: String? = nil) -> String {
        "\(number.formatted()) \(number == 1 ? one : many ?? one + "s")"
    }

    @ViewBuilder private func row(_ symbol: String, _ title: String, _ source: ImportSource, _ detail: String, pane: String = "") -> some View {
        switch problems[source] {
        case .notAllowed: AccountRow(symbol: symbol, title: title, detail: "No access", needsYou: true) { settings(pane) }
        case .unreadable: AccountRow(symbol: symbol, title: title, detail: "Couldn’t read them on this version of macOS") {}
        case nil: AccountRow(symbol: symbol, title: title, detail: detail) { Connected() }
        }
    }

    private func settings(_ pane: String) -> some View {
        Button("Open Settings") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
        }.buttonStyle(.pill())
    }
}
#endif
