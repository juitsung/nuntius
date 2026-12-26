import Foundation
import UIKit
import MetricKit

/// Persistent diagnostics log: a small ring-buffer file at Application Support/diagnostics.log.
///
/// Purpose: when a user reports a problem that only happens in the background, such as "no calls after locking the phone",
/// they can share the log from More → Diagnostics Log. It shows when the app went to the background, whether standby was running,
/// when the registration was lost, and whether the app was relaunched after the system terminated it.
///
/// • Thread safety: all file access happens on its own serial queue, so `log` can be called from any thread.
/// • Times are always in the phone's local time zone (+0800 in Taiwan).
/// • When the file exceeds the limit, only the second half is kept so it can't grow forever.
/// • File protection is "available after first unlock", so it can still be written while the phone is locked.
final class DiagnosticsLog: @unchecked Sendable {
    static let shared = DiagnosticsLog()

    /// File size limit (trimmed to about half when exceeded)
    private let maxBytes = 512 * 1024
    private let queue = DispatchQueue(label: "Nuntius.diagnostics", qos: .utility)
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

    /// Logs one line (the local time is added automatically)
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
            // Ignore write failures (e.g. the device hasn't been unlocked since it started); they don't affect the app
        }
    }

    /// Keeps only the second half (starting at a complete line)
    private func trim() {
        guard let data = try? Data(contentsOf: url), data.count > maxBytes / 2 else { return }
        var tail = data.suffix(maxBytes / 2)
        if let nl = tail.firstIndex(of: UInt8(ascii: "\n")) { tail = tail[tail.index(after: nl)...] }
        let header = Data("（較舊的記錄已自動刪除）\n".utf8)
        try? (header + tail).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: url.path)
    }

    /// Reads everything (for the Diagnostics Log screen)
    /// completion is called on the main thread (MainActor), so it can update SwiftUI state directly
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

// MARK: - App lifecycle and system events

/// Logs app launches, whether the last run was terminated, screen locks, memory warnings and MetricKit exit statistics.
@MainActor
final class AppLifecycleDiagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = AppLifecycleDiagnostics()

    /// UserDefaults: the last state the app was in, used to work out how the previous run ended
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

    /// For scenePhase: records whether the app is in the foreground or background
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

    // MARK: MetricKit (exit reasons and crash/hang reports collected by the system; usually delivered the next day or at the next launch)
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
