import Foundation

/// One key in the extension status (BLF, Busy Lamp Field) list.
struct BLFEntry: Codable, Equatable, Identifiable, Hashable {
    var id: UUID = UUID()
    var number: String            // Extension number, e.g. 196
    var label: String?            // Display name (optional)

    var title: String {
        let l = label?.trimmingCharacters(in: .whitespaces) ?? ""
        return l.isEmpty ? number : l
    }

    init(id: UUID = UUID(), number: String, label: String? = nil) {
        self.id = id
        self.number = number
        self.label = label
    }

    // Custom decoding: generates an id if it's missing (so handwritten or imported data can be read too)
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        number = try c.decode(String.self, forKey: .number)
        label = try c.decodeIfPresent(String.self, forKey: .label)
    }

    /// Parses a list like `196,198` or `196:Reception,198:Warehouse` (for QR code provisioning).
    /// Entries can be separated by commas, semicolons or spaces; only the first of any duplicate numbers is kept.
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

/// Pickup codes. Common settings on older Asterisk (chan_sip):
/// • Directed pickup: dial `**` + extension (dialplan: `exten => _**X.,1,Pickup(${EXTEN:2})`)
/// • Group pickup: `pickupexten` in features.conf, `*8` by default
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

    /// The number to dial to pick up a given extension's call; nil if no prefix is set
    func directedPickupNumber(for number: String) -> String? {
        let p = directedPrefix.trimmingCharacters(in: .whitespaces)
        return p.isEmpty ? nil : p + number
    }
}

/// Lamp state of one extension.
enum BLFState: Equatable {
    case unknown                  // Not subscribed yet / waiting for the PBX
    case idle                     // Idle
    case ringing(from: String?)   // Ringing (can be picked up)
    case busy                     // On a call
    case offline(String?)         // Subscription failed or rejected by the PBX (with the reason)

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

    /// Maps RFC 4235 dialog-info content to a lamp state.
    /// - subscription: subscription state (pjsip_evsub_state name: NULL/SENT/ACCEPTED/PENDING/ACTIVE/TERMINATED)
    /// - hasDialog: whether the NOTIFY contains a `<dialog>` element
    /// - dialogState: value of `<dialog><state>` (trying/proceeding/early/confirmed/terminated)
    /// - direction: `<dialog direction=…>` (initiator = the extension is calling out, recipient = it is being called)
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
        // No NOTIFY yet (only a 2xx to the SUBSCRIBE)
        guard hasDialog || subscription.uppercased() == "ACTIVE" else { return .unknown }
        guard hasDialog else { return .idle }   // No dialog at all = idle
        switch dialogState.lowercased() {
        case "trying", "proceeding", "early":
            // Calling out but not connected yet: BLF conventionally shows this as "on a call"
            if direction.lowercased() == "initiator" { return .busy }
            let from = remoteIdentity.isEmpty ? nil : PjsipSIPEngine.username(fromSIP: remoteIdentity)
            return .ringing(from: from == PjsipSIPEngine.unknownUser ? nil : from)
        case "confirmed":
            return .busy
        default:
            return .idle                        // terminated or empty
        }
    }
}

// MARK: - Periodic refresh

/// Auto-refresh interval for extension status (More → Extension Status (BLF)).
/// Each refresh sends SUBSCRIBE again for every extension, and the PBX answers with a NOTIFY carrying the current state (RFC 6665).
/// Terminated subscriptions (e.g. a 481 after the PBX restarts) are recreated.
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

    /// English name for the diagnostics log (independent of the UI language)
    var logLabel: String { self == .off ? "off" : "\(rawValue) s" }

    /// Older versions don't have this key, or an unrecognized value was saved: use the default of 60 seconds (backward compatible)
    static func load(from defaults: UserDefaults = .standard) -> BLFRefreshInterval {
        guard let raw = defaults.object(forKey: key) as? Int else { return .default }
        return BLFRefreshInterval(rawValue: raw) ?? .default
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key)
    }
}

/// What triggered an extension status refresh
enum BLFRefreshTrigger: String {
    case timer = "定時"
    case manual = "手動"
    case appear = "開啟分頁"
    case foreground = "回到前景"

    /// English name for the diagnostics log
    var logName: String {
        switch self {
        case .timer: return "timer"
        case .manual: return "manual"
        case .appear: return "tab opened"
        case .foreground: return "returned to foreground"
        }
    }
}

/// Result of one refresh (reported by the SIP engine).
struct BLFRefreshReport: Equatable {
    /// Number of extensions a SUBSCRIBE was sent for (including recreated ones)
    var sent = 0
    /// Extensions whose subscription was terminated or stuck and was therefore recreated
    var recreated: [String] = []
    /// Extensions a SUBSCRIBE couldn't be sent for
    var failed: [String] = []

    /// For the diagnostics log: only set when something was recreated or failed; repeats aren't logged
    var problemSignature: String? {
        guard !recreated.isEmpty || !failed.isEmpty else { return nil }
        var parts: [String] = []
        if !recreated.isEmpty { parts.append("resubscribed \(recreated.sorted().joined(separator: ", "))") }
        if !failed.isEmpty { parts.append("could not send SUBSCRIBE \(failed.sorted().joined(separator: ", "))") }
        return parts.joined(separator: "; ")
    }
}

/// Whether an extension status refresh may run now (pure logic, easy to unit test).
enum BLFRefreshPolicy {
    /// Minimum gap between refreshes, so timer, manual and foreground triggers don't overlap
    static let minimumGap: TimeInterval = 3

    static func canRefresh(registration: RegistrationState, registrationEnabled: Bool,
                           hasEntries: Bool, inBackground: Bool, backgroundStandby: Bool,
                           lastRefresh: Date?, now: Date = Date()) -> Bool {
        guard registrationEnabled, registration == .ok, hasEntries else { return false }
        // In the background without background standby: the app will be suspended soon, so don't subscribe
        if inBackground && !backgroundStandby { return false }
        if let lastRefresh, now.timeIntervalSince(lastRefresh) < minimumGap { return false }
        return true
    }
}
