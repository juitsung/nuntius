import AVFoundation

/// Background standby: plays silent audio while the app is in the background so iOS doesn't suspend it.
/// The SIP connection (REGISTER) stays alive, and incoming calls can bring up the call screen through CallKit.
///
/// Why it works this way:
///  • The official way to get calls in the background is PushKit (VoIP push) or Local Push Connectivity.
///    Both require a paid Apple Developer Program account and aren't available with a free Apple ID.
///  • This approach uses UIBackgroundModes = audio in Info.plist, which works with a free account and is fine
///    for testing on a local network. The trade-offs: it uses more battery and isn't suitable for the App Store.
///  • After the user swipes the app away in the app switcher or restarts the phone, calls won't come in until the app is reopened.
///
/// Threading: AVAudioSession's setCategory / setActive can block for several seconds
/// (the system log shows "AVAudioSession Hang Risk"). Calling them on the main thread while the
/// screen is locking or unlocking can make the iOS watchdog kill the app with 0x8BADF00D.
/// So all audio work runs on its own serial queue.
final class BackgroundKeepAlive: @unchecked Sendable {
    static let shared = BackgroundKeepAlive()
    static let settingKey = "redez.backgroundStandby"

    private let queue = DispatchQueue(label: "Nuntius.keepAlive", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var buffer: AVAudioPCMBuffer?
    // The state below is only accessed on queue
    private var isRunning = false
    /// Whether background standby should be running (true after start and before stop)
    private var wanted = false
    private var restartCount = 0

    /// User setting (on by default)
    var isEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.settingKey) as? Bool ?? true
    }

    private init() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        if let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) {
            b.frameLength = b.frameCapacity
            if let ch = b.floatChannelData { ch[0].update(repeating: 0, count: Int(b.frameLength)) }
            buffer = b
        }
        let nc = NotificationCenter.default
        // Interrupted by other audio (e.g. an alarm, Siri or a phone call): log it, and resume automatically when it ends
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                let reasonRaw = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
                DiagnosticsLog.log("⚠️ Audio interrupted (began) reason=\(reasonRaw.map(String.init) ?? "-")")
                self.queue.async { self.isRunning = false }
            case .ended:
                let opts = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                DiagnosticsLog.log("Audio interruption ended shouldResume=\(opts & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0); trying to resume keep-alive")
                self.queue.async { self.restartIfWanted(reason: "interruption ended") }
            @unknown default: break
            }
        }
        // Audio route changed (headphones or Bluetooth connected/disconnected): just log it; if this stops the engine, a separate configurationChange arrives
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
            DiagnosticsLog.log("Audio route changed reason=\(Self.routeReason(raw)) outputs=\(outputs)")
        }
        // AVAudioEngine stops automatically when the audio configuration changes and must be restarted.
        // Otherwise iOS suspends the app within seconds, the registration expires, and the PBX answers calls with "extension not found"
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            DiagnosticsLog.log("Audio engine configuration changed (engine stopped by the system)")
            self?.queue.async { self?.restartIfWanted(reason: "configuration changed") }
        }
        // System audio services were reset
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
            DiagnosticsLog.log("⚠️ System audio services were reset")
            self?.queue.async { self?.restartIfWanted(reason: "audio services reset") }
        }
    }

    // MARK: Public interface (callable from any thread)

    /// Starts background standby (called when the app enters the background with no call). completion runs on the main thread and reports success.
    func start(completion: (@Sendable (Bool) -> Void)? = nil) {
        guard isEnabled else {
            DiagnosticsLog.log("Background standby is off in Settings; not starting keep-alive")
            completion.map { c in DispatchQueue.main.async { c(false) } }
            return
        }
        queue.async { [self] in
            wanted = true
            let ok = startEngine(reason: "entered background")
            completion.map { c in DispatchQueue.main.async { c(ok) } }
        }
    }

    /// Stops background standby (called when returning to the foreground or handing a call to CallKit). completion runs on the main thread.
    func stop(reason: String, completion: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            let wasWanted = wanted
            wanted = false
            if isRunning || engine.isRunning {
                player.stop()
                engine.stop()
                isRunning = false
                // Restore the audio settings used for calls; CallKit takes care of activating the audio session
                do {
                    try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat,
                                                                    options: [.allowBluetoothHFP])
                } catch {
                    DiagnosticsLog.log("⚠️ Failed to restore call audio settings after stopping keep-alive: \(LogText.describe(error))")
                }
            }
            if wasWanted { DiagnosticsLog.log("Keep-alive stopped (\(reason))") }
            completion.map { c in DispatchQueue.main.async { c() } }
        }
    }

    /// Periodic check: restarts the silent audio if the system stopped it. completion (main thread) returns a description of the current state.
    func ensureRunning(completion: (@Sendable (String) -> Void)? = nil) {
        queue.async { [self] in
            var status: String
            if !wanted {
                status = "not enabled"
            } else if engine.isRunning && player.isPlaying {
                status = "running"
            } else {
                DiagnosticsLog.log("⚠️ Heartbeat: keep-alive had stopped (engine=\(engine.isRunning) player=\(player.isPlaying)); restarting")
                isRunning = false
                status = startEngine(reason: "heartbeat check") ? "restarted" : "restart failed"
            }
            completion.map { c in DispatchQueue.main.async { c(status) } }
        }
    }

    // MARK: Internal (runs only on queue)

    private func restartIfWanted(reason: String) {
        guard wanted else { return }
        isRunning = false
        restartCount += 1
        _ = startEngine(reason: "\(reason), restart #\(restartCount)")
    }

    @discardableResult
    private func startEngine(reason: String) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        if isRunning && engine.isRunning && player.isPlaying { return true }
        guard let buffer else { return false }
        let session = AVAudioSession.sharedInstance()
        do {
            // mixWithOthers: doesn't interrupt the user's music, and lets the app activate its audio session from the background
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])
            try session.setActive(true)
        } catch {
            DiagnosticsLog.log("❌ Keep-alive failed to start (\(reason)): AVAudioSession activation error \(LogText.describe(error))")
            return false
        }
        do {
            player.stop()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            engine.prepare()
            try engine.start()
            player.play()
            isRunning = true
            DiagnosticsLog.log("Keep-alive started (\(reason)) sampleRate=\(Int(session.sampleRate)) outputs=\(session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ","))")
            return true
        } catch {
            DiagnosticsLog.log("❌ Keep-alive failed to start (\(reason)): AVAudioEngine error \(LogText.describe(error))")
            return false
        }
    }

    private static func routeReason(_ raw: UInt) -> String {
        switch AVAudioSession.RouteChangeReason(rawValue: raw) {
        case .newDeviceAvailable: return "new device"
        case .oldDeviceUnavailable: return "device removed"
        case .categoryChange: return "category change"
        case .override: return "override"
        case .wakeFromSleep: return "wake from sleep"
        case .noSuitableRouteForCategory: return "no suitable route"
        case .routeConfigurationChange: return "route configuration change"
        default: return "\(raw)"
        }
    }
}
