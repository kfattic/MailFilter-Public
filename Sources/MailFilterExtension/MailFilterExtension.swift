import Foundation
import MailKit

@objc(MailFilterExtension)
final class MailFilterExtension: NSObject, MEExtension {
    func handlerForMessageActions() -> any MEMessageActionHandler {
        MailFilterActionHandler()
    }
}

final class MailFilterActionHandler: NSObject, MEMessageActionHandler {
    var requiredHeaders: [String] {
        ["message-id"]
    }

    func decideAction(
        for message: MEMessage,
        completionHandler: @escaping (MEMessageActionDecision?) -> Void
    ) {
        defer { completionHandler(nil) }

        guard message.state == .received else { return }

        if let received = message.__dateReceived,
           Date().timeIntervalSince(received) > 86400 * 3 {
            return
        }

        let rawID = message.headers?["message-id"]?.first
            ?? message.headers?["Message-ID"]?.first
            ?? ""

        let event = MailKitIncomingEvent(
            messageID: rawID,
            senderRaw: message.fromAddress.rawString,
            subject: message.subject,
            recipientEmails: message.allRecipientAddresses.compactMap { $0.addressString ?? $0.rawString },
            receivedAt: message.__dateReceived ?? Date()
        )

        guard MailKitDropBox.writeEvent(event) else {
            return
        }

        DistributedNotificationCenter.default().postNotificationName(
            MailKitIncomingEvent.notificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
