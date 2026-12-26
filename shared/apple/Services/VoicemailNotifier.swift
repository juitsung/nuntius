import UIKit
import UserNotifications

/// Voicemail alerts: the app icon badge shows the new message count, and a local notification is sent when it goes up.
@MainActor
final class VoicemailNotifier {
    static let shared = VoicemailNotifier()
    private let requestId = "redez.voicemail"

    /// Updates the app icon badge from the new message count (0 = clear)
    func setBadge(_ count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(max(0, count)) { error in
            if let error { DiagnosticsLog.log("Failed to update the icon badge: \(LogText.describe(error))") }
        }
    }

    /// Alerts when the new message count goes up (a new notification replaces the old one, so they don't pile up)
    func notifyNewMessages(newCount: Int, urgent: Int?) {
        let content = UNMutableNotificationContent()
        content.title = tr("新的語音留言", "New Voicemail")
        var body = tr("語音信箱有 \(newCount) 則新留言", "You have \(newCount) new voicemail message\(newCount == 1 ? "" : "s")")
        if let urgent, urgent > 0 { body += tr("（\(urgent) 則緊急）", " (\(urgent) urgent)") }
        content.body = body + tr("，點此開啟 Nuntius 收聽。", ". Tap to listen in Nuntius.")
        content.sound = .default
        content.badge = NSNumber(value: newCount)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [requestId])
        center.add(UNNotificationRequest(identifier: requestId, content: content, trigger: nil))
    }

    /// All messages have been heard: remove the notification
    func clearNotification() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [requestId])
    }
}
