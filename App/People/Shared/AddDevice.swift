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
        .background(Theme.page)
        .task(id: code.text) { await listen() }
        .onDisappear(perform: cancel)
    }

    /// Small enough on the iPhone that the steps below fit as well.
    private static let codeSize: CGFloat = AppModel.isMac ? 220 : 190

    private var offer: some View {
        let layout = AppModel.isMac ? AnyLayout(HStackLayout(alignment: .center, spacing: 44)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
        return layout {
            VStack(spacing: 10) {
                QRCode(content: code.qrContent).frame(width: Self.codeSize, height: Self.codeSize).opacity(isExpired ? 0.1 : 1)
                Text("Or type this code").font(.system(size: 14))
                Text(code.text).font(.system(size: 20, weight: .bold, design: .monospaced)).fontDesign(.monospaced).textSelection(.enabled)
            }
            .foregroundStyle(Theme.onWhite)
            .padding(AppModel.isMac ? 24 : 18).background(.white, in: .rect(cornerRadius: 20))
            .padding(AppModel.isMac ? 40 : 14)
            .frame(maxWidth: AppModel.isMac ? 400 : .infinity)
            .background(Hue.plum.tint, in: .rect(cornerRadius: 30))
            VStack(alignment: .leading, spacing: 16) {
                Text("Add a device").font(.system(size: 34, weight: .bold)).tracking(-0.3)
                NumberedStep(1, "Open People on the new device")
                NumberedStep(2, "Scan this code")
                NumberedStep(3, "Compare the number on both")
                if isExpired {
                    Text("Code expired").foregroundStyle(Theme.muted)
                    Button("New code") { renew() }.buttonStyle(.pill())
                } else {
                    Text("Expires at \(model.phrases.time(offeredAt.addingTimeInterval(PairingCode.lifetime)))")
                        .foregroundStyle(Theme.muted)
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for the new device…").fontWeight(.semibold)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Theme.card, in: .rect(cornerRadius: 16))
                }
            }
        }
    }

    private var approval: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: AppModel.symbol(of: request?.noun ?? "iPhone")).font(.system(size: 34, weight: .medium))
                .frame(width: 84, height: 84).background(Theme.raised, in: .rect(cornerRadius: 26)).accessibilityHidden(true)
            if let addedName {
                Text("\(addedName) added").font(.system(size: 30, weight: .bold)).tracking(-0.3)
                Button("Done", action: onDone).buttonStyle(.pill(.filled(.plum)))
            } else if let request {
                Text("Add “\(request.name)”?").font(.system(size: 30, weight: .bold)).tracking(-0.3)
                Text("Check that the \(request.noun) shows this number:")
                ComparisonNumber(number: request.confirmation)
                Text("It will be able to read all your people, notes and messages.")
                HStack(spacing: 8) {
                    Button(isApproving ? "Adding…" : "Same number, add it") { approve(request) }.buttonStyle(.pill(.filled(.plum), fills: true)).disabled(isApproving)
                    Button("It’s different") { renew() }.buttonStyle(.pill(.raised(.plum), fills: true)).disabled(isApproving)
                }
            }
        }
        .colourCard(.plum, padding: 28)
    }

    private func listen() async {
        guard let sync = model.devicesSync, !model.isDemo else { return }
        while !Task.isCancelled, request == nil {
            do {
                request = try await sync.joinRequest(for: code, offeredAt: offeredAt)
            } catch SyncError.codeExpired {
                isExpired = true
                return
            } catch SyncError.untrusted {
                model.problem = "An unknown device used the code. Try again with a new one."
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
            guard await DeviceOwner.confirm("Add “\(request.name)” to your devices"), let sync = model.devicesSync else { return }
            do {
                try await sync.approve(request, for: code, offeredAt: offeredAt)
                addedName = request.name
                await model.sync()
            } catch {
                model.problem = "Couldn’t add “\(request.name)”. \(AppModel.explain(error))"
                renew()
            }
        }
    }

    private func cancel() {
        guard addedName == nil, !isApproving, let sync = model.devicesSync else { return }
        let code = code
        Task { try? await sync.cancelOffer(code) }
    }

    private func renew() {
        cancel()
        (request, isExpired, offeredAt, code) = (nil, false, Date(), PairingCode())
    }
}

struct NumberedStep: View {
    let number: Int
    let text: String
    init(_ number: Int, _ text: String) { (self.number, self.text) = (number, text) }

    var body: some View {
        HStack(spacing: 14) {
            Text("\(number)").font(.system(size: 14, weight: .bold)).foregroundStyle(Hue.plum.ink).frame(width: 30, height: 30).background(Hue.plum.tint, in: .circle)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
}

struct QRCode: View {
    let content: String
    var label = "Code for the new device to scan"

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                .accessibilityElement().accessibilityLabel(label)
        }
    }

    private var image: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}
