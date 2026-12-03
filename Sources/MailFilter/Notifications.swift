import AppKit
import MailFilterCore
import UserNotifications

@MainActor
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifications()
    private var notifiedIDs: Set<String> = []
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                Task { @MainActor in
                    FilterStore().appendLog("WARN  notification permission: \(error.localizedDescription)")
                }
            }
        }
    }

    func notifyKept(decision: FilterDecision) {
        guard UserDefaults.standard.bool(forKey: "notifyOnKeptEmails") else { return }
        guard decision.status == .kept else { return }
        guard Date().timeIntervalSince(decision.receivedAt) < 15 * 60 else { return }
        guard !decision.messageID.isEmpty, notifiedIDs.insert(decision.messageID).inserted else { return }
        if notifiedIDs.count > 200 {
            notifiedIDs.removeAll(keepingCapacity: true)
            notifiedIDs.insert(decision.messageID)
        }

        let content = UNMutableNotificationContent()
        content.title = decision.senderName.isEmpty ? decision.senderEmail : decision.senderName
        content.subtitle = decision.subject
        content.body = "\(decision.accountTag) · \(decision.reason)"
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "mf-kept-\(decision.id.uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run {
            NSApp.activate()
        }
    }
}
