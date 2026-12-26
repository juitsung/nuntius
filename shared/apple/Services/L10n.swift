import Foundation
import SwiftUI
import UIKit

/// App UI language: follow system / Traditional Chinese / Simplified Chinese / English.
/// Simplified Chinese is converted from the Traditional source text.
///
/// Usage: `tr("Traditional Chinese", "English")`.
/// The diagnostics log is always in English, whatever the UI language: never log tr() text (see LogText).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case chinese = "zh-TW"
    case english = "en"
    /// Simplified Chinese
    case simplifiedChinese = "zh-Hans"

    var id: String { rawValue }

    /// Languages offered in settings
    static var selectable: [AppLanguage] {
        return [.system, .chinese, .simplifiedChinese, .english]
    }

    /// Menu label; the two languages are always shown in their own language
    var label: String {
        switch self {
        case .system: return tr("跟隨系統", "System default")
        case .chinese: return "繁體中文"
        case .english: return "English"
        case .simplifiedChinese: return "简体中文"
        }
    }

    /// Value for UserDefaults "AppleLanguages" so system dialogs, permission prompts and notifications match; nil removes it.
    var appleLanguages: [String]? {
        switch self {
        case .system: return nil
        case .chinese: return ["zh-Hant"]
        case .simplifiedChinese: return ["zh-Hans"]
        case .english: return ["en"]
        }
    }

    /// Map a system language code to a UI language
    static func resolve(systemLanguage code: String) -> AppLanguage {
        let c = code.lowercased()
        guard c.hasPrefix("zh") else { return .english }
        if c.hasPrefix("zh-hans") || c == "zh-cn" || c == "zh-sg" || c.hasPrefix("zh-cn") || c.hasPrefix("zh-sg") {
            return .simplifiedChinese
        }
        return .chinese
    }
}

/// Current language and change notification. The root view is rebuilt with `.id(l10n.effectiveLanguage)`
/// so a change takes effect immediately.
final class L10n: ObservableObject {
    static let shared = L10n()

    private static let defaultsKey = "appLanguage"

    /// Current language, read by tr() from any thread
    private(set) static var current: AppLanguage = loadSaved()

    private static func loadSaved() -> AppLanguage {
        var saved = AppLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system
        // If the user changed the language in iOS Settings → Nuntius → Language (which rewrites this app's
        // AppleLanguages), follow the system from now on.
        if saved != .system, let domain = Bundle.main.bundleIdentifier {
            let appLangs = UserDefaults.standard.persistentDomain(forName: domain)?["AppleLanguages"] as? [String]
            if let first = appLangs?.first {
                if AppLanguage.resolve(systemLanguage: first) != saved {
                    saved = .system
                    UserDefaults.standard.set(saved.rawValue, forKey: defaultsKey)
                }
            } else {
                // Older choice without AppleLanguages: write it now
                UserDefaults.standard.set(saved.appleLanguages, forKey: "AppleLanguages")
            }
        }
        return saved
    }

    /// The language the user picked (observed by SwiftUI)
    @Published private(set) var language: AppLanguage = L10n.current

    /// The language actually in effect (never .system)
    static var effective: AppLanguage {
        switch current {
        case .system: return AppLanguage.resolve(systemLanguage: Locale.preferredLanguages.first ?? "")
        default: return current
        }
    }

    /// Is English actually in effect?
    static var isEnglish: Bool { effective == .english }

    var isEnglish: Bool { _ = language; return L10n.isEnglish }

    /// For the root view's `.id()`: rebuild when the language changes
    var effectiveLanguage: AppLanguage { _ = language; return L10n.effective }

    /// Locale for date formatting
    static var locale: Locale {
        switch effective {
        case .english: return Locale(identifier: "en_US")
        case .simplifiedChinese: return Locale(identifier: "zh_Hans_CN")
        default: return Locale(identifier: "zh_Hant_TW")
        }
    }

    /// Switch language and save it
    @MainActor func set(_ lang: AppLanguage) {
        UserDefaults.standard.set(lang.rawValue, forKey: Self.defaultsKey)
        // So system text (permission prompts, system dialogs) uses the same language after the next launch
        if let langs = lang.appleLanguages {
            UserDefaults.standard.set(langs, forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        L10n.current = lang
        language = lang
    }

    /// For unit tests (not saved)
    static func setForTest(_ lang: AppLanguage) { current = lang }
}

/// Pick the string for the current language
func tr(_ zh: String, _ en: String) -> String {
    switch L10n.effective {
    case .english: return en
    case .simplifiedChinese: return SimplifiedChinese.convert(zh)
    default: return zh
    }
}

/// "More → Language" section
struct LanguageSection: View {
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        Section {
            Picker(selection: Binding(get: { l10n.language }, set: { l10n.set($0) })) {
                ForEach(AppLanguage.selectable) { Text($0.label).tag($0) }
            } label: {
                Label(tr("介面語言", "App language"), systemImage: "globe")
            }
        } header: { Text(tr("語言", "Language")) } footer: {
            Text(tr("可選擇繁體中文、简体中文或英文介面。「跟隨系統」會依 iPhone 的系統語言決定。App 內畫面立即切換；系統對話框、權限說明與通知在重新開啟 App 後才會完全換成新語言。",
                    "Choose Traditional Chinese, Simplified Chinese or English. “System default” follows your iPhone’s language. App screens switch right away; system dialogs, permission prompts and notifications fully switch after you reopen the app."))
        }
        Section {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                Label(tr("在 iPhone「設定」中變更語言", "Change language in iPhone Settings"), systemImage: "gear")
            }
        } footer: {
            Text(tr("也可在 iPhone「設定 → Nuntius → 語言」選擇；變更後此處會改為「跟隨系統」。",
                    "You can also choose it in iPhone Settings → Nuntius → Language; this option then switches to “System default”."))
        }
    }
}

/// One-tap language switch on the welcome screen
struct LanguageToggleButton: View {
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        // iPhone: pick Traditional, Simplified or English
        Menu {
            ForEach(AppLanguage.selectable.filter { $0 != .system }) { lang in
                Button(lang.label) { l10n.set(lang) }
            }
        } label: {
            Label(l10n.effectiveLanguage.label + " / Language", systemImage: "globe").font(.footnote)
        }
    }
}
