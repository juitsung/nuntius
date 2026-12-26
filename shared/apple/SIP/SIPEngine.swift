import Foundation

/// State of a call as seen by the UI.
struct CallInfo: Identifiable, Equatable {
    enum State: Equatable { case outgoing, incoming, ringing, connected, held, ended(String?) }
    let id: UUID
    var remote: String
    var state: State
    var isMuted = false
    var isSpeaker = false
    var startedAt: Date?
    /// English version of the end reason (for the diagnostics log; the UI shows the text in State.ended)
    var endReasonForLog: String?
}

struct SIPTextMessage: Identifiable, Equatable, Codable {
    /// Status of a sent message (received messages are always .sent)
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

/// SIP engine event callbacks.
protocol SIPEngineDelegate: AnyObject {
    func engine(_ engine: SIPEngine, registrationChanged state: RegistrationState)
    func engine(_ engine: SIPEngine, callChanged call: CallInfo)
    func engine(_ engine: SIPEngine, didReceive message: SIPTextMessage)
    /// Extension status (BLF) changed; number is the extension passed to setBLF
    func engine(_ engine: SIPEngine, blfChanged number: String, state: BLFState)
    /// Voicemail (MWI) event
    func engine(_ engine: SIPEngine, voicemail event: VoicemailEvent)
    /// The PBX responded to a message we sent: a nil error means it was accepted (2xx)
    func engine(_ engine: SIPEngine, messageID: UUID, deliveredWithError error: String?)
}

extension SIPEngineDelegate {
    func engine(_ engine: SIPEngine, blfChanged number: String, state: BLFState) {}
    func engine(_ engine: SIPEngine, voicemail event: VoicemailEvent) {}
    func engine(_ engine: SIPEngine, messageID: UUID, deliveredWithError error: String?) {}
}

/// Abstract SIP engine. The UI and CallKit depend only on this protocol,
/// so implementations can be swapped: PjsipSIPEngine (production, PJSIP/pjsua) and MockSIPEngine (SwiftUI previews).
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

    /// Called when CallKit activates or deactivates the audio session
    func audioSessionActivated(_ active: Bool)

    // MARK: Registration upkeep (standby reliability)
    /// Sends REGISTER again right away
    func refreshRegistration()
    /// The network changed (Wi‑Fi switch, new IP)
    func networkChanged()
    /// Whether the engine is actually still registered
    var isRegistered: Bool { get }

    // MARK: Optional feature: SIP MESSAGE (RFC 3428)
    func sendMessage(_ text: String, to number: String) throws
    /// Sends a message and tracks the result: the PBX's response is reported through engine(_:messageID:deliveredWithError:)
    func sendMessage(_ text: String, to number: String, messageID: UUID) throws

    // MARK: Optional feature: extension status (BLF, RFC 4235 dialog events)
    /// Sets the extensions to monitor. SUBSCRIBE is only sent after registering, and canceled automatically on account change or sign-out.
    func setBLF(_ numbers: [String])
    /// Periodic extension status refresh: sends SUBSCRIBE again for each subscription (the PBX answers with a NOTIFY carrying the current state)
    /// and recreates terminated ones. Does nothing if not registered.
    @discardableResult
    func refreshBLF() -> BLFRefreshReport

    // MARK: Optional feature: voicemail (MWI, RFC 3842 message-summary)
    /// Asks the PBX for the message counts right now (sends SUBSCRIBE again). Returns false if not registered.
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
