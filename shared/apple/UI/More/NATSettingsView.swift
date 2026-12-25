import SwiftUI

/// 更多 → 帳號 → NAT 穿透：STUN、ICE、rport 與 keep-alive。帳號本身只能用 QR Code 設定。
/// More → Account → NAT Traversal: STUN, ICE, rport and keep-alive. The account itself is set up by QR code only.
struct NATSettingsView: View {
    @EnvironmentObject var phone: PhoneController
    @Environment(\.dismiss) private var dismiss
    @State private var nat = NATSettings.default

    var body: some View {
        Form {
            Section {
                Toggle(tr("使用 STUN", "Use STUN"), isOn: $nat.stunEnabled)
                if nat.stunEnabled {
                    TextField(tr("STUN 伺服器（主機:埠號）", "STUN server (host:port)"), text: $nat.stunServer)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Toggle("ICE", isOn: $nat.iceEnabled)
                Toggle(tr("自動修正 NAT 位址（rport）", "Fix NAT address automatically (rport)"), isOn: $nat.rewriteContact)
                Stepper("Keep-alive" + tr("：", ": ") + (nat.keepAliveSeconds == 0 ? tr("關閉", "Off") : tr("\(nat.keepAliveSeconds) 秒", "\(nat.keepAliveSeconds) sec")),
                        value: $nat.keepAliveSeconds, in: 0...120, step: 5)
            } footer: {
                Text(tr("手機與 PBX 在同一區網時，請關閉 STUN。從外網（行動網路或其他 Wi‑Fi）連回 PBX 時再開啟 STUN。舊版 Asterisk 通常不支援 ICE，建議保持關閉。", "Turn STUN off when your phone and the PBX are on the same LAN; turn it on when connecting from outside (cellular or another Wi‑Fi). Older Asterisk versions usually don’t support ICE, so keep it off."))
            }
        }
        .navigationTitle(tr("NAT 穿透", "NAT Traversal"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(tr("儲存並註冊", "Save & Register")) {
                    phone.updateNATSettings(nat)
                    dismiss()
                }
                .disabled(nat == phone.account?.natSettings)
            }
        }
        .onAppear { if let a = phone.account { nat = a.natSettings } }
    }
}
