import SwiftUI
import Intents

@main
struct NuntiusApp: App {
    @StateObject private var phone = PhoneController.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // If the user swipes the app away in the app switcher, remind them to reopen it (otherwise calls won't come in)
        TerminationNotifier.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(phone)
                // Opening nuntius://provision?... from the Camera app or another app also sets up the account
                .onOpenURL { url in
                    if let p = try? ProvisioningPayload.parse(url.absoluteString) { phone.apply(p) }
                }
                // Call back by tapping Nuntius in the iPhone Phone app's Recents or in a contact
                .onContinueUserActivity("INStartCallIntent") { handleCallActivity($0) }
                .onContinueUserActivity("INStartAudioCallIntent") { handleCallActivity($0) }
        }
        // Background standby: keep the SIP registration alive in the background, stop when back in the foreground
        .onChange(of: scenePhase) { old, phase in
            DiagnosticsLog.log("Scene phase: \(Self.label(old)) → \(Self.label(phase))")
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
            DiagnosticsLog.log("⚠️ No number in the system callback request (\(activity.activityType))")
            return
        }
        phone.dialFromSystem(number, source: "Phone app callback")
    }

    /// Extracts the number from an INStartCallIntent / INStartAudioCallIntent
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
        case .active: return "foreground"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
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
        // Rebuild on language change so it takes effect immediately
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
    // Stay on the same tab after a rebuild (language change)
    private static var lastTab = 0
    @State private var tab = MainTabView.lastTab

    var body: some View {
        TabView(selection: Binding(get: { tab }, set: { tab = $0; MainTabView.lastTab = $0 })) {
            DialerView().tabItem { Label(tr("撥號", "Keypad"), systemImage: "circle.grid.3x3.fill") }.tag(0)
            RecentsView().tabItem { Label(tr("通話紀錄", "Recents"), systemImage: "clock") }.tag(1)
            BLFView().tabItem { Label(tr("分機狀態", "Extensions"), systemImage: "square.grid.2x2") }.tag(2)
            // Messages live under More → Extensions → Messages (ConversationListView)
            MoreView().tabItem { Label(tr("更多", "More"), systemImage: "ellipsis.circle") }
                .badge(phone.voicemail.badgeCount + phone.unreadMessageCount)
                .tag(3)
        }
    }
}
