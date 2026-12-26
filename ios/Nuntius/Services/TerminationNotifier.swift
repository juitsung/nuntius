import UIKit
import UserNotifications

/// When the user swipes the app away in the app switcher, iOS stops it completely and calls no longer come in (unavoidable with a free account).
/// On willTerminate, this schedules a local notification reminding the user to reopen the app.
/// Note: iOS only sends willTerminate if the app was running in the background (background standby on) when it was swiped away.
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
            DiagnosticsLog.log("Notification permission: \(granted ? "granted" : "not granted")")
        }
        // Clear the old reminder once the app is reopened
        center.removeDeliveredNotifications(withIdentifiers: [requestId])
        center.removePendingNotificationRequests(withIdentifiers: [requestId])
        NotificationCenter.default.addObserver(self, selector: #selector(willTerminate),
                                               name: UIApplication.willTerminateNotification, object: nil)
    }

    @objc private func willTerminate() {
        // Remind only if an account is set up and both "Register this extension" and background standby are on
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
        DiagnosticsLog.log("App was closed: scheduled the reminder notification to reopen it")
    }
}
