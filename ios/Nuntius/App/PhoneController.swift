import Foundation
import SwiftUI
import AVFoundation
import Network
import UIKit
import UserNotifications

/// The app's central state: account, registration, current call and messages. The UI only talks to this object.
@MainActor
final class PhoneController: ObservableObject {
    @Published private(set) var account: SIPAccount?
    @Published private(set) var registration: RegistrationState = .none
    @Published private(set) var activeCall: CallInfo?
    @Published private(set) var recents: [CallInfo] = []
    /// Messages (SIP MESSAGE), stored on the phone (MessageStore)
    @Published private(set) var messages: [SIPTextMessage] = [] {
        didSet { messageStore.saveMessages(messages) }
    }
    /// When each conversation was last read (used for unread counts)
    @Published private(set) var messagesLastRead: [String: Date] = [:] {
        didSet { messageStore.saveLastRead(messagesLastRead) }
    }
    @Published var lastError: String?
    /// Extension status (BLF): extension number → lamp state; no entry means "unknown"
    @Published private(set) var blfStates: [String: BLFState] = [:]
    /// When the PBX last reported extension status (NOTIFY); nil if nothing has arrived yet
    @Published private(set) var blfLastUpdated: Date?
    /// Auto-refresh interval for extension status (More → Extension Status (BLF))
    @Published private(set) var blfRefreshInterval: BLFRefreshInterval
    /// "Register this extension" switch: when off, the account is kept but not registered with the PBX (no outgoing or incoming calls)
    @Published private(set) var isRegistrationEnabled: Bool
    /// iPhone integration switches (More → iPhone Integration)
    @Published private(set) var nativeSettings: NativeIntegrationSettings
    /// Incremented when the contact cache updates, so views showing names refresh
    @Published private(set) var contactsRevision = 0
    /// If the native call screen setting changes during a call, it is applied after the call ends
    @Published private(set) var hasPendingNativeChange = false
    /// Voicemail: message counts reported by the PBX (MWI)
    @Published private(set) var voicemail: VoicemailStatus = .unknown

    /// The app's only instance
    static let shared = PhoneController()

    private let engine: SIPEngine
    private let store: AccountStore
    private let settingsDefaults: UserDefaults
    /// Only set when CallKit is in use; nil when "Use the native iPhone call screen" is off
    private var callKit: CallKitManager?
    private lazy var appAudio = AppCallAudio(engine: engine)
    private let contacts = ContactDirectory()

    private let messageStore: MessageStore

    init(engine: SIPEngine = SIPEngineFactory.make(), store: AccountStore = AccountStore(),
         settingsDefaults: UserDefaults = .standard, messageStore: MessageStore = MessageStore()) {
        self.engine = engine
        self.store = store
        self.settingsDefaults = settingsDefaults
        self.messageStore = messageStore
        self.messages = messageStore.loadMessages()
        self.messagesLastRead = messageStore.loadLastRead()
        self.isRegistrationEnabled = store.isRegistrationEnabled
        self.nativeSettings = NativeIntegrationSettings.load(from: settingsDefaults)
        self.blfRefreshInterval = BLFRefreshInterval.load(from: settingsDefaults)
        AppLifecycleDiagnostics.shared.start()
        engine.delegate = self
        do { try engine.start() } catch {
            lastError = error.localizedDescription
            DiagnosticsLog.log("❌ SIP engine failed to start: \(LogText.describe(error))")
        }
        applyCallKitSetting()
        contacts.onChange = { [weak self] in self?.contactsRevision += 1 }
        if nativeSettings.contactNames { contacts.reload() }
        observeAudioRoute()
        startStandbyMonitoring()
        scheduleBLFRefreshTimer()
        if let (acc, pwd) = store.load() {
            account = acc
            if !isRegistrationEnabled { DiagnosticsLog.log("Launch: \"Register this extension\" is off; not registering") }
            connect(acc, password: pwd)
        }
    }

    // MARK: Standby reliability
    private let pathMonitor = NWPathMonitor()
    private var lastPathSignature: String?
    private var heartbeat: Timer?

