import Foundation

/// 「更多 → iPhone 原生整合」的開關。每個開關各自存一個 UserDefaults 鍵；
/// 舊版沒有這些鍵，讀不到時一律視為開啟（向下相容）。
struct NativeIntegrationSettings: Equatable {
    /// 使用 iPhone 原生通話畫面（CallKit）
    var callKitEnabled = true
    /// 顯示在 iPhone 電話 App 的「最近通話」（需 CallKit）
    var showInRecents = true
    /// 來電／通話紀錄顯示聯絡人名稱（iOS 聯絡人）
    var contactNames = true

    enum Key {
        static let callKit = "redez.native.callKit"
        static let recents = "redez.native.recents"
        static let contacts = "redez.native.contactNames"
    }

    /// 實際是否寫入通話紀錄：關閉 CallKit 時一定不會出現在電話 App
    var effectiveShowInRecents: Bool { callKitEnabled && showInRecents }

    static func load(from defaults: UserDefaults = .standard) -> NativeIntegrationSettings {
        func flag(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        return NativeIntegrationSettings(callKitEnabled: flag(Key.callKit),
                                         showInRecents: flag(Key.recents),
                                         contactNames: flag(Key.contacts))
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(callKitEnabled, forKey: Key.callKit)
        defaults.set(showInRecents, forKey: Key.recents)
        defaults.set(contactNames, forKey: Key.contacts)
    }

    /// 診斷記錄用：列出與 old 不同的項目
    func changes(from old: NativeIntegrationSettings) -> [String] {
        var out: [String] = []
        func add(_ name: String, _ a: Bool, _ b: Bool) { if a != b { out.append("\(name)=\(b ? "開" : "關")") } }
        add("原生通話畫面", old.callKitEnabled, callKitEnabled)
        add("通話記錄", old.showInRecents, showInRecents)
        add("聯絡人名稱", old.contactNames, contactNames)
        return out
    }
}
