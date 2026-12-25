import SwiftUI

struct MoreView: View {
    /// 例如「0.1.0 (1)」
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    @EnvironmentObject var phone: PhoneController
    @State private var showScanner = false
    @State private var confirmSignOut = false
    @AppStorage(BackgroundKeepAlive.settingKey) private var backgroundStandby = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if phone.account != nil {
                        Toggle(tr("註冊此分機", "Register this extension"), isOn: Binding(
                            get: { phone.isRegistrationEnabled },
                            set: { phone.setRegistrationEnabled($0) }))
                    }
                    if let a = phone.account {
                        LabeledContent(tr("分機", "Extension"), value: a.username)
                        LabeledContent("PBX", value: "\(a.domain):\(a.port)")
                        LabeledContent(tr("協定", "Transport"), value: a.transport.rawValue.uppercased())
                        LabeledContent("STUN", value: a.natSettings.effectiveSTUNServer ?? tr("關閉", "Off"))
                    }
                    LabeledContent(tr("狀態", "Status")) { RegistrationBadge(state: phone.registration) }
                    Button(tr("重新註冊", "Re-register")) { phone.reRegister() }
                        .disabled(!phone.isRegistrationEnabled)
                    if phone.account != nil {
                        NavigationLink(tr("NAT 穿透", "NAT Traversal")) { NATSettingsView() }
                    }
                    Button(tr("重新掃描 QR Code", "Rescan QR Code")) { showScanner = true }
                } header: { Text(tr("帳號", "Account")) } footer: {
                    if !phone.isRegistrationEnabled {
                        Text(tr("已停用註冊：帳號設定仍保留，但不會向 PBX 註冊，無法撥打電話也收不到來電。開啟「註冊此分機」即可恢復。", "Registration is off: your account settings are kept, but the app won’t register with the PBX, so you can’t make or receive calls. Turn on “Register this extension” to resume."))
                    }
                }

                Section {
                    Picker(tr("自動更新", "Auto-refresh"), selection: Binding(
                        get: { phone.blfRefreshInterval },
                        set: { phone.setBLFRefreshInterval($0) })) {
                        ForEach(BLFRefreshInterval.allCases) { Text($0.label).tag($0) }
                    }
                    NavigationLink { PickupSettingsView() } label: {
                        LabeledContent(tr("代接設定", "Pickup Settings")) {
                            Text((phone.account?.pickupSettings.directedPrefix ?? "**") + tr("分機", "ext") + " / " + (phone.account?.pickupSettings.groupCode ?? "*8"))
                        }
                    }
                } header: { Text(tr("分機狀態（BLF）", "Extension Status (BLF)")) } footer: {
                    Text(tr("自動更新：已註冊時定期重新訂閱，讓 PBX 回報各分機目前狀態，並修復中斷的訂閱（App 在背景時需開啟「背景待機接聽來電」）。間隔越短越即時，但會增加耗電與 PBX 負載。在「分機狀態」分頁可下拉或按更新鈕立即更新；長按分機可代接其響鈴中的電話。此功能需 PBX 啟用訂閱(BLF)功能。", "Auto-refresh: while registered, the app re-subscribes periodically so the PBX reports each extension’s status and broken subscriptions are repaired (in the background this needs “Stay available in background”). Shorter intervals are more up to date but use more battery and PBX load. In the Extensions tab, pull down or tap the refresh button to update now; long-press an extension to pick up its ringing call. Requires subscriptions (BLF) enabled on the PBX."))
                }

                Section {
                    NavigationLink { VoicemailView() } label: {
                        LabeledContent {
                            Text(phone.voicemail.voicemailRowText)
                        } label: {
                            Label(tr("語音信箱", "Voicemail"), systemImage: "recordingtape")
                        }
                    }
                } header: { Text(tr("語音信箱", "Voicemail")) }

                NativeIntegrationSection()

                // 語言（切換後立即生效）/ Language, takes effect immediately
                LanguageSection()

                Section {
                    Toggle(tr("背景待機接聽來電", "Stay available in background"), isOn: $backgroundStandby)
                } header: { Text(tr("來電", "Incoming Calls")) } footer: {
                    Text(tr("開啟後，App 切到背景仍會保持註冊，有來電時會跳出來電畫面。會增加耗電；若從多工畫面把 App 滑掉，就收不到來電。", "When on, the app stays registered in the background and shows the call screen for incoming calls. Uses more battery; if you swipe the app away in the app switcher, you won’t receive calls."))
                }

                Section {
                    NavigationLink { DiagnosticsView() } label: {
                        Label(tr("診斷記錄", "Diagnostics Log"), systemImage: "list.bullet.rectangle")
                    }
                } header: { Text(tr("疑難排解", "Troubleshooting")) } footer: {
                    Text(tr("記錄背景待機、註冊與網路狀態。收不到來電時，請在這裡按「分享」把記錄傳給技術人員。", "Records background standby, registration and network status. If calls aren’t coming in, tap “Share” here to send the log to support."))
                }

                Section {
                    NavigationLink { ConversationListView() } label: {
                        HStack {
                            Label(tr("訊息", "Messages"), systemImage: "message")
                            Spacer()
                            if phone.unreadMessageCount > 0 {
                                Text(phone.unreadMessageCount > 99 ? "99+" : "\(phone.unreadMessageCount)")
                                    .font(.caption2.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.green))
                                    .accessibilityLabel(tr("\(phone.unreadMessageCount) 則未讀", "\(phone.unreadMessageCount) unread"))
                            }
                        }
                    }
                } header: { Text(tr("擴充功能", "Extensions")) } footer: {
                    Text(tr("分機之間互傳文字訊息（SIP MESSAGE）。", "Send text messages between extensions (SIP MESSAGE)."))
                }

                Section(tr("關於", "About")) {
                    LabeledContent(tr("版本", "Version"), value: Self.appVersion)
                    NavigationLink { OpenSourceLicenseView() } label: {
                        Text(tr("開源授權", "Open Source Licenses"))
                    }
                }

                Section {
                    Button(tr("登出並刪除帳號", "Sign Out and Delete Account"), role: .destructive) { confirmSignOut = true }
                }
            }
            .navigationTitle(tr("更多", "More"))
            .sheet(isPresented: $showScanner) {
                QRScannerSheet { code in
                    showScanner = false
                    do { phone.apply(try ProvisioningPayload.parse(code)) }
                    catch { phone.lastError = error.localizedDescription }
                }
            }
            .confirmationDialog(tr("確定要登出？", "Sign out?"), isPresented: $confirmSignOut) {
                Button(tr("登出", "Sign Out"), role: .destructive) { phone.signOut() }
            }
        }
    }
}

