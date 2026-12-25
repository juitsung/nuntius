import Foundation

/// 不連任何 PBX 的假引擎：讓 SwiftUI 預覽與單元測試不需要 PBX 也能跑起 UI。
class MockSIPEngine: SIPEngine {
    weak var delegate: SIPEngineDelegate?
    private var calls: [UUID: CallInfo] = [:]

    func start() throws {}

    func register(account: SIPAccount, password: String) throws {
        delegate?.engine(self, registrationChanged: .progress)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.delegate?.engine(self, registrationChanged: .ok)
            self.checkVoicemail()
        }
    }

    func unregister() { delegate?.engine(self, registrationChanged: .cleared) }

    func call(_ number: String) throws -> UUID {
        let id = UUID()
        var c = CallInfo(id: id, remote: number, state: .outgoing)
        calls[id] = c
        delegate?.engine(self, callChanged: c)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            c.state = .connected; c.startedAt = Date()
            self.calls[id] = c
            self.delegate?.engine(self, callChanged: c)
        }
        return id
    }

    func answer(_ id: UUID) throws { update(id) { $0.state = .connected; $0.startedAt = Date() } }
    func hangup(_ id: UUID) throws { update(id) { $0.state = .ended(nil) }; calls[id] = nil }
    func setMuted(_ muted: Bool, call id: UUID) { update(id) { $0.isMuted = muted } }
    func setHeld(_ held: Bool, call id: UUID) throws { update(id) { $0.state = held ? .held : .connected } }
    func sendDTMF(_ digit: Character, call id: UUID) {}
    func audioSessionActivated(_ active: Bool) {}

    func sendMessage(_ text: String, to number: String, messageID: UUID) throws {
        try sendMessage(text, to: number)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.delegate?.engine(self, messageID: messageID, deliveredWithError: nil)
        }
    }

    func sendMessage(_ text: String, to number: String) throws {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.delegate?.engine(self, didReceive: SIPTextMessage(peer: number, text: "（模擬回覆）收到：\(text)", incoming: true))
        }
    }

    /// 模擬語音信箱：2 則新留言、5 則舊留言
    @discardableResult
    func checkVoicemail() -> Bool {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let s = VoicemailSummary(messagesWaiting: true, newCount: 2, oldCount: 5, urgentNew: 0, urgentOld: 0,
                                     account: "sip:*97@pbx.example.com")
            self.delegate?.engine(self, voicemail: .summary(s, solicited: true))
        }
        return true
    }

    private var blfNumbers: [String] = []

    /// 模擬 BLF：全部顯示閒置，198 顯示響鈴（方便預覽燈號）
    func setBLF(_ numbers: [String]) {
        blfNumbers = numbers
        emitBLF(numbers)
    }

    /// 模擬定期更新：每個分機再回報一次目前狀態（像 PBX 回 NOTIFY）
    @discardableResult
    func refreshBLF() -> BLFRefreshReport {
        emitBLF(blfNumbers)
        return BLFRefreshReport(sent: blfNumbers.count)
    }

    private func emitBLF(_ numbers: [String]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            for n in numbers {
                self.delegate?.engine(self, blfChanged: n, state: n == "198" ? .ringing(from: "146") : .idle)
            }
        }
    }

    private func update(_ id: UUID, _ f: (inout CallInfo) -> Void) {
        guard var c = calls[id] else { return }
        f(&c); calls[id] = c
        delegate?.engine(self, callChanged: c)
    }
}
