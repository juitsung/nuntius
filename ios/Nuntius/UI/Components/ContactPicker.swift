import SwiftUI
import ContactsUI

/// Picks a phone number from a contact (CNContactPickerViewController runs in its own process, so no contacts permission is needed).
/// Presented directly from the topmost view controller; wrapping it in a SwiftUI sheet sometimes shows a blank screen.
@MainActor
final class ContactPicker: NSObject, CNContactPickerDelegate {
    static let shared = ContactPicker()
    private var completion: ((String) -> Void)?

    func present(_ completion: @escaping (String) -> Void) {
        self.completion = completion
        let picker = CNContactPickerViewController()
        picker.delegate = self
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey]
        picker.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0")
        picker.predicateForSelectionOfProperty = NSPredicate(format: "key == 'phoneNumbers'")
        Self.topViewController()?.present(picker, animated: true)
    }

    nonisolated func contactPicker(_ picker: CNContactPickerViewController, didSelect contactProperty: CNContactProperty) {
        guard let phone = contactProperty.value as? CNPhoneNumber else { return }
        let number = Self.dialable(phone.stringValue)
        Task { @MainActor in
            self.completion?(number)
            self.completion = nil
        }
    }

    nonisolated func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
        Task { @MainActor in self.completion = nil }
    }

    /// Keeps only dialable characters (digits, a leading +, * and #)
    nonisolated static func dialable(_ s: String) -> String {
        var out = ""
        for ch in s {
            if ch.isASCII && ch.isNumber || ch == "*" || ch == "#" { out.append(ch) }
            else if ch == "+" && out.isEmpty { out.append(ch) }
        }
        return out
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
