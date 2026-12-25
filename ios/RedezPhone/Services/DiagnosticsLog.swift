import Foundation
import UIKit
import MetricKit

/// 持久化診斷記錄：寫在 Application Support/diagnostics.log 的小型環狀緩衝檔。
///
/// 用途：使用者回報「鎖屏後收不到來電」這類只在背景發生的問題時，
/// 可以從「更多 → 診斷記錄」把記錄分享出來，看出 App 何時進背景、保活是否在跑、
/// 註冊何時失效、App 是否被系統終止後重新啟動。
///
/// • 執行緒安全：所有檔案操作都在自己的序列佇列上進行，任何執行緒都可呼叫 `log`。
/// • 時間一律使用手機本地時區（台灣為 +0800）。
/// • 檔案超過上限時只保留後半段，避免無限成長。
/// • 檔案保護等級設為「首次解鎖後可存取」，鎖屏時仍可寫入。
final class DiagnosticsLog: @unchecked Sendable {
    static let shared = DiagnosticsLog()

    /// 檔案大小上限（超過時裁成約一半）
    private let maxBytes = 512 * 1024
    private let queue = DispatchQueue(label: "RedezPhone.diagnostics", qos: .utility)
    private let url: URL
    private let formatter: DateFormatter

    private init() {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        url = dir.appendingPathComponent("diagnostics.log")
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    }

    /// 記錄一行（自動加上本地時間）
    static func log(_ message: String) { shared.append(message) }

    func append(_ message: String) {
        let now = Date()
        queue.async { [self] in
            let line = "\(formatter.string(from: now))  \(message)\n"
            #if DEBUG
            print("[診斷] \(message)")
            #endif
            write(Data(line.utf8))
        }
    }

    private func write(_ data: Data) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil,
                          attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        do {
            let end = try handle.seekToEnd()
            try handle.write(contentsOf: data)
            if Int(end) + data.count > maxBytes { trim() }
        } catch {
            // 寫入失敗（例如裝置尚未首次解鎖）時忽略，不影響 App 運作
        }
    }

    /// 只保留後半段（從完整的一行開始）
    private func trim() {
        guard let data = try? Data(contentsOf: url), data.count > maxBytes / 2 else { return }
        var tail = data.suffix(maxBytes / 2)
        if let nl = tail.firstIndex(of: UInt8(ascii: "\n")) { tail = tail[tail.index(after: nl)...] }
        let header = Data("（較舊的記錄已自動刪除）\n".utf8)
        try? (header + tail).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: url.path)
    }

    /// 讀取全部內容（給「診斷記錄」畫面）
    /// completion 在主執行緒（MainActor）呼叫，可直接更新 SwiftUI 狀態
    func readAll(_ completion: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async { [self] in
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            Task { @MainActor in completion(text) }
        }
    }

    func clear(_ completion: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            try? FileManager.default.removeItem(at: url)
            Task { @MainActor in completion() }
        }
    }
}

// MARK: - App 生命週期與系統事件

