import Foundation

enum SIPTransport: String, Codable, CaseIterable, Identifiable {
    case udp, tcp, tls
    var id: String { rawValue }
    var defaultPort: Int { self == .tls ? 5061 : 5060 }
}

/// A SIP extension account. The password isn't stored here but in the Keychain (see AccountStore).
struct SIPAccount: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var displayName: String
    var username: String          // Extension number, e.g. 1001
    var authUsername: String?     // Authentication username (if different from the extension)
    var domain: String            // PBX address, e.g. pbx.example.com
    var port: Int = 5060
    var transport: SIPTransport = .udp
    var proxy: String?            // Outbound proxy (optional)
    var nat: NATSettings?         // NAT traversal settings (nil = defaults; not present in data saved by older versions)
    var blf: [BLFEntry]?          // Extension status (BLF) list (nil = empty; not present in data saved by older versions)
    var pickup: PickupSettings?   // Pickup codes (nil = defaults; not present in data saved by older versions)
    var voicemail: VoicemailSettings?  // Voicemail number (nil = default; not present in data saved by older versions)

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

    /// Account identity (From/To). pjsua also uses it as the MWI SUBSCRIBE target, so a non-default
    /// port must be included; PJSIP omits port and transport when printing From/To headers.
    var identityURI: String { uri(forUser: username) }

    /// SIP URI of a number on this account's PBX; shared by calls, voicemail, BLF, messages and identity.
    func uri(forUser user: String) -> String {
        let hostPort = port == transport.defaultPort ? domain : "\(domain):\(port)"
        return "sip:\(user)@\(hostPort)\(transportParameter)"
    }

    /// UDP is the SIP default and is omitted; TCP and TLS must be stated.
    var transportParameter: String {
        transport == .udp ? "" : ";transport=\(transport.rawValue)"
    }

    var serverURI: String {
        let host = proxy ?? domain
        return "sip:\(host):\(port);transport=\(transport.rawValue)"
    }
}

/// NAT traversal settings.
/// Leave STUN off when the phone and PBX are on the same local network.
/// Otherwise Contact/SDP carry the public IP and the PBX can't reach the phone.
/// Turn STUN on when connecting to the PBX from outside (4G/5G or another Wi‑Fi network).
struct NATSettings: Codable, Equatable {
    var stunEnabled = false
    var stunServer = "stun.l.google.com:19302"
    var iceEnabled = false          // Older Asterisk versions mostly don't support ICE
    var rewriteContact = true       // Correct Contact, Via and SDP based on rport/received
    var keepAliveSeconds = 15       // UDP NAT keep-alive

    static let `default` = NATSettings()

    /// The STUN server actually passed to the SIP engine (nil when disabled)
    var effectiveSTUNServer: String? {
        let s = stunServer.trimmingCharacters(in: .whitespaces)
        return stunEnabled && !s.isEmpty ? s : nil
    }
}

enum RegistrationState: Equatable {
    /// failed: the first value is shown in the UI; log is the English text for the diagnostics log (taken from the first value if omitted)
    case none, progress, ok, cleared, failed(String, log: String? = nil)
    /// The user turned off "Register this extension": the account is kept but not registered with the PBX
    case disabled

    var label: String {
        switch self {
        case .none: return tr("未註冊", "Not registered")
        case .progress: return tr("註冊中…", "Registering…")
        case .ok: return tr("已註冊", "Registered")
        case .cleared: return tr("已登出", "Signed out")
        case .failed(let r, _): return tr("註冊失敗：\(r)", "Registration failed: \(r)")
        case .disabled: return tr("已停用", "Disabled")
        }
    }

    /// English name for the diagnostics log (independent of the UI language)
    var logLabel: String {
        switch self {
        case .none: return "Not registered"
        case .progress: return "Registering"
        case .ok: return "Registered"
        case .cleared: return "Signed out"
        case .failed(let r, let log):
            return "Registration failed" + ((log ?? LogText.english(r)).map { ": \($0)" } ?? "")
        case .disabled: return "Disabled"
        }
    }
}
