import Foundation
import Security

/// 密碼儲存方式（正式為 Keychain；單元測試可換成記憶體版本）
protocol PasswordStorage {
    func read(account: String) -> String?
    func write(_ password: String, account: String)
    func delete(account: String)
}

/// 帳號設定存在 UserDefaults，密碼存在 Keychain。
struct AccountStore {
    private let key = "redez.account"
    /// 「註冊此分機」開關；舊版沒有這個值，讀不到時視為開啟（向下相容）
    static let registrationEnabledKey = "redez.registrationEnabled"

    /// Keychain 服務名稱（改名前為 LegacyKeyMigration.legacyKeychainService）
    /// Keychain service name (LegacyKeyMigration.legacyKeychainService before the rename)
    static let keychainService = "com.redez.sip"

    private let defaults: UserDefaults
    private let passwords: PasswordStorage

    init(defaults: UserDefaults = .standard,
         passwords: PasswordStorage = KeychainPasswordStorage(service: Self.keychainService)) {
        // 讀取任何設定之前，先把改名前的舊鍵複製到新鍵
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

    /// 只更新帳號設定（BLF 清單、代接代碼等），不動 Keychain 內的密碼
    func update(_ account: SIPAccount) {
        if let data = try? JSONEncoder().encode(account) {
            defaults.set(data, forKey: key)
        }
    }

    /// 登出：刪除帳號與密碼；註冊開關回到預設（開啟），下一個帳號從頭開始
    func clear() {
        if let (acc, _) = load() { passwords.delete(account: acc.id.uuidString) }
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: Self.registrationEnabledKey)
        // 登出時連同改名前留下的帳號與密碼一起清除 / Also clear the pre-rename copies on sign-out
        LegacyKeyMigration.clearAccount(defaults: defaults)
    }

    /// 是否向 PBX 註冊此分機（預設開啟）
    var isRegistrationEnabled: Bool {
        get { defaults.object(forKey: Self.registrationEnabledKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.registrationEnabledKey) }
    }
}

/// Keychain 版密碼儲存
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
