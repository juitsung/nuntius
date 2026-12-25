import AVFoundation

/// 背景待機：App 退到背景時播放「無聲音訊」，讓 iOS 不把 App 暫停，
/// SIP 連線（REGISTER）因此持續有效，有來電時能透過 CallKit 跳出來電畫面。
///
/// 為什麼這樣做：
///  • iOS 正規的背景來電要靠 PushKit（VoIP 推播）或 Local Push Connectivity，
///    兩者都需要付費 Apple Developer Program 帳號，免費 Apple ID 無法使用。
///  • 本做法使用 Info.plist 的 UIBackgroundModes = audio，免費帳號也可用，
///    適合區網測試；代價是較耗電，且不適合上架 App Store。
///  • App 被使用者從多工畫面滑掉、或手機重新開機後，就收不到來電，需重新開啟 App。
///
/// 執行緒：AVAudioSession 的 setCategory / setActive 可能阻塞數秒
/// （系統記錄會出現「AVAudioSession Hang Risk」），若在主執行緒呼叫，
/// 鎖屏/解鎖切換畫面時可能被 iOS 看門狗以 0x8BADF00D 終止 App。
/// 因此所有音訊工作都在自己的序列佇列上執行。
final class BackgroundKeepAlive: @unchecked Sendable {
    static let shared = BackgroundKeepAlive()
    static let settingKey = "redez.backgroundStandby"

    private let queue = DispatchQueue(label: "RedezPhone.keepAlive", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var buffer: AVAudioPCMBuffer?
    // 以下狀態只在 queue 上存取
    private var isRunning = false
    /// 是否應該保持背景待機（start 後、stop 前為 true）
    private var wanted = false
    private var restartCount = 0

    /// 使用者設定（預設開啟）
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
        // 被其他音訊（例如系統鬧鐘、Siri、電話）中斷：記錄；結束時自動恢復
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                let reasonRaw = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
                DiagnosticsLog.log("⚠️ 音訊被中斷（開始）reason=\(reasonRaw.map(String.init) ?? "-")")
                self.queue.async { self.isRunning = false }
            case .ended:
                let opts = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                DiagnosticsLog.log("音訊中斷結束 shouldResume=\(opts & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0)，嘗試恢復保活")
                self.queue.async { self.restartIfWanted(reason: "中斷結束") }
            @unknown default: break
            }
        }
        // 音訊路由改變（接上/拔掉耳機、藍牙）：只記錄；引擎若因此停止會另外收到 configurationChange
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
            DiagnosticsLog.log("音訊路由改變 reason=\(Self.routeReason(raw)) 輸出=\(outputs)")
        }
        // 音訊組態改變時 AVAudioEngine 會自動停止，必須重新啟動，
        // 否則 iOS 會在幾秒後暫停 App，導致註冊過期、來電時 PBX 回「分機不存在」
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            DiagnosticsLog.log("音訊引擎組態改變（引擎已被系統停止）")
            self?.queue.async { self?.restartIfWanted(reason: "組態改變") }
        }
        // 系統音訊服務重置
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
            DiagnosticsLog.log("⚠️ 系統音訊服務已重置")
            self?.queue.async { self?.restartIfWanted(reason: "音訊服務重置") }
        }
    }

    // MARK: 公開介面（任何執行緒皆可呼叫）

    /// 開始背景待機（App 進入背景且沒有通話時呼叫）。completion 在主執行緒回呼，參數為是否成功。
    func start(completion: (@Sendable (Bool) -> Void)? = nil) {
        guard isEnabled else {
            DiagnosticsLog.log("背景待機已在設定中關閉，不啟動保活")
            completion.map { c in DispatchQueue.main.async { c(false) } }
            return
        }
        queue.async { [self] in
            wanted = true
            let ok = startEngine(reason: "進入背景")
            completion.map { c in DispatchQueue.main.async { c(ok) } }
        }
    }

    /// 停止背景待機（回到前景、或有通話要交給 CallKit 時呼叫）。completion 在主執行緒回呼。
    func stop(reason: String, completion: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            let wasWanted = wanted
            wanted = false
            if isRunning || engine.isRunning {
                player.stop()
                engine.stop()
                isRunning = false
                // 恢復通話用的音訊設定；音訊工作階段的啟用交給 CallKit
                do {
                    try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat,
                                                                    options: [.allowBluetoothHFP])
                } catch {
                    DiagnosticsLog.log("⚠️ 保活停止後恢復通話音訊設定失敗：\(Self.describe(error))")
                }
            }
            if wasWanted { DiagnosticsLog.log("保活停止（\(reason)）") }
            completion.map { c in DispatchQueue.main.async { c() } }
        }
    }

    /// 定時檢查：若無聲音訊被系統停掉，重新啟動。completion（主執行緒）回傳目前狀態描述。
    func ensureRunning(completion: (@Sendable (String) -> Void)? = nil) {
        queue.async { [self] in
            var status: String
            if !wanted {
                status = "未啟用"
            } else if engine.isRunning && player.isPlaying {
                status = "執行中"
            } else {
                DiagnosticsLog.log("⚠️ 心跳發現保活已停止（engine=\(engine.isRunning) player=\(player.isPlaying)），重新啟動")
                isRunning = false
                status = startEngine(reason: "心跳檢查") ? "已重新啟動" : "重新啟動失敗"
            }
            completion.map { c in DispatchQueue.main.async { c(status) } }
        }
    }

    // MARK: 內部（只在 queue 上執行）

    private func restartIfWanted(reason: String) {
        guard wanted else { return }
        isRunning = false
        restartCount += 1
        _ = startEngine(reason: "\(reason)，第 \(restartCount) 次重啟")
    }

    @discardableResult
    private func startEngine(reason: String) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        if isRunning && engine.isRunning && player.isPlaying { return true }
        guard let buffer else { return false }
        let session = AVAudioSession.sharedInstance()
        do {
            // mixWithOthers：不會打斷使用者正在聽的音樂；也讓 App 在背景時仍可啟用音訊工作階段
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])
            try session.setActive(true)
        } catch {
            DiagnosticsLog.log("❌ 保活啟動失敗（\(reason)）：AVAudioSession 啟用錯誤 \(Self.describe(error))")
            return false
        }
        do {
            player.stop()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            engine.prepare()
            try engine.start()
            player.play()
            isRunning = true
            DiagnosticsLog.log("保活啟動成功（\(reason)）取樣率=\(Int(session.sampleRate)) 輸出=\(session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ","))")
            return true
        } catch {
            DiagnosticsLog.log("❌ 保活啟動失敗（\(reason)）：AVAudioEngine 錯誤 \(Self.describe(error))")
            return false
        }
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain) \(ns.code) \(ns.localizedDescription)"
    }

    private static func routeReason(_ raw: UInt) -> String {
        switch AVAudioSession.RouteChangeReason(rawValue: raw) {
        case .newDeviceAvailable: return "新裝置"
        case .oldDeviceUnavailable: return "裝置移除"
        case .categoryChange: return "類別改變"
        case .override: return "覆寫"
        case .wakeFromSleep: return "喚醒"
        case .noSuitableRouteForCategory: return "無可用路由"
        case .routeConfigurationChange: return "路由組態改變"
        default: return "\(raw)"
        }
    }
}
