#if os(macOS)
import PeopleImport
import PeopleKit
import SwiftUI

/// The mailboxes this Mac reads.
struct EmailAccounts: View {
    let open: (MailAccount) -> Void
    @Environment(AppModel.self) private var model
    @State private var form: MailForm.Start?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Email")
            Card {
                ForEach(model.mail.accounts) { account in
                    // Not a button, because the row can have one of its own.
                    row(account).onTapGesture { open(account) }
                        .accessibilityAction(named: "Details") { open(account) }
                }
                Button("Add email") { form = .init() }.buttonStyle(.pill(.quiet)).padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
        .sheet(item: $form) { MailForm(start: $0) }
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "adding") { form = .init(address: "owen@gmail.com") } }
        #endif
    }

    @ViewBuilder private func row(_ account: MailAccount) -> some View {
        let count = model.mail.summaries[account.id]?.count ?? 0
        switch model.mail.status[account.id] ?? .idle {
        case .idle:
            AccountRow(symbol: "envelope", title: account.address, detail: "\(count.formatted()) email\(count == 1 ? "" : "s")", opens: true) { Connected() }
        case let .reading(new):
            AccountRow(symbol: "envelope", title: account.address, detail: new > 0 ? "Updating, \(new.formatted()) new" : "Updating…", opens: true) {}
        case let .needsSignIn(reason):
            AccountRow(symbol: "envelope", title: account.address, detail: reason, needsYou: true, opens: true) {
                Button("Sign in") { form = .init(account) }.buttonStyle(.pill())
            }
        case let .problem(text):
            AccountRow(symbol: "envelope", title: account.address, detail: "\(text). \(model.lastUpdated(model.mail.summaries[account.id]?.updatedAt))", opens: true) {}
        }
    }
}

struct MailboxPage: View {
    let account: MailAccount
    let back: () -> Void
    @Environment(AppModel.self) private var model
    @State private var form: MailForm.Start?
    @State private var confirmsRemoval = false
    @State private var isRemoving = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton("Accounts", action: back)
                VStack(alignment: .leading, spacing: 14) {
                    let summary = model.mail.summaries[account.id] ?? MailSummary()
                    PageTitle(title: account.address, subtitle: model.lastUpdated(summary.updatedAt))
                    Card {
                        FactRow(label: "Emails", value: summary.count.formatted())
                        if let oldest = summary.oldest { FactRow(label: "Oldest", value: oldest.formatted(date: .long, time: .omitted)) }
                        FactRow(label: "Server", value: account.server)
                        FactRow(label: "Reads", value: "Names, dates, subjects and text")
                    }
                    HStack(spacing: 10) {
                        Button("Change password") { form = .init(account) }.buttonStyle(.pill(.plain))
                        Button(isRemoving ? "Removing…" : "Remove account") { confirmsRemoval = true }.buttonStyle(.pill(.plainDanger))
                    }.disabled(isRemoving)
                }
                .frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
            .backPagePadding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.page)
        .sheet(item: $form) { MailForm(start: $0) }
        .confirmationDialog("Remove account?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive, action: remove)
        } message: { Text("Its emails disappear from People. The mailbox stays as it is.") }
    }

    private func remove() {
        isRemoving = true
        Task {
            do {
                try await model.mail.remove(account)
                back()
            } catch {
                isRemoving = false
                model.problem = "Couldn’t remove the account. \(error)"
            }
        }
    }
}

/// Signs in to a mailbox, then shows its emails arriving.
struct MailForm: View {
    struct Start: Identifiable {
        let id = UUID()
        var address = "", server = "", port = 993, username = ""
        var encryption: MailEncryption?
        var isKnown = false

        init(address: String = "") { self.address = address }
        init(_ account: MailAccount) {
            (address, server, port, isKnown) = (account.address, account.server, account.port, true)
            encryption = account.encryption
            username = account.username == account.address ? "" : account.username
        }
    }

