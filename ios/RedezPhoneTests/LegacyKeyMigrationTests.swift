import XCTest
@testable import RedezPhone

/// 改名 Redez：舊設定與密碼的搬移 / Redez rename: migrating old settings and the password
final class LegacyKeyMigrationTests: XCTestCase {
    /// 記憶體版密碼儲存 / In-memory password storage
    private final class MemoryPasswords: PasswordStorage {
        var items: [String: String] = [:]
        func read(account: String) -> String? { items[account] }
        func write(_ password: String, account: String) { items[account] = password }
        func delete(account: String) { items[account] = nil }
    }

    private var suiteName = ""
    private var defaults: UserDefaults!
    private let old = MemoryPasswords(), new = MemoryPasswords()
    private let account = SIPAccount(displayName: "測試", username: "146", authUsername: nil,
                                     domain: "pbx", port: 5060, transport: .udp, proxy: nil)

    override func setUp() {
        suiteName = "redez.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suiteName) }

    private func seedLegacy(password: String? = "secret") throws {
        defaults.set(try JSONEncoder().encode(account), forKey: "etx.account")
        defaults.set(false, forKey: "etx.registrationEnabled")
        defaults.set(30, forKey: "etx.blf.refreshInterval")
        defaults.set(["196": Date(timeIntervalSince1970: 1000)], forKey: "etx.messages.lastRead")
        defaults.set(false, forKey: "etx.native.contactNames")
        old.items[account.id.uuidString] = password
    }

    func testCopiesSettingsAndPasswordAndKeepsOldValues() throws {
        try seedLegacy()
        XCTAssertTrue(LegacyKeyMigration.run(defaults: defaults, from: old, to: new))

        let store = AccountStore(defaults: defaults, passwords: new)
        XCTAssertEqual(store.load()?.0.username, "146")
        XCTAssertEqual(store.load()?.1, "secret")
        XCTAssertFalse(store.isRegistrationEnabled)
        XCTAssertEqual(BLFRefreshInterval.load(from: defaults), .seconds30)
        XCTAssertFalse(NativeIntegrationSettings.load(from: defaults).contactNames)
        XCTAssertEqual(MessageStore(directory: FileManager.default.temporaryDirectory, defaults: defaults).loadLastRead()["196"],
                       Date(timeIntervalSince1970: 1000))
        XCTAssertNotNil(defaults.object(forKey: "etx.account"))
        XCTAssertEqual(old.items.count, 1)
    }

    func testDoesNotOverwriteNewValuesAndRunsOnce() throws {
        try seedLegacy()
        defaults.set(15, forKey: BLFRefreshInterval.key)
        LegacyKeyMigration.run(defaults: defaults, from: old, to: new)
        XCTAssertEqual(BLFRefreshInterval.load(from: defaults), .seconds15)

        defaults.removeObject(forKey: AccountStore.registrationEnabledKey)
        LegacyKeyMigration.run(defaults: defaults, from: old, to: new)
        XCTAssertNil(defaults.object(forKey: AccountStore.registrationEnabledKey))
    }

    func testRetriesWhenPasswordIsNotReadableYet() throws {
        try seedLegacy(password: nil)
        XCTAssertFalse(LegacyKeyMigration.run(defaults: defaults, from: old, to: new))
        old.items[account.id.uuidString] = "secret"
        XCTAssertTrue(LegacyKeyMigration.run(defaults: defaults, from: old, to: new))
        XCTAssertEqual(new.items[account.id.uuidString], "secret")
    }

    func testSignOutIsNotUndoneByMigration() throws {
        try seedLegacy()
        LegacyKeyMigration.run(defaults: defaults, from: old, to: new)
        LegacyKeyMigration.clearAccount(defaults: defaults, passwords: old)
        AccountStore(defaults: defaults, passwords: new).clear()
        defaults.removeObject(forKey: LegacyKeyMigration.doneKey)
        LegacyKeyMigration.run(defaults: defaults, from: old, to: new)
        XCTAssertNil(AccountStore(defaults: defaults, passwords: new).load())
        XCTAssertTrue(new.items.isEmpty && old.items.isEmpty)
    }

    /// 所有舊鍵都對應到程式實際使用的新鍵 / Every legacy key maps to a key the app actually uses
    func testKeyMapping() {
        let mapped = Set(LegacyKeyMigration.legacyKeys.map(LegacyKeyMigration.newKey))
        for key in [AccountStore.registrationEnabledKey, BLFRefreshInterval.key, MessageStore.lastReadKey,
                    NativeIntegrationSettings.Key.callKit, NativeIntegrationSettings.Key.recents,
                    NativeIntegrationSettings.Key.contacts,
                    BackgroundKeepAlive.settingKey, "redez.account", "redez.diag.lastState"] {
            XCTAssertTrue(mapped.contains(key), key)
        }
    }
}
