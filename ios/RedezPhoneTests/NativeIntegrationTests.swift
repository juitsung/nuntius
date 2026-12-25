import XCTest
@testable import RedezPhone

@MainActor
final class NativeIntegrationTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var store: AccountStore!

    override func setUp() async throws {
        suiteName = "redez.tests.native.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = AccountStore(defaults: defaults, passwords: MemoryPasswordStorage())
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func waitUntil(_ timeout: TimeInterval = 4, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    // MARK: 設定的儲存與預設值

    func testDefaultsAllOnWhenNeverSaved() {
        let s = NativeIntegrationSettings.load(from: defaults)
        XCTAssertEqual(s, NativeIntegrationSettings())
        XCTAssertTrue(s.callKitEnabled && s.showInRecents && s.contactNames)
    }

    func testSaveAndLoadRoundTrip() {
        var s = NativeIntegrationSettings()
        s.callKitEnabled = false
        s.contactNames = false
        s.save(to: defaults)
        let loaded = NativeIntegrationSettings.load(from: defaults)
        XCTAssertEqual(loaded, s)
        XCTAssertTrue(loaded.showInRecents)
        XCTAssertFalse(loaded.effectiveShowInRecents)   // 關閉 CallKit 時不會寫入通話記錄
    }

    func testPartialKeysKeepOthersOn() {
        // 只存過其中一個鍵：其他維持預設開啟
        defaults.set(false, forKey: NativeIntegrationSettings.Key.contacts)
        let s = NativeIntegrationSettings.load(from: defaults)
        XCTAssertFalse(s.contactNames)
        XCTAssertTrue(s.callKitEnabled && s.showInRecents)
    }

    func testChangesDescription() {
        var b = NativeIntegrationSettings()
        b.showInRecents = false
        XCTAssertEqual(b.changes(from: NativeIntegrationSettings()), ["通話記錄=關"])
    }

    // MARK: 號碼處理

    func testContactKeys() {
        XCTAssertEqual(ContactDirectory.keys(for: "196"), ["196"])
        XCTAssertEqual(ContactDirectory.keys(for: "+886 912-345-678"), ["+886912345678", "0912345678"])
        XCTAssertEqual(ContactDirectory.keys(for: "(02) 2345-6789"), ["0223456789"])
        XCTAssertEqual(ContactDirectory.keys(for: ""), [])
    }

    func testDialableFromContact() {
        XCTAssertEqual(ContactPicker.dialable("+886 (912) 345-678"), "+886912345678")
        XCTAssertEqual(ContactPicker.dialable("分機 196#"), "196#")
    }

    // MARK: PhoneController

    func testSettingsAppliedFromStorageAtLaunch() {
        var s = NativeIntegrationSettings()
        s.callKitEnabled = false
        s.save(to: defaults)
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        XCTAssertFalse(phone.isUsingCallKit)
        XCTAssertFalse(phone.nativeSettings.callKitEnabled)
    }

    func testToggleCallKitLiveAndPersist() {
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        XCTAssertTrue(phone.isUsingCallKit)
        var s = phone.nativeSettings
        s.callKitEnabled = false
        phone.updateNativeSettings(s)
        XCTAssertFalse(phone.isUsingCallKit)
        XCTAssertFalse(NativeIntegrationSettings.load(from: defaults).callKitEnabled)
        s.callKitEnabled = true
        phone.updateNativeSettings(s)
        XCTAssertTrue(phone.isUsingCallKit)
    }

    func testCallKitChangeDeferredUntilCallEnds() async {
        var start = NativeIntegrationSettings()
        start.callKitEnabled = false
        start.save(to: defaults)
        store.save(SIPAccount.labDefault, password: "pw")
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        await waitUntil { phone.registration == .ok }

        phone.dial("1002")
        XCTAssertNotNil(phone.activeCall)
        await waitUntil { phone.activeCall?.state == .connected }

        var s = phone.nativeSettings
        s.callKitEnabled = true
        phone.updateNativeSettings(s)
        XCTAssertTrue(phone.hasPendingNativeChange)
        XCTAssertFalse(phone.isUsingCallKit)          // 通話中不切換

        phone.hangup()                                // 不用 CallKit：直接交給引擎掛斷
        await waitUntil { phone.activeCall == nil }
        XCTAssertNil(phone.activeCall)
        XCTAssertFalse(phone.hasPendingNativeChange)
        XCTAssertTrue(phone.isUsingCallKit)           // 通話結束後套用
    }

    func testDisplayNameUsesBLFLabel() {
        var acc = SIPAccount.labDefault
        acc.blfEntries = [BLFEntry(number: "196", label: "櫃台")]
        store.save(acc, password: "pw")
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        XCTAssertEqual(phone.displayName(for: "196"), "櫃台")
        XCTAssertNil(phone.displayName(for: "199"))
    }

    func testDialFromSystemWaitsForRegistration() async {
        var s = NativeIntegrationSettings()
        s.callKitEnabled = false
        s.save(to: defaults)
        store.save(SIPAccount.labDefault, password: "pw")
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        XCTAssertNotEqual(phone.registration, .ok)    // 註冊結果是非同步回報的
        phone.dialFromSystem("1002", source: "測試")
        XCTAssertNil(phone.activeCall)                // 還沒註冊完成，先等
        await waitUntil { phone.activeCall != nil }
        XCTAssertEqual(phone.activeCall?.remote, "1002")
        await waitUntil { phone.activeCall?.state == .connected }
        phone.hangup()
        await waitUntil { phone.activeCall == nil }
    }

    func testDialFromSystemBlockedWhenRegistrationDisabled() {
        store.save(SIPAccount.labDefault, password: "pw")
        store.isRegistrationEnabled = false
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        phone.dialFromSystem("1002", source: "測試")
        XCTAssertNil(phone.activeCall)
        XCTAssertEqual(phone.lastError, PhoneController.registrationDisabledMessage)
    }
}