    /// Watches for network changes, and checks registration and background standby every 60 seconds.
    /// (Silent audio keeps the app running in the background, so the Timer still fires.)
    private func startStandbyMonitoring() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            // Include the default gateway so a switch to another Wi‑Fi network is detected even if the interface name stays the same
            let signature = path.status == .satisfied
                ? path.availableInterfaces.map(\.name).joined(separator: ",")
                    + "|" + path.gateways.map { "\($0)" }.joined(separator: ",")
                : "offline"
            Task { @MainActor in self?.networkPathChanged(signature, satisfied: path.status == .satisfied) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "Nuntius.path"))

        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.standbyCheck() }
        }
        RunLoop.main.add(timer, forMode: .common)   // Keep firing while the user scrolls
        heartbeat = timer
    }

    private func networkPathChanged(_ signature: String, satisfied: Bool) {
        defer { lastPathSignature = signature }
        if signature != lastPathSignature {
            DiagnosticsLog.log("Network path: \(satisfied ? "available" : "offline") [\(signature)] (previously [\(lastPathSignature ?? "none")])")
        }
        guard let last = lastPathSignature, last != signature, satisfied, account != nil,
              isRegistrationEnabled else { return }
        // Wi‑Fi reconnected or the IP changed: the old SIP connection is dead, so rebuild it and register again right away
        DiagnosticsLog.log("Network changed; rebuilding SIP connection and re-registering")
        engine.networkChanged()
    }

    private func standbyCheck() {
        guard account != nil, activeCall == nil, isRegistrationEnabled else { return }
        if inBackground {
            // Log a background heartbeat: a gap in the log means iOS suspended or terminated the app at that point
            let remaining = UIApplication.shared.backgroundTimeRemaining
            let remainText = remaining > 100_000 ? "unlimited (audio keep-alive)" : "\(Int(remaining)) s"
            let reg = registration.logLabel, pjOK = engine.isRegistered
            keepAlive.ensureRunning { status in
                DiagnosticsLog.log("Background heartbeat: registration=\(reg) engineRegistered=\(pjOK) keepAlive=\(status) backgroundTimeRemaining=\(remainText)")
            }
        }
        switch registration {
        case .ok:
            if !engine.isRegistered {
                DiagnosticsLog.log("Heartbeat: engine is no longer registered; sending REGISTER again")
                engine.refreshRegistration()
            }
        case .progress:
            break
        default:
            DiagnosticsLog.log("Heartbeat: registration state is \"\(registration.logLabel)\"; re-registering")
            reRegister()   // Failed or signed out: register again
        }
    }

    // MARK: Background standby
    private let keepAlive = BackgroundKeepAlive.shared
    private var inBackground = false

    /// App entered the background: if there's no call, start background standby to stay registered for incoming calls
    func enterBackground() {
        inBackground = true
        // Sent to the background while ringing without CallKit: alert with a notification instead and keep running
        if callKit == nil, let c = activeCall, c.state == .incoming {
            appAudio.stopRinging()
            let name = displayName(for: c.remote)
            appAudio.postIncomingNotification(caller: name.map { "\($0)（\(c.remote)）" } ?? c.remote)
            keepAlive.start()
            return
        }
        // Registration is off: no background standby needed (no silent audio, no re-registering)
        guard activeCall == nil, account != nil, isRegistrationEnabled else { return }
        // Request a little background time so the silent audio is really playing before iOS suspends the app
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "RedezKeepAliveStart") {
            DiagnosticsLog.log("⚠️ Background task for starting keep-alive timed out")
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        keepAlive.start { [weak self] ok in
            Task { @MainActor in
                if !ok, self?.inBackground == true {
                    DiagnosticsLog.log("⚠️ Background keep-alive did not start; iOS may suspend the app within seconds, and calls will not come in")
                }
                // If not registered, register again while the app is still running
                if let self, self.inBackground, self.registration != .ok, self.registration != .progress {
                    self.reRegister()
                }
                if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid }
            }
        }
    }

    /// App returned to the foreground: stop background standby, and register again if the registration was lost
    func enterForeground() {
        inBackground = false
        keepAlive.stop(reason: "returned to foreground")
        guard account != nil, isRegistrationEnabled else { return }
        if registration == .ok {
            engine.refreshRegistration()
            refreshBLF(trigger: .foreground)   // Lamp states may have gone stale in the background
        }
        else if registration != .progress { reRegister() }
    }

    // MARK: Account
    func apply(_ payload: ProvisioningPayload) {
        var acc = payload.makeAccount()
        // If the QR code has no BLF or pickup fields, keep the values the user already set on the phone
        if payload.blf == nil, let old = account?.blf { acc.blf = old }
        if acc.pickup == nil, let old = account?.pickup { acc.pickup = old }
        if acc.voicemail == nil, let old = account?.voicemail { acc.voicemail = old }
        save(acc, password: payload.pass)
    }

    func save(_ acc: SIPAccount, password: String) {
        // Different extension or PBX: the old message counts no longer apply
        if let old = account, old.username != acc.username || old.domain != acc.domain { resetVoicemail() }
        store.save(acc, password: password)
        account = acc
        connect(acc, password: password)
    }

    /// Change the NAT traversal settings: saved, then applied by registering again
    func updateNATSettings(_ settings: NATSettings) {
        guard var acc = account, acc.natSettings != settings else { return }
        acc.natSettings = settings
        account = acc
        store.update(acc)
        reRegister()
    }

    func reRegister() {
        guard let (acc, pwd) = store.load() else { return }
        connect(acc, password: pwd)
    }

    func signOut() {
        engine.unregister()
        engine.setBLF([])
        store.clear()   // Also resets the registration switch to on
        account = nil
        isRegistrationEnabled = true
        registration = .none
        resetBLFStates()
        resetVoicemail()
    }

    /// Toggles "Register this extension". Off = unregister (the account is kept); on = register again with the saved account.
    func setRegistrationEnabled(_ enabled: Bool) {
        guard enabled != isRegistrationEnabled else { return }
        if !enabled, activeCall != nil {
            lastError = tr("通話中無法停用註冊，請先結束通話", "Can’t turn off registration during a call. End the call first.")
            return
        }
        isRegistrationEnabled = enabled
        store.isRegistrationEnabled = enabled
        DiagnosticsLog.log("User turned \(enabled ? "on" : "off") \"Register this extension\"\(inBackground ? " (background)" : "")")
        if enabled {
            reRegister()   // BLF resubscribes automatically once registration succeeds
            if inBackground, activeCall == nil, account != nil { keepAlive.start() }
        } else {
            // engine.unregister cancels the BLF subscriptions first, then sends a REGISTER with expires=0
            engine.unregister()
            registration = .disabled
            resetBLFStates()
            resetVoicemail()
            keepAlive.stop(reason: "registration turned off")
        }
    }

    private func connect(_ acc: SIPAccount, password: String) {
        // Registration is off: save the settings only, without sending REGISTER (saving an account or scanning a QR code never turns it back on)
        guard isRegistrationEnabled else {
            resetBLFStates()
            resetVoicemail()
            registration = .disabled
            return
        }
        AVAudioApplication.requestRecordPermission { _ in }
        // New account or re-registration: old subscriptions are canceled, so lamps go back to unknown until a new NOTIFY arrives
        resetBLFStates()
        engine.setBLF(acc.blfEntries.map(\.number))
        do { try engine.register(account: acc, password: password) }
        catch { registration = .failed(error.localizedDescription, log: LogText.describe(error)) }
    }

    // MARK: Voicemail (MWI)
    var voicemailSettings: VoicemailSettings { account?.voicemailSettings ?? .default }
    private var lastVoicemailNewCount: Int?

    /// Calls voicemail (e.g. *97)
    func callVoicemail() {
        let n = voicemailSettings.trimmedNumber
        guard !n.isEmpty else { lastError = tr("尚未設定語音信箱號碼，請到「更多 → 語音信箱」設定。", "No voicemail number is set. Set it in More → Voicemail."); return }
        DiagnosticsLog.log("Calling voicemail: \(n)")
        dial(n)
    }

    /// Asks the PBX for the message counts right now
    func checkVoicemail() {
        guard isRegistrationEnabled else { lastError = Self.registrationDisabledMessage; return }
        guard registration == .ok else { lastError = tr("尚未完成註冊，無法查詢語音信箱", "Not registered yet; can’t check voicemail"); return }
        if engine.checkVoicemail() {
            DiagnosticsLog.log("Voicemail: manual check")
            if voicemail.summary == nil { voicemail = .checking }
        } else {
            lastError = tr("目前無法查詢語音信箱，請稍後再試", "Can’t check voicemail right now. Please try again later.")
        }
    }

    /// Changes the voicemail number: saves the setting only, without re-registering
    func updateVoicemailSettings(_ settings: VoicemailSettings) {
        guard var acc = account else { return }
        var s = settings
        s.number = s.trimmedNumber
        guard s != acc.voicemailSettings else { return }
        acc.voicemailSettings = s
        account = acc
        store.update(acc)
        DiagnosticsLog.log("Voicemail number: \(s.number)")
    }

    private func resetVoicemail() {
        voicemail = .unknown
        lastVoicemailNewCount = nil
        updateAppBadge()
        VoicemailNotifier.shared.clearNotification()
    }

    func handleVoicemail(_ event: VoicemailEvent, now: Date = Date()) {
        guard isRegistrationEnabled, account != nil else { return }
        switch event {
        case .subscribing:
            if case .unknown = voicemail { voicemail = .checking }
            if case .unavailable = voicemail { voicemail = .checking }
        case .terminated(let reason):
            // If a summary already exists (e.g. from a NOTIFY the PBX sent on its own), keep it and just log this
            if voicemail.summary == nil {
                let text = VoicemailEvent.explain(reason)
                if voicemail != .unavailable(text) { DiagnosticsLog.log("Voicemail: \(event.logDescription)") }
                voicemail = .unavailable(text)
            } else {
                DiagnosticsLog.log("Voicemail subscription ended (keeping last message count): \(reason)")
            }
        case .summary(let summary, let solicited):
            let newCount = summary.effectiveNewCount
            if voicemail.summary != summary {
                DiagnosticsLog.log("Voicemail: new \(summary.newCount.map(String.init) ?? "?"), "
                                   + "old \(summary.oldCount.map(String.init) ?? "?")"
                                   + " (\(solicited ? "query response" : "unsolicited PBX notify"))")
            }
            voicemail = .summary(summary, updated: now)
            // More new messages (the first summary doesn't alert, so opening the app doesn't trigger a notification every time)
            if let last = lastVoicemailNewCount, newCount > last {
                VoicemailNotifier.shared.notifyNewMessages(newCount: newCount, urgent: summary.urgentNew)
            } else if newCount == 0 {
                VoicemailNotifier.shared.clearNotification()
            }
            lastVoicemailNewCount = newCount
            updateAppBadge()
        }
    }

    // MARK: Extension status (BLF) and call pickup
    var blfEntries: [BLFEntry] { account?.blfEntries ?? [] }

    func blfState(for number: String) -> BLFState { blfStates[number] ?? .unknown }

    /// Changes the BLF list: saves it and adds or removes subscriptions, without re-registering
    func updateBLF(_ entries: [BLFEntry]) {
        guard var acc = account else { return }
        let cleaned = BLFEntry.dedupe(entries.compactMap { e in
            var e = e
            e.number = e.number.trimmingCharacters(in: .whitespaces)
            return e.number.isEmpty ? nil : e
        })
        acc.blfEntries = cleaned
        account = acc
        store.update(acc)
        let numbers = Set(cleaned.map(\.number))
        blfStates = blfStates.filter { numbers.contains($0.key) }
        engine.setBLF(cleaned.map(\.number))
    }

    // MARK: Periodic extension status refresh
    private var blfRefreshTimer: Timer?
    private var lastBLFRefreshAt: Date?
    /// The last refresh problem written to the diagnostics log (repeats of the same problem aren't logged)
    private var lastBLFProblem: String?

    /// Current interval of the auto-refresh timer (for tests; nil when off)
    var blfRefreshTimerInterval: TimeInterval? { blfRefreshTimer?.timeInterval }

    func setBLFRefreshInterval(_ interval: BLFRefreshInterval) {
        guard interval != blfRefreshInterval else { return }
        DiagnosticsLog.log("Extension status auto-refresh: \(blfRefreshInterval.logLabel) → \(interval.logLabel)")
        blfRefreshInterval = interval
        interval.save(to: settingsDefaults)
        scheduleBLFRefreshTimer()
        if interval != .off { refreshBLF(trigger: .manual) }
    }

    private func scheduleBLFRefreshTimer() {
        blfRefreshTimer?.invalidate()
        blfRefreshTimer = nil
        guard let seconds = blfRefreshInterval.seconds else { return }
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.blfRefreshTick() }
        }
        timer.tolerance = seconds * 0.1   // Let iOS coalesce wakeups to save battery
        RunLoop.main.add(timer, forMode: .common)
        blfRefreshTimer = timer
    }

    /// Auto-refresh timer fired
    func blfRefreshTick() {
        guard blfRefreshInterval != .off else { return }
        refreshBLF(trigger: .timer)
    }

    /// Refreshes extension status: sends SUBSCRIBE again; the PBX's NOTIFY then updates the lamps and the "last updated" time.
    /// Only runs when registered, with the registration switch on, and in the foreground or background standby; skipped within 3 seconds of the last refresh to avoid overlap.
    @discardableResult
    func refreshBLF(trigger: BLFRefreshTrigger, now: Date = Date()) -> Bool {
        guard BLFRefreshPolicy.canRefresh(registration: registration, registrationEnabled: isRegistrationEnabled,
                                          hasEntries: !blfEntries.isEmpty, inBackground: inBackground,
                                          backgroundStandby: keepAlive.isEnabled,
                                          lastRefresh: lastBLFRefreshAt, now: now) else { return false }
        lastBLFRefreshAt = now
        let report = engine.refreshBLF()
        // Log only problems (recreated or failed), and each one only once, so a 15-second refresh doesn't flood the diagnostics log
        let problem = report.problemSignature
        if problem != lastBLFProblem {
            if let problem { DiagnosticsLog.log("Extension status refresh (\(trigger.logName)): \(problem)") }
            else if lastBLFProblem != nil { DiagnosticsLog.log("Extension status refresh: back to normal") }
            lastBLFProblem = problem
        }
        return true
    }

    /// Pull to refresh / Refresh button: sends the refresh and waits for the PBX's NOTIFY (up to about 2 seconds)
    func refreshBLFAndWait() async {
        let started = Date()
        refreshBLF(trigger: .manual)
        guard registration == .ok, !blfEntries.isEmpty else { return }
        for _ in 0..<20 {
            if let t = blfLastUpdated, t >= started.addingTimeInterval(-0.5) { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// NOTIFY received: update the "last updated" time (at most once per second to limit redraws)
    private func markBLFUpdated(_ now: Date = Date()) {
        if let last = blfLastUpdated, now.timeIntervalSince(last) < 1 { return }
        blfLastUpdated = now
    }

    private func resetBLFStates() {
        blfStates = [:]
        blfLastUpdated = nil
        lastBLFRefreshAt = nil
    }

    func addBLF(_ entry: BLFEntry) { updateBLF(blfEntries + [entry]) }

    func replaceBLF(_ entry: BLFEntry) {
        updateBLF(blfEntries.map { $0.id == entry.id ? entry : $0 })
    }

    func removeBLF(_ entry: BLFEntry) { updateBLF(blfEntries.filter { $0.id != entry.id }) }

    func updatePickup(_ settings: PickupSettings) {
        guard var acc = account else { return }
        acc.pickupSettings = settings
        account = acc
        store.update(acc)
    }

    /// Directed pickup: dials the pickup prefix plus the extension (**196 by default)
    func pickup(_ number: String) {
        guard let code = account?.pickupSettings.directedPickupNumber(for: number) else {
            lastError = tr("尚未設定指定代接前綴（更多 → 代接設定）", "No directed pickup prefix is set (More → Pickup Settings)")
            return
        }
        DiagnosticsLog.log("Pickup: dialing \(code)")
        dial(code)
    }

    /// Group pickup: dials pickupexten from features.conf (*8 by default)
    func groupPickup() {
        let code = account?.pickupSettings.groupCode.trimmingCharacters(in: .whitespaces) ?? ""
        guard !code.isEmpty else {
            lastError = tr("尚未設定群組代接代碼（更多 → 代接設定）", "No group pickup code is set (More → Pickup Settings)")
            return
        }
        dial(code)
    }

    // MARK: Calls
    /// Shown when the user tries to call or send a message while registration is off
    static var registrationDisabledMessage: String { tr("此分機已停用註冊，無法撥打電話。請到「更多 → 帳號」開啟「註冊此分機」。", "Registration is off for this extension, so calls can’t be made. Turn on “Register this extension” in More → Account.") }

    func dial(_ number: String) {
        let n = number.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        guard isRegistrationEnabled else {
            lastError = Self.registrationDisabledMessage
            return
        }
        guard activeCall == nil else {
            lastError = tr("目前已有通話，請先結束通話", "A call is already in progress. End it first.")
            return
        }
        do {
            let id = try engine.call(n)
            activeCall = CallInfo(id: id, remote: n, state: .outgoing)
            if let callKit {
                callKit.startOutgoing(id: id, number: n, name: displayName(for: n))
            } else {
                appAudio.activate()   // Without CallKit, the app activates call audio itself
            }
        } catch { lastError = error.localizedDescription }
    }

    // MARK: Calls started by the system (Phone app Recents / Contacts)
    private var pendingDial: String?

    /// The system asked us to place a call. The app may have just been woken up and still be registering, so wait for registration before dialing (up to 20 seconds)
    func dialFromSystem(_ number: String, source: String) {
        let n = number.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        DiagnosticsLog.log("Dial requested by \(source): \(n)")
        guard account != nil else { lastError = tr("尚未設定分機帳號，無法撥號", "No extension account is set up; can’t call"); return }
        guard isRegistrationEnabled else { lastError = Self.registrationDisabledMessage; return }
        if registration == .ok { dial(n); return }
        pendingDial = n
        if registration != .progress { reRegister() }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, self.pendingDial == n else { return }
            self.pendingDial = nil
            self.lastError = tr("尚未完成註冊，無法撥打 \(n)。請稍後再試。", "Not registered yet; can’t call \(n). Please try again later.")
        }
    }

    private func firePendingDialIfReady() {
        guard registration == .ok, let n = pendingDial else { return }
        pendingDial = nil
        dial(n)
    }

    func answer() {
        guard let c = activeCall else { return }
        if let callKit { callKit.answer(id: c.id) } else {
            appAudio.stopRinging()
            appAudio.removeIncomingNotification()
            appAudio.activate()
            try? engine.answer(c.id)
        }
    }
    func hangup() {
        guard let c = activeCall else { return }
        if let callKit { callKit.end(id: c.id) } else { try? engine.hangup(c.id) }
    }
    func toggleMute() {
        guard let c = activeCall else { return }
        if let callKit { callKit.setMuted(id: c.id, !c.isMuted) } else { engine.setMuted(!c.isMuted, call: c.id) }
    }
    func toggleHold() {
        guard let c = activeCall else { return }
        let hold = c.state != .held
        // Hold through CallKit so the Hold button on the native call screen lights up too
        if let callKit { callKit.setHeld(id: c.id, hold) } else { try? engine.setHeld(hold, call: c.id) }
    }
    func toggleSpeaker() {
        guard var c = activeCall else { return }
        c.isSpeaker.toggle()
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(c.isSpeaker ? .speaker : .none)
        activeCall = c
    }

    /// Audio route changed (speaker toggled on the native call screen, Bluetooth headset connected): sync the in-app speaker button
    private func observeAudioRoute() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                               object: nil, queue: nil) { [weak self] _ in
            let speaker = AVAudioSession.sharedInstance().currentRoute.outputs
                .contains { $0.portType == .builtInSpeaker }
            Task { @MainActor in
                guard let self, var c = self.activeCall, c.isSpeaker != speaker else { return }
                c.isSpeaker = speaker
                self.activeCall = c
            }
        }
    }

    // MARK: iPhone integration
    /// Display name: the custom BLF name first, then iOS Contacts (requires "Show contact names for callers")
    func displayName(for number: String) -> String? {
        if let label = blfEntries.first(where: { $0.number == number })?.label?
            .trimmingCharacters(in: .whitespaces), !label.isEmpty { return label }
        guard nativeSettings.contactNames else { return nil }
        return contacts.name(for: number)
    }

    var contactsAuthorized: Bool { ContactDirectory.isAuthorized }

    /// Shows the permission prompt if we haven't asked yet; opens the Settings app if access was denied
    func requestContactsAccess() {
        if ContactDirectory.authorizationStatus == .notDetermined {
            contacts.requestAccess { [weak self] _ in self?.contactsRevision += 1 }
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    func updateNativeSettings(_ new: NativeIntegrationSettings) {
        let old = nativeSettings
        guard new != old else { return }
        nativeSettings = new
        new.save(to: settingsDefaults)
        DiagnosticsLog.log("Integration settings: \(new.changes(from: old).joined(separator: ", "))")

        if new.contactNames != old.contactNames {
            if new.contactNames {
                if ContactDirectory.authorizationStatus == .notDetermined {
                    contacts.requestAccess { [weak self] _ in self?.contactsRevision += 1 }
                } else { contacts.reload() }
            } else { contacts.clear() }
        }
        if new.callKitEnabled != old.callKitEnabled || new.effectiveShowInRecents != old.effectiveShowInRecents {
            if activeCall != nil {
                hasPendingNativeChange = true
                DiagnosticsLog.log("Call in progress: the native call screen setting will be applied after the call ends")
            } else {
                applyCallKitSetting()
            }
        }
    }

    /// Creates, rebuilds or disables CallKit to match the settings (only called when there's no call)
    private func applyCallKitSetting() {
        hasPendingNativeChange = false
        callKit?.invalidate()
        callKit = nil
        if nativeSettings.callKitEnabled {
            callKit = CallKitManager(engine: engine, includesCallsInRecents: nativeSettings.effectiveShowInRecents)
        }
        DiagnosticsLog.log("Call UI: \(callKit == nil ? "in-app call screen (no CallKit)" : "native iPhone call screen (CallKit)")"
                           + "; show in Recents=\(nativeSettings.effectiveShowInRecents ? "on" : "off")")
    }

    /// Lets tests check whether CallKit is in use
    var isUsingCallKit: Bool { callKit != nil }
    func sendDTMF(_ d: Character) { if let c = activeCall { engine.sendDTMF(d, call: c.id) } }

    // MARK: Messages (SIP MESSAGE)
    /// The chat currently open (the other party's extension); messages arriving there count as read and don't trigger a notification
    private(set) var activeChatPeer: String?

    var conversations: [Conversation] { MessageStore.conversations(messages, lastRead: messagesLastRead) }
    var unreadMessageCount: Int { conversations.reduce(0) { $0 + $1.unread } }
    func messages(with peer: String) -> [SIPTextMessage] { messages.filter { $0.peer == peer } }

    func openChat(_ peer: String) {
        activeChatPeer = peer
        markRead(peer)
    }

    func closeChat(_ peer: String) {
        if activeChatPeer == peer { activeChatPeer = nil }
    }

    func markRead(_ peer: String) {
        guard let last = messages.last(where: { $0.peer == peer && $0.incoming })?.date else { return }
        if (messagesLastRead[peer] ?? .distantPast) < last {
            messagesLastRead[peer] = last
            updateAppBadge()
        }
    }

    func deleteConversation(_ peer: String) {
        messages.removeAll { $0.peer == peer }
        messagesLastRead[peer] = nil
        updateAppBadge()
    }

    func deleteMessage(_ id: UUID) {
        messages.removeAll { $0.id == id }
        updateAppBadge()
    }

    func sendMessage(_ text: String, to number: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let peer = number.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty, !peer.isEmpty else { return }
        let m = SIPTextMessage(peer: peer, text: body, incoming: false, status: .sending)
        messages.append(m)
        deliver(m)
    }

    /// Resends an undelivered message (moves it to the end of the conversation)
    func resendMessage(_ id: UUID) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        var m = messages.remove(at: i)
        m.date = Date()
        m.status = .sending
        messages.append(m)
        deliver(m)
    }

    private func deliver(_ m: SIPTextMessage) {
        let id = m.id
        guard isRegistrationEnabled else {
            setMessageStatus(id, .failed(tr("此分機已停用註冊", "Registration is off for this extension")))
            return
        }
        guard registration == .ok else {
            setMessageStatus(id, .failed(tr("尚未註冊", "Not registered")))
            return
        }
        do { try engine.sendMessage(m.text, to: m.peer, messageID: id) }
        catch { setMessageStatus(id, .failed(error.localizedDescription)) }
    }

    private func setMessageStatus(_ id: UUID, _ status: SIPTextMessage.Status) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].status = status
    }

    /// App icon badge: new voicemails + unread messages
    func updateAppBadge() {
        VoicemailNotifier.shared.setBadge(voicemail.badgeCount + unreadMessageCount)
    }
}

