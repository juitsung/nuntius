import Foundation
import AVFoundation

/// 以 PJSIP（pjsua）實作的 SIP 引擎。
/// 負責：REGISTER（Digest 驗證）、INVITE/BYE、保留（re-INVITE）、靜音、DTMF（RFC 2833）、SIP MESSAGE。
/// 實際的 C API 呼叫都在 RedezPjsua（Objective-C）裡；這裡負責狀態對應與 UUID 管理。
/// 所有方法都應在主執行緒呼叫；RedezPjsua 也一律在主執行緒回呼。
final class PjsipSIPEngine: NSObject, SIPEngine {
    weak var delegate: SIPEngineDelegate?

    private let pj = RedezPjsua.shared
    private var account: SIPAccount?

    /// 我們的 UUID（同時也是 CallKit 的 UUID）↔ pjsua call id
    private var idByCall: [Int: UUID] = [:]
    private var calls: [UUID: CallInfo] = [:]

    /// BLF：要監看的分機號碼，以及訂閱 URI → 分機號碼
    private var blfNumbers: [String] = []
    private var blfNumberByURI: [String: String] = [:]
    /// 每個分機最後回報給 UI 的燈號（重建訂閱期間略過暫時的「未知」，避免燈號閃一下）
    private var blfLastState: [String: BLFState] = [:]

