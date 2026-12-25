import XCTest
@testable import RedezPhone

/// 測試用：密碼存在記憶體，不碰 Keychain
final class MemoryPasswordStorage: PasswordStorage {
    private var values: [String: String] = [:]
    func read(account: String) -> String? { values[account] }
    func write(_ password: String, account: String) { values[account] = password }
    func delete(account: String) { values[account] = nil }
}

/// 記錄呼叫次數的假引擎
final class CountingSIPEngine: MockSIPEngine {
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var lastBLF: [String] = []

    override func register(account: SIPAccount, password: String) throws {
        registerCount += 1
        try super.register(account: account, password: password)
    }

    override func unregister() {
        unregisterCount += 1
        super.unregister()
    }

    override func setBLF(_ numbers: [String]) {
        lastBLF = numbers
        super.setBLF(numbers)
    }
}

@MainActor
final class RegistrationToggleTests: XCTestCase {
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

    private func account(blf: [String] = []) -> SIPAccount {
        var a = SIPAccount.labDefault
        a.blfEntries = blf.map { BLFEntry(number: $0) }
        return a
    }

    /// 等待條件成立（Mock 引擎的回呼是非同步的）
    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: 儲存與向下相容

    func testDefaultsToEnabledWhenNeverSaved() {
        // 舊版資料沒有這個鍵：視為開啟
        XCTAssertNil(defaults.object(forKey: AccountStore.registrationEnabledKey))
        XCTAssertTrue(store.isRegistrationEnabled)
    }

    func testFlagPersistsAndClearResets() {
        store.save(account(), password: "pw")
        store.isRegistrationEnabled = false
        XCTAssertFalse(AccountStore(defaults: defaults, passwords: MemoryPasswordStorage()).isRegistrationEnabled)
        store.clear()
        XCTAssertTrue(store.isRegistrationEnabled)
    }

    func testExistingAccountWithoutFlagRegistersAtLaunch() async {
        store.save(account(), password: "pw")
        let engine = CountingSIPEngine()
        let phone = PhoneController(engine: engine, store: store)
        XCTAssertTrue(phone.isRegistrationEnabled)
        XCTAssertEqual(engine.registerCount, 1)
        await waitUntil { phone.registration == .ok }
        XCTAssertEqual(phone.registration, .ok)
    }

    // MARK: 狀態邏輯

    func testDisabledAtLaunchDoesNotRegister() async {
        store.save(account(), password: "pw")
        store.isRegistrationEnabled = false
        let engine = CountingSIPEngine()
        let phone = PhoneController(engine: engine, store: store)
        XCTAssertFalse(phone.isRegistrationEnabled)
        XCTAssertEqual(engine.registerCount, 0)
        XCTAssertEqual(phone.registration, .disabled)
        XCTAssertEqual(phone.registration.label, "已停用")
    }

    func testToggleOffUnregistersAndOnRegistersAgain() async {
        store.save(account(blf: ["196"]), password: "pw")
        let engine = CountingSIPEngine()
        let phone = PhoneController(engine: engine, store: store)
        await waitUntil { phone.registration == .ok && phone.blfState(for: "196") != .unknown }

        phone.setRegistrationEnabled(false)
        XCTAssertEqual(engine.unregisterCount, 1)
        XCTAssertEqual(phone.registration, .disabled)
        XCTAssertEqual(phone.blfState(for: "196"), .unknown)
        XCTAssertFalse(store.isRegistrationEnabled)
        // 引擎遲到的「已登出」回報不應蓋掉「已停用」
        await waitUntil(0.5) { false }
        XCTAssertEqual(phone.registration, .disabled)

        phone.setRegistrationEnabled(true)
        XCTAssertTrue(store.isRegistrationEnabled)
        XCTAssertEqual(engine.registerCount, 2)
        XCTAssertEqual(engine.lastBLF, ["196"])   // BLF 依原流程重新訂閱
        await waitUntil { phone.registration == .ok }
        XCTAssertEqual(phone.registration, .ok)
    }

    func testReRegisterAndForegroundDoNothingWhenDisabled() {
        store.save(account(), password: "pw")
        store.isRegistrationEnabled = false
        let engine = CountingSIPEngine()
        let phone = PhoneController(engine: engine, store: store)
        phone.reRegister()
        phone.enterForeground()
        XCTAssertEqual(engine.registerCount, 0)
        XCTAssertEqual(phone.registration, .disabled)
    }

    func testSavingAccountKeepsSwitchOff() {
        store.save(account(), password: "pw")
        store.isRegistrationEnabled = false
        let engine = CountingSIPEngine()
        let phone = PhoneController(engine: engine, store: store)

        var edited = account()
        edited.username = "147"
        phone.save(edited, password: "pw2")
        XCTAssertFalse(phone.isRegistrationEnabled)
        XCTAssertEqual(engine.registerCount, 0)
        XCTAssertEqual(phone.account?.username, "147")
        XCTAssertEqual(store.load()?.1, "pw2")

        phone.apply(try! ProvisioningPayload.parse("redez://provision?user=148&pass=x&domain=pbx"))
        XCTAssertFalse(phone.isRegistrationEnabled)
        XCTAssertEqual(engine.registerCount, 0)
        XCTAssertEqual(phone.registration, .disabled)
    }

    /// NAT 設定：存檔後重新註冊，密碼不變；沒有變更時不重新註冊
    /// NAT settings are saved and applied by registering again; the password is kept, and no change means no re-register
    func testUpdatingNATSettingsSavesAndReregisters() {
        store.save(account(), password: "pw")
        let engine = CountingSIPEngine()
        let phone = PhoneController(engine: engine, store: store)
        XCTAssertEqual(engine.registerCount, 1)
        var nat = NATSettings.default
        phone.updateNATSettings(nat)
        XCTAssertEqual(engine.registerCount, 1)
        nat.stunEnabled = true
        phone.updateNATSettings(nat)
        XCTAssertEqual(engine.registerCount, 2)
        XCTAssertEqual(store.load()?.0.natSettings, nat)
        XCTAssertEqual(store.load()?.1, "pw")
    }

    func testDialBlockedWhenDisabled() {
        store.save(account(), password: "pw")
        store.isRegistrationEnabled = false
        let phone = PhoneController(engine: CountingSIPEngine(), store: store)
        phone.dial("1002")
        XCTAssertNil(phone.activeCall)
        XCTAssertEqual(phone.lastError, PhoneController.registrationDisabledMessage)
    }

    func testSignOutResetsSwitch() {
        store.save(account(), password: "pw")
        store.isRegistrationEnabled = false
        let phone = PhoneController(engine: CountingSIPEngine(), store: store)
        phone.signOut()
        XCTAssertTrue(phone.isRegistrationEnabled)
        XCTAssertTrue(store.isRegistrationEnabled)
        XCTAssertNil(phone.account)
    }
}