extension PhoneController: SIPEngineDelegate {
    nonisolated func engine(_ engine: SIPEngine, registrationChanged state: RegistrationState) {
        Task { @MainActor in
            // Registration is off: ignore late reports from the engine (e.g. "signed out" after unregistering) and stay "disabled"
            guard self.isRegistrationEnabled else {
                if self.registration != .disabled { self.registration = .disabled }
                return
            }
            if self.registration != state {
                DiagnosticsLog.log("Registration: \(self.registration.logLabel) → \(state.logLabel)\(self.inBackground ? " (background)" : "")")
            }
            self.registration = state
            if state == .ok {
                self.firePendingDialIfReady()
                // pjsua sends the voicemail SUBSCRIBE automatically after registering
                if case .unknown = self.voicemail { self.voicemail = .checking }
            }
            switch state {
            case .cleared, .none:
                if self.voicemail != .unknown { self.resetVoicemail() }
                // Signed out: subscriptions are canceled, so lamps go back to unknown
                // (On a temporary registration failure, keep the last lamp states; pjsua refreshes or retries its subscriptions itself.)
                if !self.blfStates.isEmpty || self.blfLastUpdated != nil { self.resetBLFStates() }
            default: break
            }
        }
    }

    nonisolated func engine(_ engine: SIPEngine, blfChanged number: String, state: BLFState) {
        Task { @MainActor in
            guard self.isRegistrationEnabled,
                  self.blfEntries.contains(where: { $0.number == number }) else { return }
            if self.blfStates[number] != state { self.blfStates[number] = state }
            self.markBLFUpdated()
        }
    }