    func start() throws {
        pj.delegate = self
        // CallKit 會負責啟用音訊工作階段；這裡只先設定類別與模式。
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat,
                                                         options: [.allowBluetoothHFP])
        try pj.start(withUserAgent: "Nuntius/0.1")
    }

    func register(account: SIPAccount, password: String) throws {
        self.account = account
        delegate?.engine(self, registrationChanged: .progress)
        let transport: RedezPjsuaTransport = {
            switch account.transport {
            case .udp: return .UDP
            case .tcp: return .TCP
            case .tls: return .TLS
            }
        }()
        // 外撥代理（選填）：加上 ;lr 讓 PJSIP 以鬆散路由（loose routing）送出
        let proxy = account.proxy.flatMap { p -> String? in
            p.isEmpty ? nil : "sip:\(p):\(account.port);transport=\(account.transport.rawValue);lr"
        }
        let nat = account.natSettings
        pj.configureNAT(withSTUNServer: nat.effectiveSTUNServer, ice: nat.iceEnabled,
                        rewriteContact: nat.rewriteContact, keepAliveSeconds: nat.keepAliveSeconds)
        try pj.registerIdentity(account.identityURI,
                                registrar: account.serverURI,
                                proxy: proxy,
                                authUser: account.authUsername ?? account.username,
                                password: password,
                                transport: transport)
        // 新帳號的 PBX 位址可能不同：重算訂閱 URI（實際 SUBSCRIBE 於註冊成功後才送出）
        applyBLF()
    }

    func unregister() {
        guard pj.hasAccount else { return }
        pj.unregister()
        blfLastState = [:]
        // 帳號刪除後 pjsua 不一定會再回呼，直接通知 UI
        delegate?.engine(self, registrationChanged: .cleared)
    }

    func call(_ number: String) throws -> UUID {
        guard let account else {
            throw NSError(domain: "Redez", code: 1, userInfo: [NSLocalizedDescriptionKey: tr("尚未設定帳號", "No account is set up")])
        }
        let callId = try makeCall(to: Self.targetURI(number, account: account))
        let id = UUID()
        idByCall[callId] = id
        calls[id] = CallInfo(id: id, remote: number, state: .outgoing)
        return id
    }

    private func makeCall(to uri: String) throws -> Int {
        var error: NSError?
        let callId = pj.makeCall(uri, error: &error)
        if callId < 0 {
            throw error ?? NSError(domain: "Redez", code: 2, userInfo: [NSLocalizedDescriptionKey: tr("撥號失敗", "Call failed")])
        }
        return callId
    }

    func answer(_ id: UUID) throws {
        guard let callId = callId(for: id) else { return }
        try pj.answerCall(callId)
    }

    func hangup(_ id: UUID) throws {
        guard let callId = callId(for: id) else { return }
        try pj.hangupCall(callId)
    }

    func setMuted(_ muted: Bool, call id: UUID) {
        guard let callId = callId(for: id) else { return }
        pj.setMuted(muted, call: callId)
        update(id) { $0.isMuted = muted }
    }

    func setHeld(_ held: Bool, call id: UUID) throws {
        guard let callId = callId(for: id) else { return }
        try pj.setHold(held, call: callId)
    }

    func sendDTMF(_ digit: Character, call id: UUID) {
        guard let callId = callId(for: id) else { return }
        pj.sendDTMF(String(digit), call: callId)
    }

    // MARK: 註冊維護
    func refreshRegistration() { pj.refreshRegistration() }
    func networkChanged() { pj.handleNetworkChange() }
    var isRegistered: Bool { pj.isRegistered }

    func audioSessionActivated(_ active: Bool) {
        pj.setSoundDeviceActive(active)
    }

    // MARK: 分機狀態（BLF）
    func setBLF(_ numbers: [String]) {
        blfNumbers = numbers
        applyBLF()
    }

    private func applyBLF() {
        guard let account else { return }
        var map: [String: String] = [:]
        let uris = blfNumbers.map { n -> String in
            let uri = Self.targetURI(n, account: account)
            map[uri] = n
            return uri
        }
        blfNumberByURI = map
        let numbers = Set(blfNumbers)
        blfLastState = blfLastState.filter { numbers.contains($0.key) }
        pj.setBLFTargets(uris)
    }

    @discardableResult
    func refreshBLF() -> BLFRefreshReport {
        guard account != nil, !blfNumbers.isEmpty else { return BLFRefreshReport() }
        let r = pj.resubscribeBLF()
        let number: (String) -> String = { [blfNumberByURI] uri in blfNumberByURI[uri] ?? uri }
        return BLFRefreshReport(sent: r.sent, recreated: r.recreated.map(number), failed: r.failed.map(number))
    }

    // MARK: 語音信箱（MWI）
    @discardableResult
    func checkVoicemail() -> Bool {
        guard account != nil else { return false }
        let ok = pj.checkVoicemail()
        if ok { delegate?.engine(self, voicemail: .subscribing) }
        return ok
    }

    // MARK: SIP MESSAGE
    func sendMessage(_ text: String, to number: String) throws {
        guard let account else {
            throw NSError(domain: "Redez", code: 1, userInfo: [NSLocalizedDescriptionKey: tr("尚未設定帳號", "No account is set up")])
        }
        try pj.sendMessage(text, to: Self.targetURI(number, account: account))
    }

    /// 送出訊息的 token（pjsua user_data）→ 訊息 id
    private var messageTokens: [Int: UUID] = [:]
    private var nextMessageToken = 1

    func sendMessage(_ text: String, to number: String, messageID: UUID) throws {
        guard let account else {
            throw NSError(domain: "Redez", code: 1, userInfo: [NSLocalizedDescriptionKey: tr("尚未設定帳號", "No account is set up")])
        }
        let token = nextMessageToken
        nextMessageToken += 1
        messageTokens[token] = messageID
        do {
            try pj.sendMessage(text, to: Self.targetURI(number, account: account), token: token)
        } catch {
            messageTokens[token] = nil
            throw error
        }
    }

    // MARK: - 工具

    private func callId(for id: UUID) -> Int? {
        idByCall.first(where: { $0.value == id })?.key
    }

    /// 撥號／訊息目的地。未帶 @ 時送往帳號的 PBX（domain:port），
    /// 連接埠非預設值（例如 5080）時一定要帶上，否則 INVITE 會送到 5060 而收不到回應（408）。
    static func targetURI(_ number: String, account: SIPAccount) -> String {
        let trimmed = number.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("@") else { return account.uri(forUser: trimmed) }
        let base = trimmed.lowercased().hasPrefix("sip:") ? trimmed : "sip:\(trimmed)"
        // TCP／TLS 帳號：要求通話與訊息也走相同傳輸
        // TCP/TLS accounts: calls and messages use the same transport
        return base + account.transportParameter
    }

    private func update(_ id: UUID, _ change: (inout CallInfo) -> Void) {
        guard var c = calls[id] else { return }
        change(&c)
        calls[id] = c
        delegate?.engine(self, callChanged: c)
    }

    /// 從 `"顯示名稱" <sip:1002@pbx.example.com>` 這類字串取出分機號碼。
    static func username(fromSIP value: String) -> String {
        var s = Substring(value)
        if let lt = s.firstIndex(of: "<"), let gt = s[lt...].firstIndex(of: ">") {
            s = s[s.index(after: lt)..<gt]
        }
        for scheme in ["sips:", "sip:", "tel:"] where s.lowercased().hasPrefix(scheme) {
            s = s.dropFirst(scheme.count)
            break
        }
        if let at = s.firstIndex(of: "@") { s = s[..<at] }
        if let semi = s.firstIndex(of: ";") { s = s[..<semi] }
        let result = s.trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? "未知" : result
    }
}

// MARK: - RedezPjsuaDelegate（主執行緒）
extension PjsipSIPEngine: RedezPjsuaDelegate {
    func pjsuaRegistrationChanged(withCode code: Int, reason: String, expires: Int) {
        DiagnosticsLog.log("SIP 註冊回應：\(code) \(reason) expires=\(expires)")
        let state: RegistrationState
        switch code {
        case 200..<300: state = expires > 0 ? .ok : .cleared
        case 100..<200: state = .progress
        default: state = .failed(code > 0 ? "\(code) \(reason)" : reason)
        }
        delegate?.engine(self, registrationChanged: state)
    }

