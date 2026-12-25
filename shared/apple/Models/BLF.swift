import Foundation

/// 分機狀態（BLF，Busy Lamp Field）清單中的一個按鍵。
struct BLFEntry: Codable, Equatable, Identifiable, Hashable {
    var id: UUID = UUID()
    var number: String            // 分機號碼，例如 196
    var label: String?            // 顯示名稱（選填）

    var title: String {
        let l = label?.trimmingCharacters(in: .whitespaces) ?? ""
        return l.isEmpty ? number : l
    }

    init(id: UUID = UUID(), number: String, label: String? = nil) {
        self.id = id
        self.number = number
        self.label = label
    }

    // 自訂解碼：缺少 id 時自動產生（手寫或外部匯入的資料也能讀）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        number = try c.decode(String.self, forKey: .number)
        label = try c.decodeIfPresent(String.self, forKey: .label)
    }

    /// 解析 `196,198` 或 `196:櫃台,198:倉庫` 形式的清單（QR Code 佈建用）。
    /// 分隔符號可用逗號、分號或空白；重複的號碼只保留第一個。
    static func parseList(_ text: String) -> [BLFEntry] {
        let items = text.split(whereSeparator: { ",;\n ".contains($0) })
        return dedupe(items.compactMap { item in
            let parts = item.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard let number = parts.first, !number.isEmpty else { return nil }
            let label = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
            return BLFEntry(number: number, label: label)
        })
    }

    static func dedupe(_ list: [BLFEntry]) -> [BLFEntry] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.number).inserted }
    }
}

/// 代接代碼。舊版 Asterisk（chan_sip）常見設定：
/// • 指定代接：撥 `**` + 分機號（dialplan：`exten => _**X.,1,Pickup(${EXTEN:2})`）
/// • 群組代接：features.conf 的 `pickupexten`，預設 `*8`
struct PickupSettings: Codable, Equatable {
    var directedPrefix = "**"
    var groupCode = "*8"

    static let `default` = PickupSettings()

    init(directedPrefix: String = "**", groupCode: String = "*8") {
        self.directedPrefix = directedPrefix
        self.groupCode = groupCode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        directedPrefix = try c.decodeIfPresent(String.self, forKey: .directedPrefix) ?? "**"
        groupCode = try c.decodeIfPresent(String.self, forKey: .groupCode) ?? "*8"
    }

    /// 指定代接某分機要撥的號碼；未設定前綴時為 nil
    func directedPickupNumber(for number: String) -> String? {
        let p = directedPrefix.trimmingCharacters(in: .whitespaces)
        return p.isEmpty ? nil : p + number
    }
}

/// 一個分機的燈號狀態。
enum BLFState: Equatable {
    case unknown                  // 尚未訂閱／等待 PBX 回應
    case idle                     // 閒置
    case ringing(from: String?)   // 響鈴中（可代接）
    case busy                     // 通話中
    case offline(String?)         // 訂閱失敗或 PBX 拒絕（附原因）

    var label: String {
        switch self {
        case .unknown: return tr("未知", "Unknown")
        case .idle: return tr("閒置", "Idle")
        case .ringing: return tr("響鈴", "Ringing")
        case .busy: return tr("通話中", "Busy")
        case .offline: return tr("離線", "Offline")
        }
    }

    var isRinging: Bool { if case .ringing = self { return true } else { return false } }

    /// 由 RFC 4235 dialog-info 的內容對應燈號。
    /// - subscription: 訂閱狀態（pjsip_evsub_state 名稱：NULL/SENT/ACCEPTED/PENDING/ACTIVE/TERMINATED）
    /// - hasDialog: NOTIFY 內是否有 `<dialog>` 元素
    /// - dialogState: `<dialog><state>` 的值（trying/proceeding/early/confirmed/terminated）
    /// - direction: `<dialog direction=…>`（initiator＝對方撥出、recipient＝對方來電）
    static func fromDialogInfo(subscription: String, hasDialog: Bool, dialogState: String,
                               direction: String, remoteIdentity: String,
                               termCode: Int, termReason: String) -> BLFState {
        switch subscription.uppercased() {
        case "TERMINATED":
            var reason = termReason.trimmingCharacters(in: .whitespaces)
            if termCode >= 300 { reason = "\(termCode)" + (reason.isEmpty ? "" : " \(reason)") }
            return .offline(reason.isEmpty ? nil : reason)
        case "ACTIVE", "PENDING", "ACCEPTED":
            break
        default:
            return .unknown
        }
        // 尚未收到 NOTIFY（只收到 SUBSCRIBE 的 2xx）
        guard hasDialog || subscription.uppercased() == "ACTIVE" else { return .unknown }
        guard hasDialog else { return .idle }   // 沒有任何 dialog = 閒置
        switch dialogState.lowercased() {
        case "trying", "proceeding", "early":
            // 對方自己撥出、還沒接通：BLF 習慣顯示為「通話中」
            if direction.lowercased() == "initiator" { return .busy }
            let from = remoteIdentity.isEmpty ? nil : PjsipSIPEngine.username(fromSIP: remoteIdentity)
            return .ringing(from: from == "未知" ? nil : from)
        case "confirmed":
            return .busy
        default:
            return .idle                        // terminated 或空白
        }
    }
}

