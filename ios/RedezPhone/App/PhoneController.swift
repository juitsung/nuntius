import Foundation
import SwiftUI
import AVFoundation
import Network
import UIKit
import UserNotifications

/// App 的中央狀態：帳號、註冊狀態、目前通話、訊息。UI 只跟這個物件互動。
@MainActor
final class PhoneController: ObservableObject {
    @Published private(set) var account: SIPAccount?
    @Published private(set) var registration: RegistrationState = .none
    @Published private(set) var activeCall: CallInfo?
    @Published private(set) var recents: [CallInfo] = []
    /// 訊息（SIP MESSAGE），保存在手機上（MessageStore）
    @Published private(set) var messages: [SIPTextMessage] = [] {
        didSet { messageStore.saveMessages(messages) }
    }
    /// 每個對話最後一次閱讀的時間（計算未讀數）
    @Published private(set) var messagesLastRead: [String: Date] = [:] {
        didSet { messageStore.saveLastRead(messagesLastRead) }
    }
    @Published var lastError: String?
    /// 分機狀態（BLF）：分機號碼 → 燈號；沒有資料代表「未知」
    @Published private(set) var blfStates: [String: BLFState] = [:]
    /// 分機狀態最後一次收到 PBX 回報（NOTIFY）的時間；尚未收到為 nil
    @Published private(set) var blfLastUpdated: Date?
    /// 分機狀態自動更新間隔（更多 → 分機狀態（BLF））
    @Published private(set) var blfRefreshInterval: BLFRefreshInterval
    /// 「註冊此分機」開關：關閉時保留帳號，但不向 PBX 註冊（不能撥打、也收不到來電）
    @Published private(set) var isRegistrationEnabled: Bool
    /// iPhone 原生整合開關（更多 → iPhone 原生整合）
    @Published private(set) var nativeSettings: NativeIntegrationSettings
    /// 聯絡人快取更新時遞增，讓顯示名稱的畫面重新整理
    @Published private(set) var contactsRevision = 0
    /// 原生通話畫面設定的變更若在通話中，延到通話結束後才套用
    @Published private(set) var hasPendingNativeChange = false
    /// 語音信箱：PBX 回報的留言數（MWI）
    @Published private(set) var voicemail: VoicemailStatus = .unknown

    /// App 唯一的實例
    static let shared = PhoneController()