    func pjsuaCall(_ callId: Int, changedPhase phase: RedezPjsuaCallPhase,
                   remote: String, lastCode: Int, lastReason: String) {
        let id: UUID
        if let existing = idByCall[callId] {
            id = existing
        } else {
            // 新來電：產生 UUID 並交給 CallKit
            id = UUID()
            idByCall[callId] = id
        }
        var info = calls[id] ?? CallInfo(id: id, remote: Self.username(fromSIP: remote), state: .incoming)

        switch phase {
        case .incoming:
            info.state = .incoming
        case .calling:
            info.state = .outgoing
        case .early:
            // 來電回 180 後也會進入 EARLY，仍維持「來電」狀態
            if info.state == .incoming { return }
            info.state = .ringing
        case .connecting:
            if info.state == .incoming { return }
            info.state = .outgoing
        case .confirmed:
            info.state = .connected
            if info.startedAt == nil { info.startedAt = Date() }
        case .disconnected:
            // 正常掛斷（BYE/CANCEL/2xx）不帶原因；其他失敗帶 SIP 狀態碼
            let normal = lastCode < 300 || lastCode == 487
            info.state = .ended(normal ? nil : "\(lastCode) \(lastReason)")
            idByCall[callId] = nil
            calls[id] = nil
            delegate?.engine(self, callChanged: info)
            return
        @unknown default:
            return
        }
        calls[id] = info
        delegate?.engine(self, callChanged: info)
    }

    func pjsuaCall(_ callId: Int, mediaHeld held: Bool) {
        guard let id = idByCall[callId], let current = calls[id] else { return }
        guard current.state == .connected || current.state == .held else { return }
        let newState: CallInfo.State = held ? .held : .connected
        if current.state != newState { update(id) { $0.state = newState } }
    }

    func pjsuaBLFChanged(_ info: RedezPjsuaBLFInfo) {
        guard let number = blfNumberByURI[info.uri] else { return }
        let state = BLFState.fromDialogInfo(subscription: info.subscriptionState, hasDialog: info.hasDialog,
                                            dialogState: info.dialogState, direction: info.direction,
                                            remoteIdentity: info.remoteIdentity,
                                            termCode: info.terminationCode, termReason: info.terminationReason)
        let previous = blfLastState[number]
        if case .offline(let reason) = state, previous != state {
            // 相同原因不重複記錄（例如沒有 hint 的分機，每次重試都回 404）
            DiagnosticsLog.log("BLF \(number) 訂閱終止：\(reason ?? "未知原因")")
        }
        // 重新訂閱時 pjsua 會先回報 SENT/ACCEPTED（＝未知）：已有燈號時保留，等 NOTIFY
        if state == .unknown, let previous, previous != .unknown { return }
        blfLastState[number] = state
        delegate?.engine(self, blfChanged: number, state: state)
    }

    func pjsuaVoicemailSummary(_ body: String, solicited: Bool) {
        guard let summary = VoicemailSummary.parse(body) else {
            DiagnosticsLog.log("語音信箱：無法解析 PBX 通知內容：\(body.replacingOccurrences(of: "\r\n", with: " | "))")
            return
        }
        delegate?.engine(self, voicemail: .summary(summary, solicited: solicited))
    }

    func pjsuaVoicemailSubscriptionState(_ state: String, reason: String) {
        switch state.uppercased() {
        case "SENT", "ACCEPTED", "PENDING":
            delegate?.engine(self, voicemail: .subscribing)
        case "TERMINATED":
            delegate?.engine(self, voicemail: .terminated(reason: reason))
        default:
            break   // ACTIVE：等 NOTIFY 帶留言數
        }
    }

    func pjsuaMessageStatus(_ token: Int, code: Int, reason: String) {
        guard let id = messageTokens.removeValue(forKey: token) else { return }
        let error: String? = (200..<300).contains(code) ? nil
            : (code == 404 || code == 480 ? tr("對方目前無法接收（\(code) \(reason)）", "Recipient is unavailable (\(code) \(reason))") : "\(code) \(reason)")
        if let error { DiagnosticsLog.log("訊息未送達：\(error)") }
        delegate?.engine(self, messageID: id, deliveredWithError: error)
    }

    func pjsuaMessage(from: String, body: String) {
        let peer = Self.username(fromSIP: from)
        delegate?.engine(self, didReceive: SIPTextMessage(peer: peer, text: body, incoming: true))
    }
}