// MARK: - 定期更新

/// 分機狀態自動更新間隔（更多 → 分機狀態（BLF））。
/// 每次更新會對每個分機重新送出 SUBSCRIBE，PBX 依 RFC 6665 回一個帶目前狀態的 NOTIFY；
/// 已終止（例如 PBX 重開機後回 481）的訂閱則重新建立。
enum BLFRefreshInterval: Int, CaseIterable, Identifiable {
    case off = 0
    case seconds15 = 15
    case seconds30 = 30
    case seconds60 = 60
    case minutes5 = 300

    static let `default` = BLFRefreshInterval.seconds60
    static let key = "redez.blf.refreshInterval"

    var id: Int { rawValue }
    var seconds: TimeInterval? { self == .off ? nil : TimeInterval(rawValue) }

    var label: String {
        switch self {
        case .off: return tr("關閉", "Off")
        case .seconds15: return tr("15 秒", "15 sec")
        case .seconds30: return tr("30 秒", "30 sec")
        case .seconds60: return tr("60 秒", "60 sec")
        case .minutes5: return tr("5 分鐘", "5 min")
        }
    }

    /// 舊版沒有這個鍵、或存了不認得的值：使用預設 60 秒（向下相容）
    static func load(from defaults: UserDefaults = .standard) -> BLFRefreshInterval {
        guard let raw = defaults.object(forKey: key) as? Int else { return .default }
        return BLFRefreshInterval(rawValue: raw) ?? .default
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key)
    }
}

/// 觸發分機狀態更新的來源
enum BLFRefreshTrigger: String {
    case timer = "定時"
    case manual = "手動"
    case appear = "開啟分頁"
    case foreground = "回到前景"
}

/// 一次更新的結果（由 SIP 引擎回報）。
struct BLFRefreshReport: Equatable {
    /// 已送出 SUBSCRIBE（含重新建立）的分機數
    var sent = 0
    /// 訂閱已終止或卡住、因此重新建立的分機號碼
    var recreated: [String] = []
    /// 無法送出 SUBSCRIBE 的分機號碼
    var failed: [String] = []

    /// 診斷記錄用：只有重建或失敗時才有內容，相同內容不重複記錄
    var problemSignature: String? {
        guard !recreated.isEmpty || !failed.isEmpty else { return nil }
        var parts: [String] = []
        if !recreated.isEmpty { parts.append("重新建立訂閱 \(recreated.sorted().joined(separator: "、"))") }
        if !failed.isEmpty { parts.append("無法送出 SUBSCRIBE \(failed.sorted().joined(separator: "、"))") }
        return parts.joined(separator: "；")
    }
}

/// 是否可以進行一次分機狀態更新（純邏輯，方便單元測試）。
enum BLFRefreshPolicy {
    /// 兩次更新的最小間隔：避免定時、手動、回到前景同時觸發而重疊
    static let minimumGap: TimeInterval = 3

    static func canRefresh(registration: RegistrationState, registrationEnabled: Bool,
                           hasEntries: Bool, inBackground: Bool, backgroundStandby: Bool,
                           lastRefresh: Date?, now: Date = Date()) -> Bool {
        guard registrationEnabled, registration == .ok, hasEntries else { return false }
        // 背景且未開啟背景待機：App 很快會被暫停，不送訂閱
        if inBackground && !backgroundStandby { return false }
        if let lastRefresh, now.timeIntervalSince(lastRefresh) < minimumGap { return false }
        return true
    }
}
