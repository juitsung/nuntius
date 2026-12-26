import Foundation
import Security

/// Where passwords are stored (Keychain in production; unit tests can use an in-memory version)
protocol PasswordStorage {
    func read(account: String) -> String?
    func write(_ password: String, account: String)
    func delete(account: String)
}

/// Account settings are stored in UserDefaults and the password in the Keychain.
struct AccountStore {
    private let key = "redez.account"
    /// "Register this extension" switch; older versions don't have this value, and a missing value means on (backward compatible)
    static let registrationEnabledKey = "redez.registrationEnabled"

    /// Keychain service name (LegacyKeyMigration.legacyKeychainService before the rename)
    static let keychainService = "com.redez.sip"

    private let defaults: UserDefaults
    private let passwords: PasswordStorage

    init(defaults: UserDefaults = .standard,
         passwords: PasswordStorage = KeychainPasswordStorage(service: Self.keychainService)) {
        // Copy pre-rename keys to the new ones before anything is read
        if defaults === UserDefaults.standard { LegacyKeyMigration.runOnLaunch() }
        self.defaults = defaults
        self.passwords = passwords
    }

    func load() -> (SIPAccount, String)? {
        guard let data = defaults.data(forKey: key),
              let acc = try? JSONDecoder().decode(SIPAccount.self, from: data),
              let pwd = passwords.read(account: acc.id.uuidString) else { return nil }
        return (acc, pwd)
    }

    func save(_ account: SIPAccount, password: String) {
        if let data = try? JSONEncoder().encode(account) {
            defaults.set(data, forKey: key)
        }
        passwords.write(password, account: account.id.uuidString)
    }

    /// Updates only the account settings (BLF list, pickup codes, etc.) and leaves the password in the Keychain alone
    func update(_ account: SIPAccount) {
        if let data = try? JSONEncoder().encode(account) {
            defaults.set(data, forKey: key)
        }
    }

    /// Sign-out: deletes the account and password; the registration switch goes back to its default (on) so the next account starts fresh
    func clear() {
        if let (acc, _) = load() { passwords.delete(account: acc.id.uuidString) }
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: Self.registrationEnabledKey)
        // Also clear the pre-rename copies on sign-out
        LegacyKeyMigration.clearAccount(defaults: defaults)
    }

    /// Whether to register this extension with the PBX (on by default)
    var isRegistrationEnabled: Bool {
        get { defaults.object(forKey: Self.registrationEnabledKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.registrationEnabledKey) }
    }
}

/// Keychain password storage
struct KeychainPasswordStorage: PasswordStorage {
    let service: String

    private func baseQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func write(_ pwd: String, account: String) {
        delete(account: account)
        var q = baseQuery(account)
        q[kSecValueData as String] = Data(pwd.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    func read(account: String) -> String? {
        var q = baseQuery(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete(account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }
}
