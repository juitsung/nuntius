import SwiftUI
import Intents

@main
struct RedezPhoneApp: App {
    @StateObject private var phone = PhoneController.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // App 被從多工畫面滑掉時，提醒使用者重新開啟（否則收不到來電）
        TerminationNotifier.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(phone)
                // 從相機 App 或其他 App 開啟 redez://provision?... 也能直接設定
                .onOpenURL { url in
                    if let p = try? ProvisioningPayload.parse(url.absoluteString) { phone.apply(p) }
                }
                // 從 iPhone 電話 App 的「最近通話」或聯絡人點 Nuntius 回撥
                .onContinueUserActivity("INStartCallIntent") { handleCallActivity($0) }
                .onContinueUserActivity("INStartAudioCallIntent") { handleCallActivity($0) }
        }
        // 背景待機：進入背景時維持 SIP 註冊，回到前景時停止
        .onChange(of: scenePhase) { old, phase in
            DiagnosticsLog.log("畫面狀態：\(Self.label(old)) → \(Self.label(phase))")
            switch phase {
            case .background:
                AppLifecycleDiagnostics.shared.markState("background")
                phone.enterBackground()
            case .active:
                AppLifecycleDiagnostics.shared.markState("foreground")
                phone.enterForeground()
            default: break
            }
        }
    }

    private func handleCallActivity(_ activity: NSUserActivity) {
        guard let number = Self.handle(from: activity) else {
            DiagnosticsLog.log("⚠️ 系統回撥要求中沒有號碼（\(activity.activityType)）")
            return
        }
        phone.dialFromSystem(number, source: "電話 App 回撥")
    }

    /// 從 INStartCallIntent／INStartAudioCallIntent 取出號碼
    static func handle(from activity: NSUserActivity) -> String? {
        let intent = activity.interaction?.intent
        let person: INPerson?
        if let i = intent as? INStartCallIntent { person = i.contacts?.first }
        else if let i = intent as? INStartAudioCallIntent { person = i.contacts?.first }
        else { person = nil }
        let value = person?.personHandle?.value?.trimmingCharacters(in: .whitespaces)
        return (value?.isEmpty == false) ? value : nil
    }

    private static func label(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: return "前景"
        case .inactive: return "非作用中"
        case .background: return "背景"
        @unknown default: return "未知"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var phone: PhoneController
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        Group {
            if phone.account == nil {
                WelcomeView()
            } else {
                MainTabView()
            }
        }
        // 切換語言時重建畫面，立即生效 / Rebuild on language change so it takes effect immediately
        .id(l10n.effectiveLanguage)
        .environment(\.locale, L10n.locale)
        .fullScreenCover(item: Binding(get: { phone.activeCall }, set: { _ in })) { _ in
            InCallView()
        }
        .alert(tr("提示", "Notice"), isPresented: Binding(get: { phone.lastError != nil },
                                            set: { if !$0 { phone.lastError = nil } })) {
            Button(tr("好", "OK")) { phone.lastError = nil }
        } message: { Text(phone.lastError ?? "") }
    }
}

struct MainTabView: View {
    @EnvironmentObject var phone: PhoneController
    // 重建畫面（切換語言）後停在原本的分頁 / Stay on the same tab after a rebuild (language change)
    private static var lastTab = 0
    @State private var tab = MainTabView.lastTab

    var body: some View {
        TabView(selection: Binding(get: { tab }, set: { tab = $0; MainTabView.lastTab = $0 })) {
            DialerView().tabItem { Label(tr("撥號", "Keypad"), systemImage: "circle.grid.3x3.fill") }.tag(0)
            RecentsView().tabItem { Label(tr("通話紀錄", "Recents"), systemImage: "clock") }.tag(1)
            BLFView().tabItem { Label(tr("分機狀態", "Extensions"), systemImage: "square.grid.2x2") }.tag(2)
            // 「訊息」在「更多 → 擴充功能 → 訊息」（ConversationListView）
            MoreView().tabItem { Label(tr("更多", "More"), systemImage: "ellipsis.circle") }
                .badge(phone.voicemail.badgeCount + phone.unreadMessageCount)
                .tag(3)
        }
    }
}