/// 更多 → iPhone 原生整合
struct NativeIntegrationSection: View {
    @EnvironmentObject var phone: PhoneController

    private func binding(_ keyPath: WritableKeyPath<NativeIntegrationSettings, Bool>) -> Binding<Bool> {
        Binding(get: { phone.nativeSettings[keyPath: keyPath] },
                set: { var s = phone.nativeSettings; s[keyPath: keyPath] = $0; phone.updateNativeSettings(s) })
    }

    var body: some View {
        Section {
            Toggle(tr("使用 iPhone 原生通話畫面", "Use the native iPhone call screen"), isOn: binding(\.callKitEnabled))
            Toggle(tr("顯示在 iPhone 通話記錄", "Show in iPhone Recents"), isOn: binding(\.showInRecents))
                .disabled(!phone.nativeSettings.callKitEnabled)
            Toggle(tr("來電顯示聯絡人名稱", "Show contact names for callers"), isOn: binding(\.contactNames))
            if phone.nativeSettings.contactNames && !phone.contactsAuthorized {
                Button(tr("允許存取聯絡人…", "Allow Contacts Access…")) { phone.requestContactsAccess() }
                .font(.footnote)
            }
        } header: { Text(tr("iPhone 原生整合", "iPhone Integration")) } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if phone.hasPendingNativeChange {
                    Text(tr("通話中：通話畫面設定將在通話結束後套用。", "In a call: the call screen setting will apply after the call ends.")).foregroundStyle(.orange)
                }
                if phone.nativeSettings.callKitEnabled {
                    Text(tr("來電會以 iPhone 原生畫面顯示（含鎖定畫面），可從電話 App 的「最近通話」點一下回撥。", "Incoming calls use the native iPhone screen (including the Lock Screen), and you can call back from Recents in the Phone app."))
                } else {
                    Text(tr("已改用 App 內通話畫面：App 在背景或鎖定畫面時，來電只會以通知顯示，點通知回到 App 接聽。", "Using the in-app call screen: when the app is in the background or the phone is locked, incoming calls appear only as notifications. Tap the notification to answer in the app."))
                }
                Text(tr("聯絡人名稱也會使用 BLF 分機的自訂名稱。", "Contact names also use custom BLF extension names."))
            }
        }
    }
}
