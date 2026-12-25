import Foundation
import Contacts

/// 以號碼查系統聯絡人名稱。第一次載入時把所有聯絡人的電話號碼建成快取，
/// 來電時（可能在背景）只查快取，不阻塞也不跳權限視窗。
@MainActor
final class ContactDirectory {
    private let store = CNContactStore()
    private var namesByDigits: [String: String] = [:]
    private var observer: NSObjectProtocol?
    /// 快取更新後呼叫（讓畫面重新整理）
    var onChange: (() -> Void)?

    static var authorizationStatus: CNAuthorizationStatus {
        CNContactStore.authorizationStatus(for: .contacts)
    }

    static var isAuthorized: Bool {
        let s = authorizationStatus
        if #available(iOS 18.0, *), s == .limited { return true }
        return s == .authorized
    }

    /// 只取數字（保留開頭的 +），用來比對
    nonisolated static func digits(_ number: String) -> String {
        var out = ""
        for (i, ch) in number.enumerated() {
            if ch.isASCII, ch.isNumber { out.append(ch) }
            else if ch == "+", i == 0 { out.append(ch) }
        }
        return out
    }

    /// 比對用的候選鍵：原樣數字；+886 開頭轉成 0 開頭
    nonisolated static func keys(for number: String) -> [String] {
        let d = digits(number)
        guard !d.isEmpty else { return [] }
        var keys = [d]
        if d.hasPrefix("+886") { keys.append("0" + d.dropFirst(4)) }
        if d.hasPrefix("886"), d.count > 9 { keys.append("0" + d.dropFirst(3)) }
        return keys
    }

    /// 要求權限（只在使用者開啟「來電顯示聯絡人名稱」時呼叫）
    func requestAccess(completion: @escaping @MainActor (Bool) -> Void) {
        store.requestAccess(for: .contacts) { granted, _ in
            Task { @MainActor in
                DiagnosticsLog.log("聯絡人權限：\(granted ? "已允許" : "未允許")")
                if granted { self.reload() }
                completion(granted)
            }
        }
    }

    /// 重新載入快取（已授權時）
    func reload() {
        guard Self.isAuthorized else { namesByDigits = [:]; return }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange,
                                                              object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            }
        }
        let store = self.store
        Task.detached(priority: .utility) {
            let keys: [CNKeyDescriptor] = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                                           CNContactPhoneNumbersKey as CNKeyDescriptor,
                                           CNContactOrganizationNameKey as CNKeyDescriptor]
            var map: [String: String] = [:]
            let request = CNContactFetchRequest(keysToFetch: keys)
            try? store.enumerateContacts(with: request) { contact, _ in
                let full = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
                let name = full.isEmpty ? contact.organizationName : full
                guard !name.isEmpty else { return }
                for phone in contact.phoneNumbers {
                    for k in ContactDirectory.keys(for: phone.value.stringValue) where map[k] == nil {
                        map[k] = name
                    }
                }
            }
            await MainActor.run {
                self.namesByDigits = map
                self.onChange?()
            }
        }
    }

    func clear() { namesByDigits = [:]; onChange?() }

    func name(for number: String) -> String? {
        for k in Self.keys(for: number) { if let n = namesByDigits[k] { return n } }
        return nil
    }
}
