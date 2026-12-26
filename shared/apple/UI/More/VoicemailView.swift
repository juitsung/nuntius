import SwiftUI

/// Voicemail: message counts reported by the PBX, calling the mailbox, and the mailbox number setting.
struct VoicemailView: View {
    @EnvironmentObject var phone: PhoneController
    @State private var number = ""
    @FocusState private var editingNumber: Bool

    private static var badgeLocation: String { tr(" App 圖示", " app icon") }

    var body: some View {
        List {
            Section {
                statusContent
                Button { phone.callVoicemail() } label: {
                    Label(tr("撥打語音信箱（\(phone.voicemailSettings.trimmedNumber)）", "Call Voicemail (\(phone.voicemailSettings.trimmedNumber))"), systemImage: "phone.arrow.up.right")
                }
                .disabled(phone.registration != .ok || phone.voicemailSettings.trimmedNumber.isEmpty)
                Button { phone.checkVoicemail() } label: {
                    Label(tr("立即檢查 PBX 留言", "Check PBX Messages Now"), systemImage: "arrow.clockwise")
                }
                .disabled(phone.registration != .ok)
            } header: { Text(tr("留言", "Messages")) } footer: {
                Text(tr("留言數由 PBX 主動通知（MWI，message-summary）。註冊成功後會自動查詢，PBX 有新留言時會更新\(Self.badgeLocation)上的數字並跳出通知。", "The PBX reports the message count (MWI, message-summary). It is checked automatically after registration; new messages update the number on the\(Self.badgeLocation) and show a notification."))
            }

            Section {
                HStack {
                    Text(tr("信箱號碼", "Mailbox number"))
                    Spacer()
                    TextField("*97", text: $number)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.phonePad)
                        .focused($editingNumber)
                        .onSubmit(save)
                }
                if let user = phone.voicemail.summary?.accountUser, user != phone.voicemailSettings.trimmedNumber {
                    Button(tr("改用 PBX 回報的號碼：\(user)", "Use the number the PBX reported: \(user)")) {
                        number = user
                        save()
                    }
                    .font(.footnote)
                }
            } header: { Text(tr("設定", "Settings")) } footer: {
                Text(tr("撥打語音信箱時要撥的號碼。若 PBX 的撥號規則不同（例如 8500、*98），請改成貴公司使用的號碼。", "The number dialed to reach voicemail. If your PBX uses a different code (e.g. 8500, *98), enter your company’s number."))
            }
        }
        .navigationTitle(tr("語音信箱", "Voicemail"))
        .onAppear { number = phone.voicemailSettings.number }
        .onChange(of: editingNumber) { _, editing in if !editing { save() } }
        .onDisappear(perform: save)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(tr("完成", "Done")) { editingNumber = false }
            }
        }
    }

    private func save() {
        var s = phone.voicemailSettings
        s.number = number
        phone.updateVoicemailSettings(s)
    }

    @ViewBuilder
    private var statusContent: some View {
        switch phone.voicemail {
        case .unknown:
            Label(phone.registration == .ok ? tr("尚未取得留言狀態", "Message status not received yet") : tr("註冊後才能查詢留言", "Register first to check messages"),
                  systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
        case .checking:
            HStack {
                ProgressView()
                Text(tr("正在向 PBX 查詢留言…", "Checking messages with the PBX…")).foregroundStyle(.secondary)
            }
        case .unavailable(let reason):
            VStack(alignment: .leading, spacing: 4) {
                Label(tr("無法取得留言狀態", "Can’t get message status"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text(reason).font(.footnote).foregroundStyle(.secondary)
                Text(tr("仍可直接撥打語音信箱收聽留言。PBX 設定方式見 shared/docs/REDEZ_LEGACY.md。", "You can still call voicemail to listen to messages. See shared/docs/REDEZ_LEGACY.md for PBX setup."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        case .summary(let s, let updated):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: s.effectiveNewCount > 0 ? "envelope.badge.fill" : "envelope.open")
                        .font(.title)
                        .foregroundStyle(s.effectiveNewCount > 0 ? .red : .secondary)
                    VStack(alignment: .leading) {
                        Text(s.effectiveNewCount > 0
                             ? (s.newCount.map { tr("\($0) 則新留言", "\($0) new messages") } ?? tr("有新留言", "New messages"))
                             : tr("沒有新留言", "No new messages"))
                            .font(.headline)
                        if let old = s.oldCount {
                            Text(tr("已聽過 \(old) 則", "\(old) heard")).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if let u = s.urgentNew, u > 0 {
                    Label(tr("\(u) 則緊急新留言", "\(u) urgent new"), systemImage: "exclamationmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.red)
                }
                Text(tr("最後更新：\(updated.formatted(date: .omitted, time: .standard))", "Last updated: \(updated.formatted(date: .omitted, time: .standard))"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }
}

/// Voicemail button above the dial pad: shows the new message count; tap to call the mailbox
struct VoicemailButton: View {
    @EnvironmentObject var phone: PhoneController

    var body: some View {
        let count = phone.voicemail.badgeCount
        Button { phone.callVoicemail() } label: {
            Image(systemName: "recordingtape")
                .font(.title3)
                .frame(width: 36, height: 30)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text(count > 99 ? "99+" : "\(count)")
                            .font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.red, in: Capsule())
                            .offset(x: 8, y: -6)
                    }
                }
        }
        .disabled(phone.registration != .ok)
        .accessibilityLabel(count > 0 ? tr("語音信箱，\(count) 則新留言", "Voicemail, \(count) new") : tr("語音信箱", "Voicemail"))
    }
}
