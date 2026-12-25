import Foundation
import SwiftUI
import UIKit

/// 介面語言：跟隨系統／繁體中文／简体中文／English。
/// 简体中文由繁體原文自動轉換，見 ios/RedezPhone/Services/SimplifiedChinese.swift。
/// App UI language: follow system / Traditional Chinese / Simplified Chinese / English.
/// Simplified Chinese is converted from the Traditional source text.
///
/// 用法 Usage：`tr("中文", "English")`。
/// 診斷記錄（DiagnosticsLog）保留中文，供技術人員閱讀，不經過翻譯。
/// Diagnostics log lines stay in Chinese for support staff and are not translated.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case chinese = "zh-TW"
    case english = "en"
    /// 简体中文/ Simplified Chinese
    case simplifiedChinese = "zh-Hans"

    var id: String { rawValue }

    /// 設定畫面可選的語言 / Languages offered in settings
    static var selectable: [AppLanguage] {
        return [.system, .chinese, .simplifiedChinese, .english]
    }

    /// 選單上的名稱（繁體中文、English 固定用該語言本身表示）
    /// Menu label; the two languages are always shown in their own language
    var label: String {
        switch self {
        case .system: return tr("跟隨系統", "System default")
        case .chinese: return "繁體中文"
        case .english: return "English"
        case .simplifiedChinese: return "简体中文"
        }
    }

    /// 寫入 UserDefaults "AppleLanguages" 的值，讓系統對話框、權限說明與通知也用同一語言；nil 表示移除（跟隨系統）。
    /// Value for UserDefaults "AppleLanguages" so system dialogs, permission prompts and notifications match; nil removes it.
    var appleLanguages: [String]? {
        switch self {
        case .system: return nil
        case .chinese: return ["zh-Hant"]
        case .simplifiedChinese: return ["zh-Hans"]
        case .english: return ["en"]
        }
    }

    /// 由系統語言代碼判斷介面語言/ Map a system language code to a UI language
    static func resolve(systemLanguage code: String) -> AppLanguage {
        let c = code.lowercased()
        guard c.hasPrefix("zh") else { return .english }
        if c.hasPrefix("zh-hans") || c == "zh-cn" || c == "zh-sg" || c.hasPrefix("zh-cn") || c.hasPrefix("zh-sg") {
            return .simplifiedChinese
        }
        return .chinese
    }
}

/// 目前語言與切換通知。根畫面以 `.id(l10n.effectiveLanguage)` 重建，切換後立即生效。
/// Current language and change notification. The root view is rebuilt with `.id(l10n.effectiveLanguage)`
/// so a change takes effect immediately.
final class L10n: ObservableObject {
    static let shared = L10n()

    private static let defaultsKey = "appLanguage"

    /// 目前語言（給 tr() 在任何執行緒讀取）/ Current language, read by tr() from any thread
    private(set) static var current: AppLanguage = loadSaved()

    private static func loadSaved() -> AppLanguage {
        var saved = AppLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system
        // 若使用者在 iOS「設定 → Nuntius → 語言」改了語言（系統改寫本 App 的 AppleLanguages），改為跟隨系統。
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
                // 舊版選過語言但尚未寫入 AppleLanguages：補寫 / Older choice without AppleLanguages: write it now
                UserDefaults.standard.set(saved.appleLanguages, forKey: "AppleLanguages")
            }
        }
        return saved
    }

    /// 使用者選的語言（SwiftUI 觀察用）/ The language the user picked (observed by SwiftUI)
    @Published private(set) var language: AppLanguage = L10n.current

    /// 目前實際使用的語言（不會是 .system）/ The language actually in effect (never .system)
    static var effective: AppLanguage {
        switch current {
        case .system: return AppLanguage.resolve(systemLanguage: Locale.preferredLanguages.first ?? "")
        default: return current
        }
    }

    /// 目前實際使用英文？/ Is English actually in effect?
    static var isEnglish: Bool { effective == .english }

    var isEnglish: Bool { _ = language; return L10n.isEnglish }

    /// 給根畫面 `.id()` 用：語言改變就重建 / For the root view's `.id()`: rebuild when the language changes
    var effectiveLanguage: AppLanguage { _ = language; return L10n.effective }

    /// 目前語言對應的 Locale（日期格式用）/ Locale for date formatting
    static var locale: Locale {
        switch effective {
        case .english: return Locale(identifier: "en_US")
        case .simplifiedChinese: return Locale(identifier: "zh_Hans_CN")
        default: return Locale(identifier: "zh_Hant_TW")
        }
    }

    /// 切換語言並儲存 / Switch language and save it
    @MainActor func set(_ lang: AppLanguage) {
        UserDefaults.standard.set(lang.rawValue, forKey: Self.defaultsKey)
        // 讓系統文字（權限說明、系統對話框）在下次啟動後也換成同一語言
        // So system text (permission prompts, system dialogs) uses the same language after the next launch
        if let langs = lang.appleLanguages {
            UserDefaults.standard.set(langs, forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        L10n.current = lang
        language = lang
    }

    /// 單元測試用（不儲存）/ For unit tests (not saved)
    static func setForTest(_ lang: AppLanguage) { current = lang }
}

/// 依目前語言選字串 / Pick the string for the current language
func tr(_ zh: String, _ en: String) -> String {
    switch L10n.effective {
    case .english: return en
    case .simplifiedChinese: return SimplifiedChinese.convert(zh)
    default: return zh
    }
}

/// 「更多 → 語言」區塊 / "More → Language" section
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

/// 歡迎畫面的一鍵語言切換 / One-tap language switch on the welcome screen
struct LanguageToggleButton: View {
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        // iPhone：可選繁體／简体／English / iPhone: pick Traditional, Simplified or English
        Menu {
            ForEach(AppLanguage.selectable.filter { $0 != .system }) { lang in
                Button(lang.label) { l10n.set(lang) }
            }
        } label: {
            Label(l10n.effectiveLanguage.label + " / Language", systemImage: "globe").font(.footnote)
        }
    }
}
