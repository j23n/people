#if os(macOS)
import PeopleImport
import PeopleKit
import SwiftUI

/// LinkedIn's place on the Accounts page.
struct LinkedInSection: View {
    let open: (LinkedInPage.Place) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("LinkedIn")
            Card { row }
        }
    }

    @ViewBuilder private var row: some View {
        if let summary = model.linkedIn.summary {
            let title = summary.name ?? "LinkedIn"
            if summary.needsToken {
                AccountRow(symbol: Self.symbol, title: title, detail: "Needs a new token", needsYou: true) {
                    Button("Connect again") { open(.renew) }.buttonStyle(.pill())
                }
            } else {
                connected(title, summary).onTapGesture { open(.details) }.accessibilityAction(named: "Details") { open(.details) }
            }
        } else {
            AccountRow(symbol: Self.symbol, title: "LinkedIn", detail: "Not connected") {
                Button("Connect") { open(.connect) }.buttonStyle(.pill(.quiet))
            }
        }
    }

    @ViewBuilder private func connected(_ title: String, _ summary: LinkedInSummary) -> some View {
        switch model.linkedIn.status {
        case .idle where summary.isPreparing:
            AccountRow(symbol: Self.symbol, title: title, detail: "LinkedIn is preparing your data", opens: true) {}
        case .idle:
            AccountRow(symbol: Self.symbol, title: title, detail: "\(summary.messages.formatted()) message\(summary.messages == 1 ? "" : "s")", opens: true) { Connected() }
        case let .reading(new):
            AccountRow(symbol: Self.symbol, title: title, detail: new > 0 ? "Updating, \(new.formatted()) new" : "Updating…", opens: true) {}
        case let .problem(text):
            AccountRow(symbol: Self.symbol, title: title, detail: "\(text). \(model.lastUpdated(summary.updatedAt))", opens: true) {}
        }
    }

    private static let symbol = "person.crop.square"
}

/// The pages behind it.
struct LinkedInPage: View {
    /// `renew` is for an account that only needs another token.
    enum Place: String { case details, connect, renew }

    @Binding var place: Place?
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton("Accounts") { place = nil }
                switch place {
                case .details: LinkedInDetails(place: $place)
                case .connect: ConnectLinkedIn(isRenewal: false) { place = nil }
                case .renew: ConnectLinkedIn(isRenewal: true) { place = nil }
                case nil: EmptyView()
                }
            }
            .foregroundStyle(Theme.ink)
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.page)
    }
}

private struct LinkedInDetails: View {
    @Binding var place: LinkedInPage.Place?
    @Environment(AppModel.self) private var model
    @State private var confirmsDisconnecting = false
    @State private var isDisconnecting = false

    var body: some View {
        let summary = model.linkedIn.summary ?? LinkedInSummary()
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: "LinkedIn", subtitle: summary.isPreparing ? "LinkedIn is preparing your data. This can take a few hours" : model.lastUpdated(summary.updatedAt))
            Card {
                if let name = summary.name { FactRow(label: "Name", value: name) }
                if let connected = summary.connectedAt { FactRow(label: "Connected", value: connected.formatted(date: .long, time: .omitted)) }
                FactRow(label: "Messages", value: summary.messages.formatted())
                if let oldest = summary.oldest { FactRow(label: "Oldest", value: oldest.formatted(date: .long, time: .omitted)) }
                FactRow(label: "Connections", value: summary.connections.formatted())
            }
            HStack(spacing: 10) {
                Button("Change token") { place = .renew }.buttonStyle(.pill(.plain))
                Button(isDisconnecting ? "Disconnecting…" : "Disconnect LinkedIn") { confirmsDisconnecting = true }.buttonStyle(.pill(.plainDanger))
            }.disabled(isDisconnecting)
        }
        .frame(maxWidth: 600).frame(maxWidth: .infinity)
        .confirmationDialog("Disconnect LinkedIn?", isPresented: $confirmsDisconnecting) {
            Button("Disconnect and keep messages") { disconnect(deletingMessages: false) }
            Button("Disconnect and delete messages", role: .destructive) { disconnect(deletingMessages: true) }
        } message: { Text("New messages stop arriving here. Then remove your app on LinkedIn, under Settings, Data privacy, Permitted services.") }
    }

    private func disconnect(deletingMessages: Bool) {
        isDisconnecting = true
        Task {
            do {
                try await model.linkedIn.disconnect(deletingMessages: deletingMessages)
                place = nil
            } catch {
                isDisconnecting = false
                model.problem = "Couldn’t disconnect LinkedIn. \(error)"
            }
        }
    }
}

/// LinkedIn gives everyone their own key to their data, made on its website.
private struct ConnectLinkedIn: View {
    let isRenewal: Bool
    let done: () -> Void
    @Environment(AppModel.self) private var model
    @State private var token = ""
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle(title: isRenewal ? "New LinkedIn token" : "Connect LinkedIn",
                      subtitle: isRenewal ? "Tokens last a year at most" : "LinkedIn offers this to members in the EU, Iceland, Liechtenstein, Norway and Switzerland")
            if !isRenewal {
                step(1, "Create an app on LinkedIn. Any name and logo will do. As its LinkedIn Page, choose Member Data Portability (Member) Default Company", "Create app", "https://www.linkedin.com/developers/apps/new")
                NumberedStep(2, "Under Products, request access to Member Data Portability API (Member)")
            }
            step(isRenewal ? 1 : 3, "Create a token for your app. Tick r_dma_portability_self_serve, then allow it", "Create token", "https://www.linkedin.com/developers/tools/oauth")
            NumberedStep(isRenewal ? 2 : 4, "Paste the access token here. It stays in the Keychain on this Mac")
            HStack(spacing: 10) {
                SecureField("Access token", text: $token).textFieldStyle(.plain).autocorrectionDisabled()
                    .padding(.horizontal, 14).frame(minHeight: 34)
                    .overlay { Capsule().strokeBorder(Theme.muted, lineWidth: 1) }
                    .onSubmit(connect)
                Button(isWorking ? "Checking…" : "Connect", action: connect).buttonStyle(.pill()).keyboardShortcut(.defaultAction).disabled(!canConnect)
            }.padding(.leading, 44)
            if let problem { Text(problem).fontWeight(.semibold).colourCard(.yellow, padding: 12) }
        }
        .frame(maxWidth: 600).frame(maxWidth: .infinity).padding(.top, 20)
    }

    @ViewBuilder private func step(_ number: Int, _ text: String, _ title: String, _ address: String) -> some View {
        HStack(spacing: 14) {
            NumberedStep(number, text)
            Spacer(minLength: 0)
            if let url = URL(string: address) { Button(title) { NSWorkspace.shared.open(url) }.buttonStyle(.pill(.quiet)) }
        }
    }

    private var canConnect: Bool { !isWorking && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func connect() {
        guard canConnect else { return }
        isWorking = true
        problem = nil
        Task {
            problem = await model.linkedIn.connect(token: token)
            isWorking = false
            if problem == nil { done() }
        }
    }
}
#endif
