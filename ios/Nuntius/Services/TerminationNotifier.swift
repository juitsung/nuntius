import UIKit
import UserNotifications

/// App 被使用者從多工畫面滑掉時，iOS 會完全停止 App，之後就收不到來電（免費帳號無法避免）。
/// 這裡在收到 willTerminate 時排一則本機通知，提醒使用者重新開啟 App。
/// 註：App 必須在背景執行中（背景待機開啟）被滑掉，iOS 才會送出 willTerminate。
@MainActor
final class TerminationNotifier: NSObject {
    static let shared = TerminationNotifier()
    private var started = false
    private let requestId = "redez.terminated"

    func start() {
        guard !started else { return }
        started = true
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DiagnosticsLog.log("通知權限：\(granted ? "已允許" : "未允許")")
        }
        // 重新開啟 App 後，把舊的提醒收掉
        center.removeDeliveredNotifications(withIdentifiers: [requestId])
        center.removePendingNotificationRequests(withIdentifiers: [requestId])
        NotificationCenter.default.addObserver(self, selector: #selector(willTerminate),
                                               name: UIApplication.willTerminateNotification, object: nil)
    }

    @objc private func willTerminate() {
        // 只有已設定帳號、開啟「註冊此分機」且開啟背景待機時才提醒
        let standby = UserDefaults.standard.object(forKey: BackgroundKeepAlive.settingKey) as? Bool ?? true
        let store = AccountStore()
        guard standby, store.isRegistrationEnabled, store.load() != nil else { return }

        let content = UNMutableNotificationContent()
        content.title = tr("Nuntius 已關閉", "Nuntius was closed")
        content.body = tr("目前無法接聽來電，點此重新開啟以恢復待機。", "You can’t receive calls now. Tap to reopen and stay available.")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: requestId, content: content, trigger: trigger))
        DiagnosticsLog.log("App 被關閉：已排程「重新開啟」提醒通知")
    }
}