    private let engine: SIPEngine
    private let store: AccountStore
    private let settingsDefaults: UserDefaults
    /// 使用 CallKit 時才有；關閉「使用 iPhone 原生通話畫面」時為 nil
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
            DiagnosticsLog.log("❌ SIP 引擎啟動失敗：\(error.localizedDescription)")
        }
        applyCallKitSetting()
        contacts.onChange = { [weak self] in self?.contactsRevision += 1 }
        if nativeSettings.contactNames { contacts.reload() }
        observeAudioRoute()
        startStandbyMonitoring()
        scheduleBLFRefreshTimer()
        if let (acc, pwd) = store.load() {
            account = acc
            if !isRegistrationEnabled { DiagnosticsLog.log("啟動：「註冊此分機」已關閉，不註冊") }
            connect(acc, password: pwd)
        }
    }

    // MARK: 待機穩定性
    private let pathMonitor = NWPathMonitor()
    private var lastPathSignature: String?
    private var heartbeat: Timer?

    /// 監看網路變化，並每 60 秒檢查一次註冊與背景待機狀態。
    /// （App 在背景靠無聲音訊保持執行，所以 Timer 仍會觸發）
    private func startStandbyMonitoring() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            // 加上預設閘道：同一個介面換了 Wi‑Fi 網路（介面名稱不變）也能偵測到
            let signature = path.status == .satisfied
                ? path.availableInterfaces.map(\.name).joined(separator: ",")
                    + "|" + path.gateways.map { "\($0)" }.joined(separator: ",")
                : "offline"
            Task { @MainActor in self?.networkPathChanged(signature, satisfied: path.status == .satisfied) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "RedezPhone.path"))

        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.standbyCheck() }
        }
        RunLoop.main.add(timer, forMode: .common)   // 捲動畫面時也照常觸發
        heartbeat = timer
    }

    private func networkPathChanged(_ signature: String, satisfied: Bool) {
        defer { lastPathSignature = signature }
        if signature != lastPathSignature {
            DiagnosticsLog.log("網路路徑：\(satisfied ? "可用" : "離線") [\(signature)]（先前 [\(lastPathSignature ?? "無")]）")
        }
        guard let last = lastPathSignature, last != signature, satisfied, account != nil,
              isRegistrationEnabled else { return }
        // Wi‑Fi 重新連線或 IP 改變：舊的 SIP 連線已失效，立即重建並重新註冊
        DiagnosticsLog.log("網路已變更，重建 SIP 連線並重新註冊")
        engine.networkChanged()
    }

    private func standbyCheck() {
        guard account != nil, activeCall == nil, isRegistrationEnabled else { return }
        if inBackground {
            // 背景心跳寫入診斷記錄：若記錄中心跳中斷，代表 App 當時被 iOS 暫停或終止
            let remaining = UIApplication.shared.backgroundTimeRemaining
            let remainText = remaining > 100_000 ? "不限（音訊保活中）" : "\(Int(remaining)) 秒"
            let reg = registration.label, pjOK = engine.isRegistered
            keepAlive.ensureRunning { status in
                DiagnosticsLog.log("背景心跳：註冊=\(reg) 引擎註冊=\(pjOK) 保活=\(status) 背景剩餘時間=\(remainText)")
            }
        }
        switch registration {
        case .ok:
            if !engine.isRegistered {
                DiagnosticsLog.log("心跳發現引擎已不在註冊狀態，重新送出 REGISTER")
                engine.refreshRegistration()
            }
        case .progress:
            break
        default:
            DiagnosticsLog.log("心跳：註冊狀態為「\(registration.label)」，重新註冊")
            reRegister()   // 失敗或已登出：重新註冊
        }
    }

    // MARK: 背景待機
    private let keepAlive = BackgroundKeepAlive.shared
    private var inBackground = false

    /// App 進入背景：沒有通話時啟動背景待機，維持 SIP 註冊以接聽來電
    func enterBackground() {
        inBackground = true
        // 不用 CallKit 且來電響鈴中被切到背景：改用通知提醒，並保持背景執行
        if callKit == nil, let c = activeCall, c.state == .incoming {
            appAudio.stopRinging()
            let name = displayName(for: c.remote)
            appAudio.postIncomingNotification(caller: name.map { "\($0)（\(c.remote)）" } ?? c.remote)
            keepAlive.start()
            return
        }
        // 已停用註冊：不需要背景待機（不播放無聲音訊、不重新註冊）
        guard activeCall == nil, account != nil, isRegistrationEnabled else { return }
        // 申請短暫的背景執行時間，確保在 iOS 暫停 App 之前，無聲音訊已真正開始播放
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "RedezKeepAliveStart") {
            DiagnosticsLog.log("⚠️ 啟動保活的背景任務逾時")
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        keepAlive.start { [weak self] ok in
            Task { @MainActor in
                if !ok, self?.inBackground == true {
                    DiagnosticsLog.log("⚠️ 背景保活未啟動，App 可能在數秒後被 iOS 暫停，屆時將收不到來電")
                }
                // 註冊狀態若不是已註冊，趁還在執行時重新註冊
                if let self, self.inBackground, self.registration != .ok, self.registration != .progress {
                    self.reRegister()
                }
                if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid }
            }
        }
    }

    /// App 回到前景：停止背景待機；若註冊已失效則重新註冊
    func enterForeground() {
        inBackground = false
        keepAlive.stop(reason: "回到前景")
        guard account != nil, isRegistrationEnabled else { return }
        if registration == .ok {
            engine.refreshRegistration()
            refreshBLF(trigger: .foreground)   // 背景期間的燈號可能已過時
        }
        else if registration != .progress { reRegister() }
    }

    // MARK: 帳號
    func apply(_ payload: ProvisioningPayload) {
        var acc = payload.makeAccount()
        // QR Code 沒帶 BLF／代接欄位時，保留使用者原本在手機上設定的值
        if payload.blf == nil, let old = account?.blf { acc.blf = old }
        if acc.pickup == nil, let old = account?.pickup { acc.pickup = old }
        if acc.voicemail == nil, let old = account?.voicemail { acc.voicemail = old }
        save(acc, password: payload.pass)
    }

    func save(_ acc: SIPAccount, password: String) {
        // 換了分機或 PBX：舊的留言數不再適用
        if let old = account, old.username != acc.username || old.domain != acc.domain { resetVoicemail() }
        store.save(acc, password: password)
        account = acc
        connect(acc, password: password)
    }

    /// 修改 NAT 穿透設定：儲存後重新註冊才會套用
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
        store.clear()   // 也會把註冊開關重設為開啟
        account = nil
        isRegistrationEnabled = true
        registration = .none
        resetBLFStates()
        resetVoicemail()
    }

    /// 切換「註冊此分機」。關閉＝取消註冊（帳號保留）；開啟＝用已儲存的帳號重新註冊。
    func setRegistrationEnabled(_ enabled: Bool) {
        guard enabled != isRegistrationEnabled else { return }
        if !enabled, activeCall != nil {
            lastError = tr("通話中無法停用註冊，請先結束通話", "Can’t turn off registration during a call. End the call first.")
            return
        }
        isRegistrationEnabled = enabled
        store.isRegistrationEnabled = enabled
        DiagnosticsLog.log("使用者\(enabled ? "開啟" : "關閉")「註冊此分機」\(inBackground ? "（背景）" : "")")
        if enabled {
            reRegister()   // 註冊成功後 BLF 會自動重新訂閱
            if inBackground, activeCall == nil, account != nil { keepAlive.start() }
        } else {
            // engine.unregister 會先取消 BLF 訂閱，再送出 expires=0 的 REGISTER
            engine.unregister()
            registration = .disabled
            resetBLFStates()
            resetVoicemail()
            keepAlive.stop(reason: "停用註冊")
        }
    }

    private func connect(_ acc: SIPAccount, password: String) {
        // 已停用註冊：只保存設定，不送 REGISTER（儲存帳號、掃描 QR Code 都不會自動開啟）
        guard isRegistrationEnabled else {
            resetBLFStates()
            resetVoicemail()
            registration = .disabled
            return
        }
        AVAudioApplication.requestRecordPermission { _ in }
        // 換帳號／重新註冊：舊訂閱會被取消，燈號先回到未知，等新的 NOTIFY
        resetBLFStates()
        engine.setBLF(acc.blfEntries.map(\.number))
        do { try engine.register(account: acc, password: password) }
        catch { registration = .failed(error.localizedDescription) }
    }

    // MARK: 語音信箱（MWI）
    var voicemailSettings: VoicemailSettings { account?.voicemailSettings ?? .default }
    private var lastVoicemailNewCount: Int?

    /// 撥打語音信箱（例如 *97）
    func callVoicemail() {
        let n = voicemailSettings.trimmedNumber
        guard !n.isEmpty else { lastError = tr("尚未設定語音信箱號碼，請到「更多 → 語音信箱」設定。", "No voicemail number is set. Set it in More → Voicemail."); return }
        DiagnosticsLog.log("撥打語音信箱：\(n)")
        dial(n)
    }

    /// 立即向 PBX 查詢留言數
    func checkVoicemail() {
        guard isRegistrationEnabled else { lastError = Self.registrationDisabledMessage; return }
        guard registration == .ok else { lastError = tr("尚未完成註冊，無法查詢語音信箱", "Not registered yet; can’t check voicemail"); return }
        if engine.checkVoicemail() {
            DiagnosticsLog.log("語音信箱：手動查詢")
            if voicemail.summary == nil { voicemail = .checking }
        } else {
            lastError = tr("目前無法查詢語音信箱，請稍後再試", "Can’t check voicemail right now. Please try again later.")
        }
    }

    /// 修改語音信箱號碼：只存設定，不重新註冊
    func updateVoicemailSettings(_ settings: VoicemailSettings) {
        guard var acc = account else { return }
        var s = settings
        s.number = s.trimmedNumber
        guard s != acc.voicemailSettings else { return }
        acc.voicemailSettings = s
        account = acc
        store.update(acc)
        DiagnosticsLog.log("語音信箱號碼：\(s.number)")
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
            // 已有摘要（例如 PBX 主動送的 NOTIFY）時保留，只記錄
            if voicemail.summary == nil {
                let text = VoicemailEvent.explain(reason)
                if voicemail != .unavailable(text) { DiagnosticsLog.log("語音信箱：\(text)") }
                voicemail = .unavailable(text)
            } else {
                DiagnosticsLog.log("語音信箱訂閱終止（保留最後留言數）：\(reason)")
            }
        case .summary(let summary, let solicited):
            let newCount = summary.effectiveNewCount
            if voicemail.summary != summary {
                DiagnosticsLog.log("語音信箱：新留言 \(summary.newCount.map(String.init) ?? "?")、"
                                   + "舊留言 \(summary.oldCount.map(String.init) ?? "?")"
                                   + "（\(solicited ? "查詢回應" : "PBX 主動通知")）")
            }
            voicemail = .summary(summary, updated: now)
            // 新留言增加（第一次收到摘要不提醒，避免每次開 App 都跳通知）
            if let last = lastVoicemailNewCount, newCount > last {
                VoicemailNotifier.shared.notifyNewMessages(newCount: newCount, urgent: summary.urgentNew)
            } else if newCount == 0 {
                VoicemailNotifier.shared.clearNotification()
            }
            lastVoicemailNewCount = newCount
            updateAppBadge()
        }
    }

    // MARK: 分機狀態（BLF）與代接
    var blfEntries: [BLFEntry] { account?.blfEntries ?? [] }

    func blfState(for number: String) -> BLFState { blfStates[number] ?? .unknown }

    /// 修改 BLF 清單：只存設定並增刪訂閱，不重新註冊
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

    // MARK: 分機狀態定期更新
    private var blfRefreshTimer: Timer?
    private var lastBLFRefreshAt: Date?
    /// 上一次記錄到診斷記錄的更新問題（相同問題不重複記錄）
    private var lastBLFProblem: String?

    /// 目前自動更新計時器的間隔（測試用；關閉時為 nil）
    var blfRefreshTimerInterval: TimeInterval? { blfRefreshTimer?.timeInterval }

    func setBLFRefreshInterval(_ interval: BLFRefreshInterval) {
        guard interval != blfRefreshInterval else { return }
        DiagnosticsLog.log("分機狀態自動更新：\(blfRefreshInterval.label) → \(interval.label)")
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
        timer.tolerance = seconds * 0.1   // 讓 iOS 合併喚醒，省電
        RunLoop.main.add(timer, forMode: .common)
        blfRefreshTimer = timer
    }

    /// 自動更新計時器觸發
    func blfRefreshTick() {
        guard blfRefreshInterval != .off else { return }
        refreshBLF(trigger: .timer)
    }

    /// 更新分機狀態：重新送出 SUBSCRIBE，PBX 回 NOTIFY 後燈號與「最後更新」時間會更新。
    /// 只在已註冊、註冊開關開啟、前景或背景待機中進行；距上次不到 3 秒時略過（避免重疊）。
    @discardableResult
    func refreshBLF(trigger: BLFRefreshTrigger, now: Date = Date()) -> Bool {
        guard BLFRefreshPolicy.canRefresh(registration: registration, registrationEnabled: isRegistrationEnabled,
                                          hasEntries: !blfEntries.isEmpty, inBackground: inBackground,
                                          backgroundStandby: keepAlive.isEnabled,
                                          lastRefresh: lastBLFRefreshAt, now: now) else { return false }
        lastBLFRefreshAt = now
        let report = engine.refreshBLF()
        // 只記錄問題（重建／失敗），而且相同問題只記一次，避免每 15 秒灌爆診斷記錄
        let problem = report.problemSignature
        if problem != lastBLFProblem {
            if let problem { DiagnosticsLog.log("分機狀態更新（\(trigger.rawValue)）：\(problem)") }
            else if lastBLFProblem != nil { DiagnosticsLog.log("分機狀態更新：已恢復正常") }
            lastBLFProblem = problem
        }
        return true
    }

    /// 下拉更新／更新按鈕：送出更新並等 PBX 回 NOTIFY（最多約 2 秒）
    func refreshBLFAndWait() async {
        let started = Date()
        refreshBLF(trigger: .manual)
        guard registration == .ok, !blfEntries.isEmpty else { return }
        for _ in 0..<20 {
            if let t = blfLastUpdated, t >= started.addingTimeInterval(-0.5) { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// 收到 NOTIFY：更新「最後更新」時間（1 秒內只更新一次，減少畫面重繪）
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

    /// 指定代接：撥「代接前綴＋分機號」（預設 **196）
    func pickup(_ number: String) {
        guard let code = account?.pickupSettings.directedPickupNumber(for: number) else {
            lastError = tr("尚未設定指定代接前綴（更多 → 代接設定）", "No directed pickup prefix is set (More → Pickup Settings)")
            return
        }
        DiagnosticsLog.log("代接：撥 \(code)")
        dial(code)
    }

    /// 群組代接：撥 features.conf 的 pickupexten（預設 *8）
    func groupPickup() {
        let code = account?.pickupSettings.groupCode.trimmingCharacters(in: .whitespaces) ?? ""
        guard !code.isEmpty else {
            lastError = tr("尚未設定群組代接代碼（更多 → 代接設定）", "No group pickup code is set (More → Pickup Settings)")
            return
        }
        dial(code)
    }

    // MARK: 通話
    /// 停用註冊時，撥號／訊息顯示的提示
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
                appAudio.activate()   // 不用 CallKit：App 自己啟用通話音訊
            }
        } catch { lastError = error.localizedDescription }
    }

    // MARK: 從系統撥號（電話 App 的最近通話／聯絡人）
    private var pendingDial: String?

    /// 系統要求撥號：App 可能剛被喚醒、還在註冊中，等註冊成功再撥（最多 20 秒）
    func dialFromSystem(_ number: String, source: String) {
        let n = number.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        DiagnosticsLog.log("\(source) 要求撥號：\(n)")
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
        // 透過 CallKit 保留：原生通話畫面的「保留」按鈕會同步亮起
        if let callKit { callKit.setHeld(id: c.id, hold) } else { try? engine.setHeld(hold, call: c.id) }
    }
    func toggleSpeaker() {
        guard var c = activeCall else { return }
        c.isSpeaker.toggle()
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(c.isSpeaker ? .speaker : .none)
        activeCall = c
    }

    /// 音訊路由改變（原生通話畫面切換擴音、接上藍牙耳機）：同步 App 內的擴音按鈕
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

    // MARK: iPhone 原生整合
    /// 顯示名稱：先找 BLF 的自訂名稱，再找 iOS 聯絡人（需開啟「來電顯示聯絡人名稱」）
    func displayName(for number: String) -> String? {
        if let label = blfEntries.first(where: { $0.number == number })?.label?
            .trimmingCharacters(in: .whitespaces), !label.isEmpty { return label }
        guard nativeSettings.contactNames else { return nil }
        return contacts.name(for: number)
    }

    var contactsAuthorized: Bool { ContactDirectory.isAuthorized }

    /// 尚未詢問過就跳出權限視窗；已拒絕則開啟「設定」App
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
        DiagnosticsLog.log("原生整合設定：\(new.changes(from: old).joined(separator: "、"))")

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
                DiagnosticsLog.log("通話中：原生通話畫面設定將於通話結束後套用")
            } else {
                applyCallKitSetting()
            }
        }
    }

    /// 依設定建立／重建／停用 CallKit（只在沒有通話時呼叫）
    private func applyCallKitSetting() {
        hasPendingNativeChange = false
        callKit?.invalidate()
        callKit = nil
        if nativeSettings.callKitEnabled {
            callKit = CallKitManager(engine: engine, includesCallsInRecents: nativeSettings.effectiveShowInRecents)
        }
        DiagnosticsLog.log("通話介面：\(callKit == nil ? "App 內通話畫面（不使用 CallKit）" : "iPhone 原生通話畫面（CallKit）")"
                           + "，通話記錄=\(nativeSettings.effectiveShowInRecents ? "顯示" : "不顯示")")
    }

    /// 給測試確認目前是否使用 CallKit
    var isUsingCallKit: Bool { callKit != nil }
    func sendDTMF(_ d: Character) { if let c = activeCall { engine.sendDTMF(d, call: c.id) } }

    // MARK: 訊息（SIP MESSAGE）
    /// 目前開著的聊天室（對方分機）；開著時收到的訊息直接算已讀、不跳通知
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

    /// 重新傳送未送達的訊息（移到對話最後）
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

    /// App 圖示徽章：新語音留言 + 未讀訊息
    func updateAppBadge() {
        VoicemailNotifier.shared.setBadge(voicemail.badgeCount + unreadMessageCount)
    }
}

