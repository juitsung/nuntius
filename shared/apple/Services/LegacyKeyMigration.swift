import Foundation

/// Migrates local data from before the Redez rename: copies `etx.*` settings and the Keychain password to `redez.*`.
///
/// - Copies without deleting, so going back to an older build keeps its settings; sign-out clears the old account and password.
/// - Never overwrites a value already stored under a new key.
/// - Runs once. If the password can't be read yet (e.g. before first unlock) the flag stays unset and it retries next launch.
enum LegacyKeyMigration {
    static let legacyKeychainService = "com.etxphone.sip"
    static let doneKey = "redez.migration.etxKeys"
    private static let accountKey = "etx.account"

    /// Old keys; the new key only swaps the `etx.` prefix for `redez.`
    static let legacyKeys = [
        accountKey, "etx.registrationEnabled", "etx.blf.refreshInterval", "etx.messages.lastRead",
        "etx.native.callKit", "etx.native.recents", "etx.native.contactNames",
        "etx.backgroundStandby", "etx.diag.lastState",
    ]

    static func newKey(for legacy: String) -> String { "redez." + legacy.dropFirst("etx.".count) }

    /// Called at launch; runs once per process
    static func runOnLaunch() { _ = launchRun }
    private static let launchRun: Bool = run(defaults: .standard,
                                             from: KeychainPasswordStorage(service: legacyKeychainService),
                                             to: KeychainPasswordStorage(service: AccountStore.keychainService))

    /// Returns true when nothing is left to migrate
    @discardableResult
    static func run(defaults: UserDefaults, from old: PasswordStorage, to new: PasswordStorage) -> Bool {
        guard !defaults.bool(forKey: doneKey) else { return true }
        let found = legacyKeys.filter { defaults.object(forKey: $0) != nil }
        guard !found.isEmpty else { return true }

        for key in found where defaults.object(forKey: newKey(for: key)) == nil {
            defaults.set(defaults.object(forKey: key), forKey: newKey(for: key))
        }
        // The password is stored under the account's UUID
        if let id = legacyAccountID(defaults), new.read(account: id) == nil {
            guard let password = old.read(account: id) else { return false }
            new.write(password, account: id)
            guard new.read(account: id) == password else { return false }
        }
        defaults.set(true, forKey: doneKey)
        return true
    }

    /// Sign-out: remove the pre-rename account, switch and password
    static func clearAccount(defaults: UserDefaults,
                             passwords: PasswordStorage = KeychainPasswordStorage(service: legacyKeychainService)) {
        if let id = legacyAccountID(defaults) { passwords.delete(account: id) }
        defaults.removeObject(forKey: accountKey)
        defaults.removeObject(forKey: "etx.registrationEnabled")
    }

    private static func legacyAccountID(_ defaults: UserDefaults) -> String? {
        guard let data = defaults.data(forKey: accountKey),
              let account = try? JSONDecoder().decode(SIPAccount.self, from: data) else { return nil }
        return account.id.uuidString
    }
}