/// 記錄 App 啟動、上次是否被終止、螢幕鎖定、記憶體警告與 MetricKit 的結束原因統計。
@MainActor
final class AppLifecycleDiagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = AppLifecycleDiagnostics()

    /// UserDefaults：記錄上次 App 最後所處的狀態，用來判斷「上次是怎麼結束的」
    private static let lastStateKey = "redez.diag.lastState"
    private var started = false

    func start() {
        guard !started else { return }
        started = true

        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let appState: String = {
            switch UIApplication.shared.applicationState {
            case .active: return "前景"
            case .inactive: return "非作用中"
            case .background: return "背景"
            @unknown default: return "未知"
            }
        }()
        DiagnosticsLog.log("===== App 啟動 v\(version)(\(build)) pid=\(ProcessInfo.processInfo.processIdentifier) 啟動時狀態=\(appState) iOS \(UIDevice.current.systemVersion) =====")

        let defaults = UserDefaults.standard
        switch defaults.string(forKey: Self.lastStateKey) {
        case "background":
            DiagnosticsLog.log("⚠️ 上次 App 在「背景」時結束，未收到正常結束通知：可能被系統回收（記憶體/看門狗）、被 Xcode 停止、當機，或被使用者從多工畫面滑掉")
        case "foreground":
            DiagnosticsLog.log("⚠️ 上次 App 在「前景」時結束，未收到正常結束通知：可能當機、被看門狗終止或被 Xcode 停止")
        case "terminated":
            DiagnosticsLog.log("上次 App 正常結束（收到 willTerminate）")
        default:
            break
        }
        markState(UIApplication.shared.applicationState == .background ? "background" : "foreground")

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(willTerminate), name: UIApplication.willTerminateNotification, object: nil)
        nc.addObserver(self, selector: #selector(memoryWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        nc.addObserver(self, selector: #selector(locked), name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        nc.addObserver(self, selector: #selector(unlocked), name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)

        MXMetricManager.shared.add(self)
    }

    /// 給 scenePhase 使用：記下目前是前景或背景
    func markState(_ state: String) {
        UserDefaults.standard.set(state, forKey: Self.lastStateKey)
    }

    @objc private func willTerminate() {
        DiagnosticsLog.log("App 即將結束（willTerminate）")
        markState("terminated")
    }
    @objc private func memoryWarning() { DiagnosticsLog.log("⚠️ 收到記憶體不足警告") }
    @objc private func locked() { DiagnosticsLog.log("螢幕已鎖定（受保護資料不可用）") }
    @objc private func unlocked() { DiagnosticsLog.log("螢幕已解鎖（受保護資料可用）") }

    // MARK: MetricKit（系統彙整的結束原因與當機/卡頓報告；通常隔天或下次啟動時送達）
    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads {
            guard let exits = p.applicationExitMetrics else { continue }
            let bg = exits.backgroundExitData, fg = exits.foregroundExitData
            DiagnosticsLog.log("MetricKit 結束統計 \(p.timeStampBegin.formatted())–\(p.timeStampEnd.formatted())："
                + "背景[正常 \(bg.cumulativeNormalAppExitCount)、記憶體上限 \(bg.cumulativeMemoryResourceLimitExitCount)、"
                + "記憶體壓力 \(bg.cumulativeMemoryPressureExitCount)、CPU \(bg.cumulativeCPUResourceLimitExitCount)、"
                + "看門狗 \(bg.cumulativeAppWatchdogExitCount)、背景任務逾時 \(bg.cumulativeBackgroundTaskAssertionTimeoutExitCount)、"
                + "鎖定檔案 \(bg.cumulativeSuspendedWithLockedFileExitCount)、當機 \(bg.cumulativeBadAccessExitCount + bg.cumulativeIllegalInstructionExitCount)、"
                + "異常 \(bg.cumulativeAbnormalExitCount)] "
                + "前景[正常 \(fg.cumulativeNormalAppExitCount)、看門狗 \(fg.cumulativeAppWatchdogExitCount)、"
                + "記憶體 \(fg.cumulativeMemoryResourceLimitExitCount)、當機 \(fg.cumulativeBadAccessExitCount + fg.cumulativeIllegalInstructionExitCount)、"
                + "異常 \(fg.cumulativeAbnormalExitCount)]")
        }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            for c in p.crashDiagnostics ?? [] {
                DiagnosticsLog.log("MetricKit 當機報告：exception=\(c.exceptionType?.stringValue ?? "-") signal=\(c.signal?.stringValue ?? "-") 原因=\(c.terminationReason ?? "-")")
            }
            for h in p.hangDiagnostics ?? [] {
                DiagnosticsLog.log("MetricKit 卡頓報告：持續 \(h.hangDuration.formatted())")
            }
            for c in p.cpuExceptionDiagnostics ?? [] {
                DiagnosticsLog.log("MetricKit CPU 例外：CPU 時間 \(c.totalCPUTime.formatted())")
            }
        }
    }
}
