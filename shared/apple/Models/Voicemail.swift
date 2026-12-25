import Foundation

/// 語音信箱設定（每個帳號一份）。
struct VoicemailSettings: Codable, Equatable {
    /// 撥打語音信箱的號碼。Asterisk 常見為 *97（VoiceMailMain，進自己的信箱）；
    /// 舊版或改過的 dialplan 可能不同（例如 8500、*98），可在「更多 → 語音信箱」修改。
    var number = "*97"

    static let `default` = VoicemailSettings()

    init(number: String = "*97") { self.number = number }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decodeIfPresent(String.self, forKey: .number) ?? "*97"
    }

    var trimmedNumber: String { number.trimmingCharacters(in: .whitespaces) }
}

/// PBX 回報的語音留言摘要（RFC 3842 application/simple-message-summary）。
///
///     Messages-Waiting: yes
///     Message-Account: sip:*97@pbx.example.com
///     Voice-Message: 2/8 (1/0)
///
/// Voice-Message 格式為「新/舊 (緊急新/緊急舊)」，括號部分可省略。
struct VoicemailSummary: Equatable {
    var messagesWaiting: Bool
    var newCount: Int?
    var oldCount: Int?
    var urgentNew: Int?
    var urgentOld: Int?
    /// Message-Account（PBX 的信箱 URI，選填）
    var account: String?

    /// 新留言數：PBX 沒給數字時，有留言就當 1 則（只用於徽章與提示）
    var effectiveNewCount: Int {
        if let newCount { return newCount }
        return messagesWaiting ? 1 : 0
    }

    /// Message-Account 的使用者部分，例如 sip:*97@pbx → *97；sip:146@pbx（信箱號碼）→ 146
    var accountUser: String? {
        guard let account else { return nil }
        let user = PjsipSIPEngine.username(fromSIP: account)
        return user == "未知" ? nil : user
    }

    /// 解析 NOTIFY 內容。沒有 Messages-Waiting 也沒有 Voice-Message 時回傳 nil（不是有效的摘要）。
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
                // 只取第一個 Voice-Message（重複時以第一個為準）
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

    /// "2/8 (1/0)" → (2, 8, 1, 0)；"2/8" → (2, 8, nil, nil)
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

/// App 顯示的語音信箱狀態。
enum VoicemailStatus: Equatable {
    /// 尚未註冊／已登出
    case unknown
    /// 已送出查詢（SUBSCRIBE），等 PBX 回報
    case checking
    /// PBX 已回報
    case summary(VoicemailSummary, updated: Date)
    /// PBX 拒絕或終止語音信箱訂閱，且尚未收到任何摘要
    case unavailable(String)

    var summary: VoicemailSummary? {
        if case .summary(let s, _) = self { return s }
        return nil
    }

    /// 徽章數字（沒有新留言或狀態不明時為 0）
    var badgeCount: Int { summary?.effectiveNewCount ?? 0 }

    /// 「更多」列表上的簡短狀態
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

/// SIP 引擎回報的語音信箱事件。
enum VoicemailEvent: Equatable {
    /// 收到 message-summary NOTIFY；solicited = 回應本機訂閱，false = PBX 主動送來
    case summary(VoicemailSummary, solicited: Bool)
    /// 訂閱已送出／已被接受（等 NOTIFY）
    case subscribing
    /// 訂閱被拒絕或終止；reason 為 PBX 回覆（例如 Not Found、Bad Event），可能為空
    case terminated(reason: String)

    /// PBX 拒絕原因轉成使用者看得懂的說明
    static func explain(_ reason: String) -> String {
        let r = reason.lowercased()
        let hint: String
        if r.contains("not found") || r.contains("404") {
            hint = tr("PBX 找不到此分機的語音信箱（sip.conf 需設定 mailbox=）", "The PBX has no voicemail box for this extension (set mailbox= in sip.conf)")
        } else if r.contains("bad event") || r.contains("489") {
            hint = tr("PBX 不支援語音信箱訂閱（message-summary）", "The PBX does not support voicemail subscriptions (message-summary)")
        } else if r.contains("forbidden") || r.contains("403") {
            hint = tr("PBX 拒絕此分機查詢語音信箱", "The PBX refused this extension’s voicemail query")
        } else if r.contains("timeout") || r.contains("408") {
            hint = tr("PBX 沒有回應語音信箱查詢", "The PBX did not answer the voicemail query")
        } else {
            hint = tr("PBX 未提供語音信箱狀態", "The PBX did not provide voicemail status")
        }
        return reason.isEmpty ? hint : hint + tr("（\(reason)）", " (\(reason))")
    }
}