    nonisolated func engine(_ engine: SIPEngine, voicemail event: VoicemailEvent) {
        Task { @MainActor in self.handleVoicemail(event) }
    }

    nonisolated func engine(_ engine: SIPEngine, callChanged call: CallInfo) {
        Task { @MainActor in
            var c = call
            if let prev = activeCall, prev.id == c.id { c.isSpeaker = prev.isSpeaker }
            switch c.state {
            case .incoming:
                DiagnosticsLog.log("Incoming call: \(LogText.party(c.remote))\(inBackground ? " (background)" : "")\(callKit == nil ? " (in-app screen)" : "")")
                activeCall = c
                let name = displayName(for: c.remote)
                if callKit != nil {
                    // Stop the background silent audio first and hand audio over to CallKit, then show the native incoming call screen
                    keepAlive.stop(reason: "incoming call") { [weak self] in
                        Task { @MainActor in self?.callKit?.reportIncoming(id: c.id, from: c.remote, name: name) }
                    }
                } else if inBackground {
                    // Without CallKit: keep standby running in the background (otherwise the app gets suspended) and send a local notification instead
                    appAudio.postIncomingNotification(caller: name.map { "\($0)（\(c.remote)）" } ?? c.remote)
                } else {
                    appAudio.startRinging()
                }
            case .connected:
                if activeCall?.state != .connected { callKit?.reportConnected(id: c.id) }
                appAudio.stopRinging()
                appAudio.removeIncomingNotification()
                activeCall = c
            case .ended(let reason):
                DiagnosticsLog.log("Call ended: \(LogText.party(c.remote))\(c.endReasonForLog.map { " (\($0))" } ?? "")")
                callKit?.reportEnded(id: c.id, failed: reason != nil)
                appAudio.stopRinging()
                appAudio.removeIncomingNotification()
                appAudio.deactivate()
                recents.insert(c, at: 0)
                activeCall = nil
                if let reason { lastError = tr("通話結束：\(reason)", "Call ended: \(reason)") }
                if hasPendingNativeChange { applyCallKitSetting() }
                // Still in the background: resume background standby once CallKit releases the audio
                if inBackground {
                    try? await Task.sleep(for: .seconds(1.5))
                    if inBackground, activeCall == nil, isRegistrationEnabled { keepAlive.start() }
                }
            default:
                activeCall = c
            }
        }
    }

    nonisolated func engine(_ engine: SIPEngine, didReceive message: SIPTextMessage) {
        Task { @MainActor in
            self.messages.append(message)
            DiagnosticsLog.log("Message received from \(LogText.party(message.peer))\(self.inBackground ? " (background)" : "")")
            let viewing = !self.inBackground && self.activeChatPeer == message.peer
            if viewing {
                self.markRead(message.peer)
            } else if self.inBackground {
                // App is in the background: send a local notification (tapping it opens the app; messages are under More → Extensions → Messages)
                let content = UNMutableNotificationContent()
                content.title = self.displayName(for: message.peer).map { tr("\($0)（\(message.peer)）", "\($0) (\(message.peer))") } ?? tr("分機 \(message.peer)", "Ext. \(message.peer)")
                content.body = message.text
                content.sound = .default
                content.threadIdentifier = "redez.msg.\(message.peer)"
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: "redez.msg.\(message.id)", content: content, trigger: nil))
            }
            self.updateAppBadge()
        }
    }

    nonisolated func engine(_ engine: SIPEngine, messageID: UUID, deliveredWithError error: String?) {
        Task { @MainActor in
            self.setMessageStatus(messageID, error.map { .failed($0) } ?? .sent)
        }
    }
}
