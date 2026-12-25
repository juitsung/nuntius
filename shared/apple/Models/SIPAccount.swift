import Foundation

enum SIPTransport: String, Codable, CaseIterable, Identifiable {
    case udp, tcp, tls
    var id: String { rawValue }
    var defaultPort: Int { self == .tls ? 5061 : 5060 }
}

/// 一組 SIP 分機帳號。密碼不存在這裡，而是存到 Keychain（見 AccountStore）。
struct SIPAccount: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var displayName: String
    var username: String          // 分機號碼，例如 1001
    var authUsername: String?     // 驗證帳號（若與分機號不同）
    var domain: String            // PBX 位址，例如 pbx.example.com
    var port: Int = 5060
    var transport: SIPTransport = .udp
    var proxy: String?            // 外撥代理（選填）
    var nat: NATSettings?         // NAT 穿透設定（nil = 預設值；舊版存檔沒有此欄位）
    var blf: [BLFEntry]?          // 分機狀態（BLF）清單（nil = 空；舊版存檔沒有此欄位）
    var pickup: PickupSettings?   // 代接代碼（nil = 預設值；舊版存檔沒有此欄位）
    var voicemail: VoicemailSettings?  // 語音信箱號碼（nil = 預設值；舊版存檔沒有此欄位）

    var natSettings: NATSettings {
        get { nat ?? .default }
        set { nat = newValue }
    }

    var blfEntries: [BLFEntry] {
        get { blf ?? [] }
        set { blf = newValue.isEmpty ? nil : newValue }
    }

    var pickupSettings: PickupSettings {
        get { pickup ?? .default }
        set { pickup = newValue }
    }

    var voicemailSettings: VoicemailSettings {
        get { voicemail ?? .default }
        set { voicemail = newValue }
    }

    /// 帳號身分（From/To），也是 pjsua 送出語音信箱（MWI）SUBSCRIBE 的目的地，
    /// 所以必須帶上非預設連接埠，否則查詢會送到 5060 而收不到留言數。
    /// （PJSIP 不會把連接埠與 transport 寫進 From/To 標頭，不影響註冊。）
    /// Account identity (From/To). pjsua also uses it as the MWI SUBSCRIBE target, so a non-default
    /// port must be included; PJSIP omits port and transport when printing From/To headers.
    var identityURI: String { uri(forUser: username) }

    /// 此帳號 PBX 上某個號碼的 SIP URI：撥號、語音信箱、BLF、訊息與帳號身分共用。
    /// SIP URI of a number on this account's PBX; shared by calls, voicemail, BLF, messages and identity.
    func uri(forUser user: String) -> String {
        let hostPort = port == transport.defaultPort ? domain : "\(domain):\(port)"
        return "sip:\(user)@\(hostPort)\(transportParameter)"
    }

    /// UDP 為 SIP 預設值，不需標示；TCP／TLS 必須標示。
    /// UDP is the SIP default and is omitted; TCP and TLS must be stated.
    var transportParameter: String {
        transport == .udp ? "" : ";transport=\(transport.rawValue)"
    }

    var serverURI: String {
        let host = proxy ?? domain
        return "sip:\(host):\(port);transport=\(transport.rawValue)"
    }
}

/// NAT 穿透設定。
/// 手機與 PBX 在同一區網時，STUN 請保持關閉，
/// 否則 Contact/SDP 會帶公網 IP，PBX 反而回不到手機。
/// 從外網（4G/5G、其他 Wi‑Fi）連回 PBX 時再開啟 STUN。
struct NATSettings: Codable, Equatable {
    var stunEnabled = false
    var stunServer = "stun.l.google.com:19302"
    var iceEnabled = false          // 舊 Asterisk 多半不支援 ICE
    var rewriteContact = true       // 依 rport/received 修正 Contact、Via、SDP
    var keepAliveSeconds = 15       // UDP NAT keep-alive

    static let `default` = NATSettings()

    /// 實際要交給 SIP 引擎的 STUN 伺服器（未啟用時為 nil）
    var effectiveSTUNServer: String? {
        let s = stunServer.trimmingCharacters(in: .whitespaces)
        return stunEnabled && !s.isEmpty ? s : nil
    }
}

enum RegistrationState: Equatable {
    case none, progress, ok, cleared, failed(String)
    /// 使用者關閉「註冊此分機」：帳號仍保留，但不向 PBX 註冊
    case disabled

    var label: String {
        switch self {
        case .none: return tr("未註冊", "Not registered")
        case .progress: return tr("註冊中…", "Registering…")
        case .ok: return tr("已註冊", "Registered")
        case .cleared: return tr("已登出", "Signed out")
        case .failed(let r): return tr("註冊失敗：\(r)", "Registration failed: \(r)")
        case .disabled: return tr("已停用", "Disabled")
        }
    }
}
