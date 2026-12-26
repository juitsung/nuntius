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
            print("[diag] \(message)")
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
        let header = Data("(Older entries were removed automatically)\n".utf8)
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
            case .active: return "foreground"
            case .inactive: return "inactive"
            case .background: return "background"
            @unknown default: return "unknown"
            }
        }()
        DiagnosticsLog.log("===== App launch v\(version)(\(build)) pid=\(ProcessInfo.processInfo.processIdentifier) state=\(appState) iOS \(UIDevice.current.systemVersion) =====")

        let defaults = UserDefaults.standard
        switch defaults.string(forKey: Self.lastStateKey) {
        case "background":
            DiagnosticsLog.log("⚠️ Last run ended in the background without a normal termination notice: possibly reclaimed by the system (memory/watchdog), stopped by Xcode, crashed, or swiped away in the app switcher")
        case "foreground":
            DiagnosticsLog.log("⚠️ Last run ended in the foreground without a normal termination notice: possibly crashed, killed by the watchdog, or stopped by Xcode")
        case "terminated":
            DiagnosticsLog.log("Last run ended normally (willTerminate received)")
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
        DiagnosticsLog.log("App will terminate (willTerminate)")
        markState("terminated")
    }
    @objc private func memoryWarning() { DiagnosticsLog.log("⚠️ Memory warning received") }
    @objc private func locked() { DiagnosticsLog.log("Screen locked (protected data unavailable)") }
    @objc private func unlocked() { DiagnosticsLog.log("Screen unlocked (protected data available)") }

    // MARK: MetricKit (exit reasons and crash/hang reports collected by the system; usually delivered the next day or at the next launch)
    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads {
            guard let exits = p.applicationExitMetrics else { continue }
            let bg = exits.backgroundExitData, fg = exits.foregroundExitData
            DiagnosticsLog.log("MetricKit exit counts \(LogText.date(p.timeStampBegin))–\(LogText.date(p.timeStampEnd)): "
                + "background[normal \(bg.cumulativeNormalAppExitCount), memory limit \(bg.cumulativeMemoryResourceLimitExitCount), "
                + "memory pressure \(bg.cumulativeMemoryPressureExitCount), CPU \(bg.cumulativeCPUResourceLimitExitCount), "
                + "watchdog \(bg.cumulativeAppWatchdogExitCount), background task timeout \(bg.cumulativeBackgroundTaskAssertionTimeoutExitCount), "
                + "locked file \(bg.cumulativeSuspendedWithLockedFileExitCount), crash \(bg.cumulativeBadAccessExitCount + bg.cumulativeIllegalInstructionExitCount), "
                + "abnormal \(bg.cumulativeAbnormalExitCount)] "
                + "foreground[normal \(fg.cumulativeNormalAppExitCount), watchdog \(fg.cumulativeAppWatchdogExitCount), "
                + "memory \(fg.cumulativeMemoryResourceLimitExitCount), crash \(fg.cumulativeBadAccessExitCount + fg.cumulativeIllegalInstructionExitCount), "
                + "abnormal \(fg.cumulativeAbnormalExitCount)]")
        }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            for c in p.crashDiagnostics ?? [] {
                DiagnosticsLog.log("MetricKit crash report: exception=\(c.exceptionType?.stringValue ?? "-") signal=\(c.signal?.stringValue ?? "-") reason=\(c.terminationReason ?? "-")")
            }
            for h in p.hangDiagnostics ?? [] {
                DiagnosticsLog.log("MetricKit hang report: duration \(LogText.duration(h.hangDuration))")
            }
            for c in p.cpuExceptionDiagnostics ?? [] {
                DiagnosticsLog.log("MetricKit CPU exception: CPU time \(LogText.duration(c.totalCPUTime))")
            }
        }
    }
}
