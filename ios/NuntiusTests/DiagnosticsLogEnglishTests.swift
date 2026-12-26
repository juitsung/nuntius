import XCTest
@testable import Nuntius

/// The diagnostics log is always in English, even when the UI is in Traditional Chinese
@MainActor
final class DiagnosticsLogEnglishTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var store: AccountStore!

    override func setUp() async throws {
        L10n.setForTest(.chinese)
        suiteName = "redez.tests.log.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = AccountStore(defaults: defaults, passwords: MemoryPasswordStorage())
    }

    override func tearDown() async throws {
        L10n.setForTest(.chinese)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func clearLog() async {
        await withCheckedContinuation { c in DiagnosticsLog.shared.clear { c.resume() } }
    }

    private func readLog() async -> String {
        await withCheckedContinuation { c in DiagnosticsLog.shared.readAll { c.resume(returning: $0) } }
    }

    func testLogIsEnglishWhenUIIsTraditionalChinese() async {
        XCTAssertEqual(RegistrationState.ok.label, "已註冊")   // UI text is still Chinese
        await clearLog()

        var acc = SIPAccount.labDefault
        acc.blfEntries = [BLFEntry(number: "196")]
        store.save(acc, password: "pw")
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults,
                                    messageStore: MessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(suiteName), defaults: defaults))
        await waitUntil { phone.registration == .ok && phone.voicemail.summary != nil }

        phone.setBLFRefreshInterval(.seconds30)
        phone.checkVoicemail()
        phone.handleVoicemail(.terminated(reason: "Not Found"))
        var native = phone.nativeSettings
        native.callKitEnabled = false
        native.contactNames = false
        phone.updateNativeSettings(native)
        phone.dialFromSystem("1002", source: "Test")
        await waitUntil { phone.activeCall?.state == .connected }
        phone.hangup()
        await waitUntil { phone.activeCall == nil }
        // Chinese reason on screen, English reason in the log
        var ended = CallInfo(id: UUID(), remote: PjsipSIPEngine.unknownUser, state: .ended("408 Request Timeout（PBX 無回應，本機逾時）"))
        ended.endReasonForLog = "408 Request Timeout (no response from PBX, local timeout)"
        phone.engine(CountingSIPEngine(), callChanged: ended)
        await waitUntil { phone.lastError != nil }
        XCTAssertEqual(phone.lastError, "通話結束：408 Request Timeout（PBX 無回應，本機逾時）")
        phone.setRegistrationEnabled(false)
        phone.handleVoicemail(.subscribing)

        let log = await readLog()
        for expected in ["Registration: Registering → Registered",
                         "Voicemail: new 2, old 5 (query response)",
                         "Extension status auto-refresh: 60 s → 30 s",
                         "Integration settings: nativeCallScreen=off, contactNames=off",
                         "Dial requested by Test: 1002",
                         "Call ended: unknown (408 Request Timeout (no response from PBX, local timeout))",
                         "User turned off \"Register this extension\""] {
            XCTAssertTrue(log.contains(expected), "Missing in log: \(expected)")
        }
        let chinese = log.split(separator: "\n").filter { LogText.containsChinese(String($0)) }
        XCTAssertTrue(chinese.isEmpty, "Log lines in Chinese: \(chinese)")
    }

    func testLogNamesStayEnglishWhileLabelsFollowTheUI() {
        let states: [RegistrationState] = [.none, .progress, .ok, .cleared, .disabled, .failed("撥號失敗"),
                                           .failed("新增帳號失敗：x", log: "Failed to add account: x")]
        for s in states {
            XCTAssertTrue(LogText.containsChinese(s.label))
            XCTAssertFalse(LogText.containsChinese(s.logLabel), s.logLabel)
        }
        XCTAssertEqual(states.last?.logLabel, "Registration failed: Failed to add account: x")
        XCTAssertEqual(RegistrationState.failed("408 Request Timeout").logLabel, "Registration failed: 408 Request Timeout")

        for t in [BLFRefreshTrigger.timer, .manual, .appear, .foreground] {
            XCTAssertFalse(LogText.containsChinese(t.logName))
        }
        for i in BLFRefreshInterval.allCases { XCTAssertFalse(LogText.containsChinese(i.logLabel)) }
        for r in ["Not Found", "Bad Event", "Forbidden", "Timeout", ""] {
            XCTAssertTrue(LogText.containsChinese(VoicemailEvent.explain(r)))
            XCTAssertFalse(LogText.containsChinese(VoicemailEvent.terminated(reason: r).logDescription))
        }
    }

    /// Errors: Chinese on screen, English in the log
    func testErrorsHaveLocalizedAndEnglishText() {
        XCTAssertThrowsError(try PjsipSIPEngine().call("1002")) { error in
            XCTAssertEqual(error.localizedDescription, "尚未設定帳號")
            XCTAssertEqual(LogText.describe(error), "Redez 1 No account is set up")
        }
        let localizedOnly = NSError(domain: "Test", code: 7, userInfo: [NSLocalizedDescriptionKey: "無法完成作業。"])
        XCTAssertEqual(LogText.describe(localizedOnly), "Test 7")
    }
}
