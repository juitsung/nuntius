import Foundation

/// Voicemail settings (one set per account).
struct VoicemailSettings: Codable, Equatable {
    /// The number to dial for voicemail. Asterisk commonly uses *97 (VoiceMailMain, straight to your own mailbox);
    /// older or customized dialplans may differ (e.g. 8500, *98). It can be changed under More → Voicemail.
    var number = "*97"

    static let `default` = VoicemailSettings()

    init(number: String = "*97") { self.number = number }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decodeIfPresent(String.self, forKey: .number) ?? "*97"
    }

    var trimmedNumber: String { number.trimmingCharacters(in: .whitespaces) }
}

/// Voicemail summary reported by the PBX (RFC 3842 application/simple-message-summary).
///
///     Messages-Waiting: yes
///     Message-Account: sip:*97@pbx.example.com
///     Voice-Message: 2/8 (1/0)
///
/// Voice-Message has the form "new/old (urgent new/urgent old)"; the part in parentheses is optional.
struct VoicemailSummary: Equatable {
    var messagesWaiting: Bool
    var newCount: Int?
    var oldCount: Int?
    var urgentNew: Int?
    var urgentOld: Int?
    /// Message-Account (the PBX's mailbox URI, optional)
    var account: String?

    /// New message count: if the PBX says there are messages but gives no number, count 1 (only used for badges and alerts)
    var effectiveNewCount: Int {
        if let newCount { return newCount }
        return messagesWaiting ? 1 : 0
    }

    /// User part of Message-Account, e.g. sip:*97@pbx → *97; sip:146@pbx (mailbox number) → 146
    var accountUser: String? {
        guard let account else { return nil }
        let user = PjsipSIPEngine.username(fromSIP: account)
        return user == PjsipSIPEngine.unknownUser ? nil : user
    }

    /// Parses the NOTIFY body. Returns nil if it has neither Messages-Waiting nor Voice-Message (not a valid summary).
    static func parse(_ body: String) -> VoicemailSummary? {
        var waiting: Bool?
        var summary = VoicemailSummary(messagesWaiting: false)
        var sawVoice = false
        for rawLine in body.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "messages-waiting":
                waiting = value.lowercased().hasPrefix("yes")
            case "message-account":
                summary.account = value.isEmpty ? nil : value
            case "voice-message":
                // Use only the first Voice-Message if there are several
                guard !sawVoice, let counts = parseCounts(value) else { continue }
                sawVoice = true
                summary.newCount = counts.0
                summary.oldCount = counts.1
                summary.urgentNew = counts.2
                summary.urgentOld = counts.3
            default:
                continue
            }
        }
        guard waiting != nil || sawVoice else { return nil }
        summary.messagesWaiting = waiting ?? ((summary.newCount ?? 0) > 0)
        return summary
    }

    /// "2/8 (1/0)" → (2, 8, 1, 0); "2/8" → (2, 8, nil, nil)
    private static func parseCounts(_ value: String) -> (Int, Int, Int?, Int?)? {
        let parts = value.split(separator: "(", maxSplits: 1)
        func pair(_ s: Substring) -> (Int, Int)? {
            let nums = s.replacingOccurrences(of: ")", with: "").split(separator: "/")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard nums.count == 2, let a = Int(nums[0]), let b = Int(nums[1]) else { return nil }
            return (a, b)
        }
        guard let first = parts.first, let main = pair(first) else { return nil }
        let urgent = parts.count > 1 ? pair(parts[1]) : nil
        return (main.0, main.1, urgent?.0, urgent?.1)
    }
}

/// Voicemail state shown in the app.
enum VoicemailStatus: Equatable {
    /// Not registered yet / signed out
    case unknown
    /// Query (SUBSCRIBE) sent, waiting for the PBX
    case checking
    /// Reported by the PBX
    case summary(VoicemailSummary, updated: Date)
    /// The PBX rejected or ended the voicemail subscription, and no summary has been received
    case unavailable(String)

    var summary: VoicemailSummary? {
        if case .summary(let s, _) = self { return s }
        return nil
    }

    /// Badge number (0 if there are no new messages or the state is unknown)
    var badgeCount: Int { summary?.effectiveNewCount ?? 0 }

    /// Short status shown in the More list
    var voicemailRowText: String {
        switch self {
        case .unknown: return tr("未知", "Unknown")
        case .checking: return tr("查詢中…", "Checking…")
        case .unavailable: return tr("無法取得", "Unavailable")
        case .summary(let s, _):
            if s.effectiveNewCount > 0 { return s.newCount.map { tr("\($0) 則新留言", "\($0) new") } ?? tr("有新留言", "New messages") }
            return tr("沒有新留言", "No new messages")
        }
    }
}

/// Voicemail events reported by the SIP engine.
enum VoicemailEvent: Equatable {
    /// message-summary NOTIFY received; solicited = response to our subscription, false = sent by the PBX on its own
    case summary(VoicemailSummary, solicited: Bool)
    /// Subscription sent / accepted (waiting for NOTIFY)
    case subscribing
    /// Subscription rejected or ended; reason is the PBX's response (e.g. Not Found, Bad Event) and may be empty
    case terminated(reason: String)

    /// Turns the PBX's rejection reason into an explanation users can understand
    static func explain(_ reason: String) -> String {
        let h = Self.hint(for: reason)
        let text = tr(h.zh, h.en)
        return reason.isEmpty ? text : text + tr("（\(reason)）", " (\(reason))")
    }

    /// English description for the diagnostics log (independent of the UI language)
    var logDescription: String {
        switch self {
        case .summary(let s, let solicited):
            return "new \(s.newCount.map(String.init) ?? "?"), old \(s.oldCount.map(String.init) ?? "?")"
                + " (\(solicited ? "query response" : "unsolicited PBX notify"))"
        case .subscribing:
            return "subscribing"
        case .terminated(let reason):
            let hint = Self.hint(for: reason).en
            return reason.isEmpty ? hint : hint + " (\(reason))"
        }
    }

    private static func hint(for reason: String) -> (zh: String, en: String) {
        let r = reason.lowercased()
        if r.contains("not found") || r.contains("404") {
            return ("PBX 找不到此分機的語音信箱（sip.conf 需設定 mailbox=）", "The PBX has no voicemail box for this extension (set mailbox= in sip.conf)")
        }
        if r.contains("bad event") || r.contains("489") {
            return ("PBX 不支援語音信箱訂閱（message-summary）", "The PBX does not support voicemail subscriptions (message-summary)")
        }
        if r.contains("forbidden") || r.contains("403") {
            return ("PBX 拒絕此分機查詢語音信箱", "The PBX refused this extension’s voicemail query")
        }
        if r.contains("timeout") || r.contains("408") {
            return ("PBX 沒有回應語音信箱查詢", "The PBX did not answer the voicemail query")
        }
        return ("PBX 未提供語音信箱狀態", "The PBX did not provide voicemail status")
    }
}
