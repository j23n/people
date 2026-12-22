#if os(iOS)
import AVFoundation
import EventKitUI
import MessageUI
import PeopleKit
import SwiftUI
import VisionKit

/// Apple's own message sheet. Only the recipient is filled in.
struct MessageComposer: UIViewControllerRepresentable {
    let to: Identity
    /// Called with whether Send was pressed.
    let onFinish: (Bool) -> Void
    static var isAvailable: Bool { MFMessageComposeViewController.canSendText() }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.recipients = [to.value]
        controller.messageComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish) }

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onFinish: (Bool) -> Void
        init(_ onFinish: @escaping (Bool) -> Void) { self.onFinish = onFinish }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) { onFinish(result == .sent) }
    }
}

/// Apple's own email sheet. Only the recipient is filled in.
struct MailComposer: UIViewControllerRepresentable {
    let to: Identity
    let onFinish: (Bool) -> Void
    static var isAvailable: Bool { MFMailComposeViewController.canSendMail() }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.setToRecipients([to.value])
        controller.mailComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onFinish: (Bool) -> Void
        init(_ onFinish: @escaping (Bool) -> Void) { self.onFinish = onFinish }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: (any Error)?) { onFinish(result == .sent) }
    }
}

/// Apple's own event sheet, which needs no calendar permission.
struct EventEditor: UIViewControllerRepresentable {
    let person: Person
    let date: Date
    /// Called with what the calendar calls the event, if it was saved.
    let onFinish: (String?) -> Void

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.title = person.name
        event.startDate = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        event.endDate = event.startDate.addingTimeInterval(3600)
        let controller = EKEventEditViewController()
        controller.eventStore = store
        controller.event = event
        controller.editViewDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: EKEventEditViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish) }

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let onFinish: (String?) -> Void
        init(_ onFinish: @escaping (String?) -> Void) { self.onFinish = onFinish }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            onFinish(action == .saved ? controller.event?.calendarItemExternalIdentifier : nil)
        }
    }
}

struct ScanPage: View {
    let onCode: (PairingCode) -> Void
    let typeInstead: () -> Void
    let cancel: () -> Void
    @State private var canScan: Bool?

    var body: some View {
        VStack(spacing: 20) {
            Button("Cancel", action: cancel).fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            Group {
                if canScan == true { Scanner(onCode: onCode) } else if canScan == false {
                    Text("Allow the camera in Settings, or type the code.").multilineTextAlignment(.center).padding(24)
                } else { Color.clear }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.1)).clipShape(.rect(cornerRadius: 26))
            Text("Scan the code").font(.system(size: 26, weight: .bold))
            Text("On your other device, open Sync and choose Add a device.")
            Button("Type the code", action: typeInstead).buttonStyle(.pill(.raised(.plum), fills: true))
        }
        .foregroundStyle(.white).padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(hex: 0x17141C))
        .task {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            canScan = DataScannerViewController.isSupported && DataScannerViewController.isAvailable
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let onCode: (PairingCode) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) { controller.stopScanning() }
    func makeCoordinator() -> Coordinator { Coordinator(onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (PairingCode) -> Void
        private var isDone = false
        init(_ onCode: @escaping (PairingCode) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
            for case let .barcode(barcode) in added {
                guard !isDone, let code = barcode.payloadStringValue.flatMap({ PairingCode($0) }) else { continue }
                isDone = true
                onCode(code)
            }
        }
    }
}
#endif
