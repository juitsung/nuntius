import XCTest
@testable import Nuntius

/// Fake engine that counts extension status refreshes
final class RefreshCountingEngine: MockSIPEngine {
    private(set) var refreshCount = 0
    var nextReport: BLFRefreshReport?

    @discardableResult
    override func refreshBLF() -> BLFRefreshReport {
        refreshCount += 1
        let normal = super.refreshBLF()
        return nextReport ?? normal
    }
}

@MainActor
final class BLFRefreshTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var store: AccountStore!

    override func setUp() async throws {
        suiteName = "redez.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = AccountStore(defaults: defaults, passwords: MemoryPasswordStorage())
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Saves an account (with a BLF list) and waits for the mock engine to register
    private func registeredController(blf: [String] = ["196", "198"]) async -> (PhoneController, RefreshCountingEngine) {
        var acc = SIPAccount.labDefault
        acc.blfEntries = blf.map { BLFEntry(number: $0) }
        store.save(acc, password: "pw")
        let engine = RefreshCountingEngine()
        let phone = PhoneController(engine: engine, store: store, settingsDefaults: defaults)
        await waitUntil { phone.registration == .ok }
        XCTAssertEqual(phone.registration, .ok)
        return (phone, engine)
    }

    // MARK: Saved settings and backward compatibility

    func testIntervalDefaultsTo60SecondsWhenNeverSaved() {
        XCTAssertNil(defaults.object(forKey: BLFRefreshInterval.key))
        XCTAssertEqual(BLFRefreshInterval.load(from: defaults), .seconds60)
        XCTAssertEqual(BLFRefreshInterval.default.seconds, 60)
    }

    func testIntervalPersists() {
        for interval in BLFRefreshInterval.allCases {
            interval.save(to: defaults)
            XCTAssertEqual(BLFRefreshInterval.load(from: defaults), interval)
        }
        XCTAssertNil(BLFRefreshInterval.off.seconds)
        XCTAssertEqual(BLFRefreshInterval.minutes5.seconds, 300)
    }

    func testUnknownStoredIntervalFallsBackToDefault() {
        defaults.set(7, forKey: BLFRefreshInterval.key)
        XCTAssertEqual(BLFRefreshInterval.load(from: defaults), .default)
        defaults.set("abc", forKey: BLFRefreshInterval.key)
        XCTAssertEqual(BLFRefreshInterval.load(from: defaults), .default)
    }

    func testLabels() {
        XCTAssertEqual(BLFRefreshInterval.allCases.map(\.label), ["關閉", "15 秒", "30 秒", "60 秒", "5 分鐘"])
    }

    // MARK: Scheduling conditions

    func testPolicy() {
        let now = Date()
        func can(_ reg: RegistrationState = .ok, enabled: Bool = true, entries: Bool = true,
                 bg: Bool = false, standby: Bool = true, last: Date? = nil) -> Bool {
            BLFRefreshPolicy.canRefresh(registration: reg, registrationEnabled: enabled, hasEntries: entries,
                                        inBackground: bg, backgroundStandby: standby, lastRefresh: last, now: now)
        }
        XCTAssertTrue(can())
        XCTAssertFalse(can(.progress))
        XCTAssertFalse(can(.failed("408")))
        XCTAssertFalse(can(.disabled, enabled: false))
        XCTAssertFalse(can(enabled: false))
        XCTAssertFalse(can(entries: false))
        // Background: refresh only with background standby on
        XCTAssertTrue(can(bg: true, standby: true))
        XCTAssertFalse(can(bg: true, standby: false))
        // Avoid overlap: no repeat within 3 seconds
        XCTAssertFalse(can(last: now.addingTimeInterval(-1)))
        XCTAssertTrue(can(last: now.addingTimeInterval(-BLFRefreshPolicy.minimumGap)))
    }

    func testProblemSignature() {
        XCTAssertNil(BLFRefreshReport(sent: 3).problemSignature)
        XCTAssertEqual(BLFRefreshReport(sent: 1, recreated: ["198", "196"]).problemSignature, "resubscribed 196, 198")
        XCTAssertEqual(BLFRefreshReport(failed: ["196"]).problemSignature, "could not send SUBSCRIBE 196")
    }

    // MARK: PhoneController scheduling (MockSIPEngine)

    func testTimerUsesSavedInterval() async {
        BLFRefreshInterval.seconds15.save(to: defaults)
        let (phone, _) = await registeredController()
        XCTAssertEqual(phone.blfRefreshInterval, .seconds15)
        XCTAssertEqual(phone.blfRefreshTimerInterval, 15)
    }

    func testChangingIntervalReschedulesAndPersists() async {
        let (phone, _) = await registeredController()
        XCTAssertEqual(phone.blfRefreshTimerInterval, 60)   // Default
        phone.setBLFRefreshInterval(.seconds30)
        XCTAssertEqual(phone.blfRefreshTimerInterval, 30)
        XCTAssertEqual(BLFRefreshInterval.load(from: defaults), .seconds30)
        phone.setBLFRefreshInterval(.off)
        XCTAssertNil(phone.blfRefreshTimerInterval)
        XCTAssertEqual(BLFRefreshInterval.load(from: defaults), .off)
    }

    func testTickRefreshesWhenRegistered() async {
        let (phone, engine) = await registeredController()
        phone.blfRefreshTick()
        XCTAssertEqual(engine.refreshCount, 1)
        // Triggered again within 3 seconds (e.g. the tab opens at the same time): skipped, no overlap
        phone.refreshBLF(trigger: .appear)
        XCTAssertEqual(engine.refreshCount, 1)
        XCTAssertTrue(phone.refreshBLF(trigger: .manual, now: Date().addingTimeInterval(5)))
        XCTAssertEqual(engine.refreshCount, 2)
    }

    func testTickSkippedWhenIntervalOff() async {
        BLFRefreshInterval.off.save(to: defaults)
        let (phone, engine) = await registeredController()
        XCTAssertNil(phone.blfRefreshTimerInterval)
        phone.blfRefreshTick()
        XCTAssertEqual(engine.refreshCount, 0)
        // Manual refresh still works with auto-refresh off
        XCTAssertTrue(phone.refreshBLF(trigger: .manual))
        XCTAssertEqual(engine.refreshCount, 1)
    }

    func testNoRefreshWhenRegistrationDisabled() async {
        let (phone, engine) = await registeredController()
        phone.setRegistrationEnabled(false)
        phone.blfRefreshTick()
        XCTAssertFalse(phone.refreshBLF(trigger: .manual))
        XCTAssertEqual(engine.refreshCount, 0)
    }

    func testNoRefreshWithoutBLFEntries() async {
        let (phone, engine) = await registeredController(blf: [])
        phone.blfRefreshTick()
        XCTAssertEqual(engine.refreshCount, 0)
    }

    func testNoRefreshBeforeRegistered() {
        var acc = SIPAccount.labDefault
        acc.blfEntries = [BLFEntry(number: "196")]
        store.save(acc, password: "pw")
        let engine = RefreshCountingEngine()
        let phone = PhoneController(engine: engine, store: store, settingsDefaults: defaults)
        XCTAssertNotEqual(phone.registration, .ok)   // The mock takes 1 second to register
        phone.blfRefreshTick()
        XCTAssertEqual(engine.refreshCount, 0)
    }

    func testRefreshUpdatesLastUpdated() async {
        let (phone, _) = await registeredController()
        await waitUntil { phone.blfLastUpdated != nil }   // NOTIFY from the first subscription
        let first = try? XCTUnwrap(phone.blfLastUpdated)
        try? await Task.sleep(for: .milliseconds(1100))     // Past the 1-second coalescing interval
        await phone.refreshBLFAndWait()
        XCTAssertNotNil(phone.blfLastUpdated)
        if let first, let now = phone.blfLastUpdated { XCTAssertGreaterThan(now, first) }
        XCTAssertEqual(phone.blfState(for: "196"), .idle)
    }

    func testLastUpdatedClearedWhenRegistrationDisabled() async {
        let (phone, _) = await registeredController()
        await waitUntil { phone.blfLastUpdated != nil }
        phone.setRegistrationEnabled(false)
        XCTAssertNil(phone.blfLastUpdated)
        XCTAssertTrue(phone.blfStates.isEmpty)
    }
}
