#if os(iOS)
import EventKitUI
import MessageUI
import PeopleKit
import SwiftUI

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
#endif
