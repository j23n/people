import CoreImage.CIFilterBuiltins
import PeopleKit
import SwiftUI

/// Shows a code to a new device, and asks the owner before letting it in.
struct AddDevicePage: View {
    let onDone: () -> Void
    @Environment(AppModel.self) private var model
    @State private var code = PairingCode()
    @State private var offeredAt = Date()
    @State private var request: JoinRequest?
    @State private var isExpired = false
    @State private var isApproving = false
    @State private var addedName: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Button("Sync", systemImage: "chevron.left") { cancel(); onDone() }.buttonStyle(.plain).fontWeight(.semibold)
                if request != nil || addedName != nil { approval.frame(maxWidth: 520).frame(maxWidth: .infinity) } else { offer }
            }
            .foregroundStyle(Theme.ink)
            .padding(AppModel.isMac ? 32 : 20)
        }
        .background(AppModel.isMac ? Theme.card : Theme.page)
        .task(id: code.text) { await listen() }
        .onDisappear(perform: cancel)
    }

    private var offer: some View {
        let layout = AppModel.isMac ? AnyLayout(HStackLayout(alignment: .center, spacing: 44)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
        return layout {
            VStack(spacing: 10) {
                QRCode(content: code.qrContent).frame(width: 220, height: 220).opacity(isExpired ? 0.1 : 1)
                Text("No camera? Type this instead").font(.system(size: 14))
                Text(code.text).font(.system(size: 20, weight: .bold, design: .monospaced)).textSelection(.enabled)
            }
            .foregroundStyle(Color(hex: 0x16181D))
            .padding(24).background(.white, in: .rect(cornerRadius: 18))
            .padding(AppModel.isMac ? 40 : 20)
            .frame(maxWidth: AppModel.isMac ? 400 : .infinity)
            .background(Theme.sky, in: .rect(cornerRadius: 26))
            VStack(alignment: .leading, spacing: 16) {
                Text("Add a device").font(.system(size: 34, weight: .bold)).tracking(-0.8)
                step(1, "Open the app on the new device, signed in to your iCloud")
                step(2, "Choose Scan a code and point it at this screen")
                step(3, "Approve the new device here")
                if isExpired {
                    Text("The code has expired.").foregroundStyle(Theme.muted)
                    Button("Show a new code") { renew() }.buttonStyle(.pill())
                } else {
                    Text("The code works once and expires at \(model.phrases.time(offeredAt.addingTimeInterval(PairingCode.lifetime))). The secret in it never goes through iCloud.")
                        .foregroundStyle(Theme.muted)
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for the new device").fontWeight(.semibold)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(AppModel.isMac ? Theme.quiet : Theme.card, in: .rect(cornerRadius: 14))
                }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 14) {
            Text("\(number)").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.page).frame(width: 30, height: 30).background(Theme.ink, in: .circle)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    private var approval: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: request?.isMac == true ? "laptopcomputer" : "iphone").font(.system(size: 34, weight: .medium))
                .frame(width: 84, height: 84).background(.white, in: .rect(cornerRadius: 24)).accessibilityHidden(true)
            if let addedName {
                Text("\(addedName) is added").font(.system(size: 30, weight: .bold)).tracking(-0.8)
                Text("It is loading your people now, then the newest chats.")
                Button("Back to Sync", action: onDone).buttonStyle(.pill(.onColour))
            } else if let request {
                Text("Add “\(request.name)”?").font(.system(size: 30, weight: .bold)).tracking(-0.8)
                Text("It will be able to read everything: people, notes, reminders and chat history.")
                HStack(spacing: 8) {
                    Button(isApproving ? "Adding…" : "Approve", systemImage: "touchid") { approve(request) }.buttonStyle(.pill(.onColour, fills: true)).disabled(isApproving)
                    Button("Don’t add") { renew() }.buttonStyle(.pill(.whiteOnColour, fills: true)).disabled(isApproving)
                }
                Text("Not yours? Choose Don’t add, and it gets nothing.").font(.system(size: 14))
            }
        }
        .foregroundStyle(Theme.onColour)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(28).background(Theme.sky, in: .rect(cornerRadius: 26))
    }

    private func listen() async {
        guard let engine = model.engine, !model.isDemo else { return }
        while !Task.isCancelled, request == nil {
            do {
                request = try await engine.joinRequest(for: code, offeredAt: offeredAt)
            } catch SyncError.codeExpired {
                isExpired = true
                return
            } catch SyncError.untrusted {
                model.problem = "Something answered the code that isn’t your new device, so it was turned down."
                renew()
                return
            } catch { /* Offline for a moment. Keep looking until the code expires. */ }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func approve(_ request: JoinRequest) {
        isApproving = true
        Task {
            defer { isApproving = false }
            guard await DeviceOwner.confirm("Add “\(request.name)” to your devices"), let engine = model.engine else { return }
            do {
                try await engine.approve(request, for: code, offeredAt: offeredAt)
                addedName = request.name
                await model.sync()
            } catch {
                model.problem = "“\(request.name)” wasn’t added. \(AppModel.explain(error))"
                renew()
            }
        }
    }

    private func cancel() {
        guard addedName == nil, let engine = model.engine else { return }
        let code = code
        Task { try? await engine.cancelOffer(code) }
    }

    private func renew() {
        cancel()
        (request, isExpired, offeredAt, code) = (nil, false, Date(), PairingCode())
    }
}

struct QRCode: View {
    let content: String

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                .accessibilityElement().accessibilityLabel("Code for the new device to scan")
        }
    }

    private var image: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}