extension PhoneController: SIPEngineDelegate {
    nonisolated func engine(_ engine: SIPEngine, registrationChanged state: RegistrationState) {
        Task { @MainActor in
            // 已停用註冊：忽略引擎遲到的回報（例如取消註冊後的「已登出」），維持「已停用」
            guard self.isRegistrationEnabled else {
                if self.registration != .disabled { self.registration = .disabled }
                return
            }
            if self.registration != state {
                DiagnosticsLog.log("註冊狀態：\(self.registration.label) → \(state.label)\(self.inBackground ? "（背景）" : "")")
            }
            self.registration = state
            if state == .ok {
                self.firePendingDialIfReady()
                // 註冊成功後 pjsua 會自動送出語音信箱 SUBSCRIBE
                if case .unknown = self.voicemail { self.voicemail = .checking }
            }
            switch state {
            case .cleared, .none:
                if self.voicemail != .unknown { self.resetVoicemail() }
                // 已登出：訂閱已取消，燈號回到未知
                //（註冊暫時失敗時保留最後燈號；pjsua 的訂閱會自行更新或重試）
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
                DiagnosticsLog.log("來電：\(c.remote)\(inBackground ? "（背景）" : "")\(callKit == nil ? "（App 內畫面）" : "")")
                activeCall = c
                let name = displayName(for: c.remote)
                if callKit != nil {
                    // 先停掉背景無聲音訊，把音訊交給 CallKit，再跳出原生來電畫面
                    keepAlive.stop(reason: "來電") { [weak self] in
                        Task { @MainActor in self?.callKit?.reportIncoming(id: c.id, from: c.remote, name: name) }
                    }
                } else if inBackground {
                    // 不用 CallKit：背景時保活繼續（否則 App 會被暫停），改送本機通知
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
                DiagnosticsLog.log("通話結束：\(c.remote)\(reason.map { "（\($0)）" } ?? "")")
                callKit?.reportEnded(id: c.id, failed: reason != nil)
                appAudio.stopRinging()
                appAudio.removeIncomingNotification()
                appAudio.deactivate()
                recents.insert(c, at: 0)
                activeCall = nil
                if let reason { lastError = tr("通話結束：\(reason)", "Call ended: \(reason)") }
                if hasPendingNativeChange { applyCallKitSetting() }
                // 仍在背景：等 CallKit 釋放音訊後，恢復背景待機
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
            DiagnosticsLog.log("收到訊息：來自 \(message.peer)\(self.inBackground ? "（背景）" : "")")
            let viewing = !self.inBackground && self.activeChatPeer == message.peer
            if viewing {
                self.markRead(message.peer)
            } else if self.inBackground {
                // App 在背景：送本機通知（點通知回到 App，到「更多 → 擴充功能 → 訊息」查看）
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
