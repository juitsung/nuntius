import UIKit
import UserNotifications

/// 語音信箱提醒：App 圖示徽章顯示新留言數；新留言增加時送一則本機通知。
@MainActor
final class VoicemailNotifier {
    static let shared = VoicemailNotifier()
    private let requestId = "redez.voicemail"

    /// 依新留言數更新 App 圖示徽章（0 = 清除）
    func setBadge(_ count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(max(0, count)) { error in
            if let error { DiagnosticsLog.log("更新圖示徽章失敗：\(error.localizedDescription)") }
        }
    }

    /// 新留言數增加時提醒（同一則通知會被新的取代，不會堆積）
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

    /// 留言都聽過了：收掉通知
    func clearNotification() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [requestId])
    }
}
