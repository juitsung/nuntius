import Foundation

/// 一通電話在 UI 層的狀態。
struct CallInfo: Identifiable, Equatable {
    enum State: Equatable { case outgoing, incoming, ringing, connected, held, ended(String?) }
    let id: UUID
    var remote: String
    var state: State
    var isMuted = false
    var isSpeaker = false
    var startedAt: Date?
}

struct SIPTextMessage: Identifiable, Equatable, Codable {
    /// 送出訊息的狀態（收到的訊息一律為 .sent）
    enum Status: Equatable, Codable {
        case sending
        case sent
        case failed(String)
    }

    var id = UUID()
    var peer: String
    var text: String
    var incoming: Bool
    var date = Date()
    var status: Status = .sent

    init(id: UUID = UUID(), peer: String, text: String, incoming: Bool, date: Date = Date(), status: Status = .sent) {
        self.id = id; self.peer = peer; self.text = text
        self.incoming = incoming; self.date = date; self.status = status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        peer = try c.decode(String.self, forKey: .peer)
        text = try c.decode(String.self, forKey: .text)
        incoming = try c.decode(Bool.self, forKey: .incoming)
        date = try c.decode(Date.self, forKey: .date)
        status = (try? c.decode(Status.self, forKey: .status)) ?? .sent
    }
}

/// SIP 引擎事件回呼。
protocol SIPEngineDelegate: AnyObject {
    func engine(_ engine: SIPEngine, registrationChanged state: RegistrationState)
    func engine(_ engine: SIPEngine, callChanged call: CallInfo)
    func engine(_ engine: SIPEngine, didReceive message: SIPTextMessage)
    /// 分機狀態（BLF）改變；number 為 setBLF 傳入的分機號碼
    func engine(_ engine: SIPEngine, blfChanged number: String, state: BLFState)
    /// 語音信箱（MWI）事件
    func engine(_ engine: SIPEngine, voicemail event: VoicemailEvent)
    /// 送出的訊息收到 PBX 回應：error 為 nil 代表 PBX 已接受（2xx）
    func engine(_ engine: SIPEngine, messageID: UUID, deliveredWithError error: String?)
}

extension SIPEngineDelegate {
    func engine(_ engine: SIPEngine, blfChanged number: String, state: BLFState) {}
    func engine(_ engine: SIPEngine, voicemail event: VoicemailEvent) {}
    func engine(_ engine: SIPEngine, messageID: UUID, deliveredWithError error: String?) {}
}

/// 抽象的 SIP 引擎。UI 與 CallKit 只依賴這個協定，
/// 實作可替換：PjsipSIPEngine（正式，PJSIP/pjsua）、MockSIPEngine（SwiftUI 預覽用）。
protocol SIPEngine: AnyObject {
    var delegate: SIPEngineDelegate? { get set }

    func start() throws
    func register(account: SIPAccount, password: String) throws
    func unregister()

    @discardableResult
    func call(_ number: String) throws -> UUID
    func answer(_ id: UUID) throws
    func hangup(_ id: UUID) throws
    func setMuted(_ muted: Bool, call id: UUID)
    func setHeld(_ held: Bool, call id: UUID) throws
    func sendDTMF(_ digit: Character, call id: UUID)

    /// CallKit 啟用/停用音訊工作階段時呼叫
    func audioSessionActivated(_ active: Bool)

    // MARK: 註冊維護（待機穩定性）
    /// 立即重新送出 REGISTER
    func refreshRegistration()
    /// 網路變更（Wi‑Fi 切換、IP 改變）
    func networkChanged()
    /// 引擎層實際是否仍為已註冊
    var isRegistered: Bool { get }

    // MARK: 擴充：SIP MESSAGE（RFC 3428）
    func sendMessage(_ text: String, to number: String) throws
    /// 送出訊息並追蹤結果：PBX 回應時以 engine(_:messageID:deliveredWithError:) 回報
    func sendMessage(_ text: String, to number: String, messageID: UUID) throws

    // MARK: 擴充：分機狀態（BLF，RFC 4235 dialog 事件）
    /// 設定要監看的分機號碼。註冊成功後才會送出 SUBSCRIBE；換帳號、登出時自動取消。
    func setBLF(_ numbers: [String])
    /// 定期更新分機狀態：對每個訂閱重新送出 SUBSCRIBE（PBX 會回 NOTIFY 帶目前狀態），
    /// 已終止的訂閱重新建立。尚未註冊時不做任何事。
    @discardableResult
    func refreshBLF() -> BLFRefreshReport

    // MARK: 擴充：語音信箱（MWI，RFC 3842 message-summary）
    /// 立即向 PBX 查詢留言數（重新送出 SUBSCRIBE）。尚未註冊時回傳 false。
    @discardableResult
    func checkVoicemail() -> Bool
}

enum SIPEngineFactory {
    static func make() -> SIPEngine {
        PjsipSIPEngine()
    }
}

extension SIPEngine {
    func refreshRegistration() {}
    func networkChanged() {}
    var isRegistered: Bool { true }
    func setBLF(_ numbers: [String]) {}
    @discardableResult
    func refreshBLF() -> BLFRefreshReport { BLFRefreshReport() }
    @discardableResult
    func checkVoicemail() -> Bool { false }
    func sendMessage(_ text: String, to number: String, messageID: UUID) throws {
        try sendMessage(text, to: number)
    }
}