    let start: Start
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var password = ""
    @State private var server = ""
    @State private var port = 993
    @State private var encryption: MailEncryption?
    @State private var username = ""
    @State private var isWorking = false
    @State private var problem: String?
    @State private var added: MailAccount?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let added { arriving(added) } else { form }
        }
        .frame(width: 460)
        .foregroundStyle(Theme.ink)
        .background(Theme.page)
        .onAppear {
            (address, server, port, encryption, username) = (start.address, start.server, start.port, start.encryption, start.username)
            if server.isEmpty { server = MailProvider.server(for: address) ?? "" }
        }
    }

    @ViewBuilder private var form: some View {
        Text(start.isKnown ? "Sign in again" : "Add email").font(.system(size: 23, weight: .bold)).tracking(-0.2).padding([.horizontal, .top], 20)
        if let problem { Text(problem).fontWeight(.semibold).colourCard(.yellow, padding: 12).padding([.horizontal, .top], 20) }
        VStack(alignment: .leading, spacing: 0) {
            Card {
                field("Email") { TextField("Email", text: $address, prompt: prompt("you@example.com")).disabled(start.isKnown) }
                field("Password") { SecureField("Password", text: $password, prompt: Text("")) }
            }
            hint.font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.vertical, 12)
            Card {
                field("IMAP server") { TextField("IMAP server", text: $server, prompt: Text("")).disabled(start.isKnown) }
                field("Port") { TextField("Port", value: $port, format: .number.grouping(.never), prompt: Text("")) }
                field("Encryption") {
                    Picker("Encryption", selection: $encryption) {
                        ForEach([nil] + MailEncryption.allCases, id: \.self) { Text(MailModel.name($0)).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                field("Username") { TextField("Username", text: $username, prompt: prompt("Same as email")) }
            }
        }
        .textFieldStyle(.plain)
        .padding(20)
        .autocorrectionDisabled()
        .disabled(isWorking)
        .onChange(of: address) { old, new in
            // Follows the address until someone types a server of their own.
            if server.isEmpty || server == MailProvider.server(for: old) { server = MailProvider.server(for: new) ?? "" }
        }
        HStack(spacing: 10) {
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(.pill(.plain)).keyboardShortcut(.cancelAction)
            Button(isWorking ? "Signing in…" : "Sign in", action: signIn).buttonStyle(.pill()).keyboardShortcut(.defaultAction)
                .disabled(isWorking || trimmed(address).isEmpty || password.isEmpty || trimmed(server).isEmpty)
        }.padding([.horizontal, .bottom], 20)
    }

    private func prompt(_ text: String) -> Text { Text(text).foregroundStyle(Theme.muted) }

    private func field(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(label).fontWeight(.semibold).frame(width: 100, alignment: .leading).accessibilityHidden(true)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 16).frame(minHeight: 40)
    }

    @ViewBuilder private var hint: some View {
        let provider = MailProvider.find(address: address, server: trimmed(server))
        switch provider?.password {
        case .unsupported: Text("\(provider?.name ?? "This provider") doesn’t work yet")
        case let .appPassword(page):
            HStack(spacing: 6) {
                Text("\(provider?.name ?? "This provider") needs an app password")
                if let page { Link("Create one", destination: page).fontWeight(.semibold).foregroundStyle(Theme.accent) }
            }
        case nil where MailServer(host: trimmed(server), port: port).isOnThisComputer: Text("Use the password shown in the app that runs this server")
        case .normal, nil: Text("Attachments and newsletters are left out")
        }
    }

    private func arriving(_ account: MailAccount) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("You’re signed in").font(.system(size: 23, weight: .bold)).tracking(-0.2)
            switch model.mail.status[account.id] ?? .idle {
            case let .reading(count):
                Text(count == 0 ? "Looking for emails…" : "\(count.formatted()) emails so far").foregroundStyle(Theme.muted)
                ProgressView().progressViewStyle(.linear)
            case .idle: Text("\((model.mail.summaries[account.id]?.count ?? 0).formatted()) emails added").foregroundStyle(Theme.muted)
            case let .needsSignIn(reason): Text(reason).foregroundStyle(Theme.muted)
            case let .problem(text): Text(text).foregroundStyle(Theme.muted)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.defaultAction)
            }
        }.padding(20)
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func signIn() {
        isWorking = true
        problem = nil
        Task {
            let name = trimmed(username)
            do {
                added = try await model.mail.signIn(address: trimmed(address), password: password, server: trimmed(server), port: port, encryption: encryption, username: name.isEmpty ? nil : name)
            } catch { problem = MailModel.explain(error, MailServer(host: trimmed(server), port: port, encryption: encryption)) }
            isWorking = false
        }
    }
}
#endif
