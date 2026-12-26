import Foundation

/// Text helpers for the diagnostics log, which is always in English whatever the UI language.
enum LogText {
    /// Describes an error as "domain code text". The system's localizedDescription follows the UI language, so the English NSDebugDescriptionErrorKey comes first.
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        let text = (ns.userInfo[NSDebugDescriptionErrorKey] as? String) ?? english(ns.localizedDescription)
        return "\(ns.domain) \(ns.code)" + (text.map { " \($0)" } ?? "")
    }

    /// Returns nil if the text contains Chinese (the UI is only in Chinese or English)
    static func english(_ text: String) -> String? {
        containsChinese(text) ? nil : text
    }

    /// Whether the text contains Chinese characters or full-width punctuation
    static func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value)
        }
    }

    /// The other party's number, or "unknown"
    static func party(_ number: String) -> String {
        number == PjsipSIPEngine.unknownUser ? "unknown" : number
    }

    /// Date and duration in a fixed format (plain formatted() follows the UI language)
    static func date(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    static func duration(_ value: Measurement<UnitDuration>) -> String {
        String(format: "%.1f s", value.converted(to: .seconds).value)
    }
}
