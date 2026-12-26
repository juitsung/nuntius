import Foundation
import Contacts

/// Looks up contact names by number. The first load caches the phone numbers of all contacts;
/// incoming calls (possibly in the background) only check the cache, so they never block or show a permission prompt.
@MainActor
final class ContactDirectory {
    private let store = CNContactStore()
    private var namesByDigits: [String: String] = [:]
    private var observer: NSObjectProtocol?
    /// Called after the cache updates (so views can refresh)
    var onChange: (() -> Void)?

    static var authorizationStatus: CNAuthorizationStatus {
        CNContactStore.authorizationStatus(for: .contacts)
    }

    static var isAuthorized: Bool {
        let s = authorizationStatus
        if #available(iOS 18.0, *), s == .limited { return true }
        return s == .authorized
    }

    /// Keeps only digits (and a leading +) for matching
    nonisolated static func digits(_ number: String) -> String {
        var out = ""
        for (i, ch) in number.enumerated() {
            if ch.isASCII, ch.isNumber { out.append(ch) }
            else if ch == "+", i == 0 { out.append(ch) }
        }
        return out
    }

    /// Candidate keys for matching: the digits as is, and +886 numbers converted to start with 0
    nonisolated static func keys(for number: String) -> [String] {
        let d = digits(number)
        guard !d.isEmpty else { return [] }
        var keys = [d]
        if d.hasPrefix("+886") { keys.append("0" + d.dropFirst(4)) }
        if d.hasPrefix("886"), d.count > 9 { keys.append("0" + d.dropFirst(3)) }
        return keys
    }

    /// Requests permission (only called when the user turns on "Show contact names for callers")
    func requestAccess(completion: @escaping @MainActor (Bool) -> Void) {
        store.requestAccess(for: .contacts) { granted, _ in
            Task { @MainActor in
                DiagnosticsLog.log("Contacts permission: \(granted ? "granted" : "not granted")")
                if granted { self.reload() }
                completion(granted)
            }
        }
    }

    /// Reloads the cache (if permission was granted)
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
