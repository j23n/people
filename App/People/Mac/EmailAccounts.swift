#if os(macOS)
import PeopleImport
import PeopleKit
import SwiftUI

/// The mailboxes this Mac reads.
struct EmailAccounts: View {
    @Environment(AppModel.self) private var model
    @State private var form: AccountForm.Start?
    @State private var removing: MailAccount?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Email")
            Card {
                ForEach(model.mail.accounts) { row($0) }
                HStack {
                    Text("Reads names, dates and subjects only").font(.system(size: 14)).foregroundStyle(Theme.muted)
                    Spacer(minLength: 12)
                    Button("Add email") { form = .init() }.buttonStyle(.pill(.quiet))
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        .sheet(item: $form) { AccountForm(start: $0) }
        .confirmationDialog("Remove \(removing?.address ?? "")?", isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { account in
            Button("Remove", role: .destructive) {
                Task { do { try await model.mail.remove(account) } catch { model.problem = "Couldn’t remove the account. \(error)" } }
            }
        } message: { _ in Text("Its emails disappear from People. The mailbox stays as it is.") }
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "adding") { form = .init(address: "owen@gmail.com") } }
        #endif
    }

    private func row(_ account: MailAccount) -> some View {
        HStack(spacing: 12) {
            TwoLines(title: account.address, detail: detail(account))
            Spacer(minLength: 0)
            if case .problem(_, needsSignIn: true) = model.mail.status[account.id] {
                Button("Sign in") { form = .init(address: account.address, server: account.server, port: account.port, username: account.username) }.buttonStyle(.pill(.quiet))
            }
            Button("Remove") { removing = account }.buttonStyle(.pill(.quiet))
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func detail(_ account: MailAccount) -> String {
        switch model.mail.status[account.id] {
        case let .reading(count): return count > 0 ? "Updating, \(count.formatted()) new" : "Updating…"
        case let .problem(text, _): return text
        case let .updated(date?): return "Last updated " + (model.phrases.days(from: date, to: model.now) == 0 ? model.phrases.time(date) : model.phrases.moment(date))
        case .updated(nil), nil: return "Not updated yet"
        }
    }
}

private struct AccountForm: View {
    struct Start: Identifiable {
        let id = UUID()
        var address = "", server = "", port = 993, username = ""
    }

    let start: Start
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var password = ""
    @State private var server = ""
    @State private var port = 993
    @State private var username = ""
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Email address", text: $address).textContentType(.username)
                    SecureField("Password", text: $password)
                } footer: { hint }
                Section {
                    TextField("IMAP server", text: $server)
                    TextField("Port", value: $port, format: .number.grouping(.never))
                    TextField("Username", text: $username, prompt: Text("Same as email address"))
                }
                if let problem { Section { Text(problem).foregroundStyle(Theme.danger) } }
            }
            .formStyle(.grouped)
            .autocorrectionDisabled()
            .disabled(isWorking)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isWorking ? "Signing in…" : "Sign in", action: signIn).keyboardShortcut(.defaultAction)
                    .disabled(isWorking || trimmed(address).isEmpty || password.isEmpty || trimmed(server).isEmpty)
            }.padding(20)
        }
        .frame(width: 460)
        .onAppear {
            (address, server, port, username) = (start.address, start.server, start.port, start.username == start.address ? "" : start.username)
            if server.isEmpty { server = MailProvider.server(for: address) ?? "" }
        }
        .onChange(of: address) { old, new in
            // Follows the address until someone types a server of their own.
            if server.isEmpty || server == MailProvider.server(for: old) { server = MailProvider.server(for: new) ?? "" }
        }
    }

    @ViewBuilder private var hint: some View {
        if let provider = MailProvider.find(address: address, server: trimmed(server)) {
            switch provider.password {
            case .normal: EmptyView()
            case .unsupported: Text("\(provider.name) doesn’t work yet. It needs Microsoft’s own sign-in.")
            case let .appPassword(page):
                HStack(spacing: 4) {
                    Text("\(provider.name) needs an app password.")
                    if let page { Link("Create one", destination: page) }
                }
            }
        }
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func signIn() {
        isWorking = true
        Task {
            let name = trimmed(username)
            problem = await model.mail.signIn(address: trimmed(address), password: password, server: trimmed(server), port: port, username: name.isEmpty ? nil : name)
            isWorking = false
            if problem == nil { dismiss() }
        }
    }
}
#endif
