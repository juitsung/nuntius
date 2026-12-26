import Foundation
import AVFoundation
import AudioToolbox
import UserNotifications

/// When "Use the native iPhone call screen" is off (no CallKit), the app handles these itself:
///  • Call audio: activates playAndRecord / voiceChat and opens the pjsua sound device when a call starts, releases them when it ends
///  • Incoming call in the foreground: ringtone and vibration (until answered, declined or the caller hangs up)
///  • Incoming call in the background: sends a local notification with the caller's name and number; tapping it opens the app's incoming call screen
@MainActor
final class AppCallAudio {
    private unowned let engine: SIPEngine
    private var ringTimer: Timer?
    private var audioActive = false
    static let notificationId = "redez.incomingCall"

    init(engine: SIPEngine) { self.engine = engine }

    // MARK: Call audio
    func activate() {
        guard !audioActive else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            try session.setActive(true)
            audioActive = true
            engine.audioSessionActivated(true)
        } catch {
            DiagnosticsLog.log("⚠️ Failed to activate call audio: \(LogText.describe(error))")
        }
    }

    func deactivate() {
        guard audioActive else { return }
        audioActive = false
        engine.audioSessionActivated(false)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Incoming call alerts
    func startRinging() {
        stopRinging()
        ring()
        let t = Timer(timeInterval: 2.5, repeats: true) { _ in Task { @MainActor in AppCallAudio.ringOnce() } }
        RunLoop.main.add(t, forMode: .common)
        ringTimer = t
    }

    private func ring() { Self.ringOnce() }

    private static func ringOnce() {
        AudioServicesPlayAlertSound(SystemSoundID(1005))         // System sound
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)      // Vibration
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
        content.interruptionLevel = .timeSensitive   // Without the entitlement, iOS automatically falls back to a regular notification
        let request = UNNotificationRequest(identifier: Self.notificationId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { err in
            if let err { DiagnosticsLog.log("⚠️ Incoming call notification failed: \(LogText.describe(err))") }
        }
    }

    func removeIncomingNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationId])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationId])
    }
}
