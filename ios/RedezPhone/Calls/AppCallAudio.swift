import Foundation
import AVFoundation
import AudioToolbox
import UserNotifications

/// 關閉「使用 iPhone 原生通話畫面」（不使用 CallKit）時，由 App 自己處理：
///  • 通話音訊：通話開始時啟用 playAndRecord / voiceChat 並開啟 pjsua 音訊裝置，結束時釋放
///  • 前景來電：鈴聲＋震動（直到接聽、拒接或對方掛斷）
///  • 背景來電：送出本機通知「來電：名稱／號碼」，點通知回到 App 的來電畫面
@MainActor
final class AppCallAudio {
    private unowned let engine: SIPEngine
    private var ringTimer: Timer?
    private var audioActive = false
    static let notificationId = "redez.incomingCall"

    init(engine: SIPEngine) { self.engine = engine }

    // MARK: 通話音訊
    func activate() {
        guard !audioActive else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            try session.setActive(true)
            audioActive = true
            engine.audioSessionActivated(true)
        } catch {
            DiagnosticsLog.log("⚠️ 啟用通話音訊失敗：\(error.localizedDescription)")
        }
    }

    func deactivate() {
        guard audioActive else { return }
        audioActive = false
        engine.audioSessionActivated(false)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: 來電提醒
    func startRinging() {
        stopRinging()
        ring()
        let t = Timer(timeInterval: 2.5, repeats: true) { _ in Task { @MainActor in AppCallAudio.ringOnce() } }
        RunLoop.main.add(t, forMode: .common)
        ringTimer = t
    }

    private func ring() { Self.ringOnce() }

    private static func ringOnce() {
        AudioServicesPlayAlertSound(SystemSoundID(1005))         // 系統提示音
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)      // 震動
    }

    func stopRinging() {
        ringTimer?.invalidate()
        ringTimer = nil
    }

    func postIncomingNotification(caller: String) {
        let content = UNMutableNotificationContent()
        content.title = tr("來電：\(caller)", "Incoming call: \(caller)")
        content.body = tr("點此開啟 Nuntius 接聽", "Tap to open Nuntius and answer")
        content.sound = .default
        content.interruptionLevel = .timeSensitive   // 沒有對應權限時 iOS 會自動降為一般通知
        let request = UNNotificationRequest(identifier: Self.notificationId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { err in
            if let err { DiagnosticsLog.log("⚠️ 來電通知失敗：\(err.localizedDescription)") }
        }
    }

    func removeIncomingNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationId])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationId])
    }
}
