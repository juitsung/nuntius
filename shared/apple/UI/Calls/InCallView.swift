import SwiftUI

struct InCallView: View {
    @EnvironmentObject var phone: PhoneController
    @State private var showKeypad = false

    var body: some View {
        let call = phone.activeCall
        VStack(spacing: 24) {
            Spacer().frame(height: 40)
            Image(systemName: "person.crop.circle.fill").font(.system(size: 90)).foregroundStyle(.gray)
            if let c = call, let name = phone.displayName(for: c.remote) {
                Text(name).font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.6)
                Text(c.remote).font(.title3).foregroundStyle(.secondary)
            } else {
                Text(call?.remote ?? "").font(.largeTitle.bold())
            }
            statusText(call)

            Spacer()
            if showKeypad {
                DialPad { k in phone.sendDTMF(Character(k)) }.padding(.horizontal, 30)
            } else {
                HStack(spacing: 28) {
                    control(tr("靜音", "Mute"), "mic.slash.fill", on: call?.isMuted == true) { phone.toggleMute() }
                    control(tr("鍵盤", "Keypad"), "circle.grid.3x3.fill", on: false) { showKeypad = true }
                    control(tr("擴音", "Speaker"), "speaker.wave.3.fill", on: call?.isSpeaker == true) { phone.toggleSpeaker() }
                    control(tr("保留", "Hold"), "pause.fill", on: call?.state == .held) { phone.toggleHold() }
                }
            }
            Spacer()

            HStack(spacing: 60) {
                if call?.state == .incoming {
                    roundButton("phone.fill", .green) { phone.answer() }
                }
                roundButton("phone.down.fill", .red) { phone.hangup() }
            }
            if showKeypad { Button(tr("隱藏鍵盤", "Hide Keypad")) { showKeypad = false } }
            Spacer().frame(height: 30)
        }
        .frame(maxWidth: .infinity)
        .background(Color(.systemBackground))
    }

    @ViewBuilder private func statusText(_ call: CallInfo?) -> some View {
        switch call?.state {
        case .connected:
            if let start = call?.startedAt {
                Text(start, style: .timer).font(.title3.monospacedDigit()).foregroundStyle(.secondary)
            }
        case .incoming: Text(tr("來電中…", "Incoming call…")).foregroundStyle(.secondary)
        case .ringing: Text(tr("響鈴中…", "Ringing…")).foregroundStyle(.secondary)
        case .held: Text(tr("保留中", "On hold")).foregroundStyle(.orange)
        default: Text(tr("撥號中…", "Calling…")).foregroundStyle(.secondary)
        }
    }

    private func control(_ title: String, _ icon: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack {
                Image(systemName: icon).font(.title2).frame(width: 64, height: 64)
                    .background(on ? Color.primary : Color(.systemGray5), in: Circle())
                    .foregroundStyle(on ? Color(.systemBackground) : .primary)
                Text(title).font(.caption)
            }
        }
        .buttonStyle(.plain)
    }

    private func roundButton(_ icon: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title).foregroundStyle(.white)
                .frame(width: 78, height: 78).background(color, in: Circle())
        }
    }
}

struct RecentsView: View {
    @EnvironmentObject var phone: PhoneController

    var body: some View {
        NavigationStack {
            List(phone.recents) { c in
                Button { phone.dial(c.remote) } label: {
                    HStack {
                        Image(systemName: "phone.arrow.up.right").foregroundStyle(.secondary)
                        if let name = phone.displayName(for: c.remote) {
                            VStack(alignment: .leading) {
                                Text(name)
                                Text(c.remote).font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text(c.remote)
                        }
                        Spacer()
                        if let s = c.startedAt { Text(s, style: .time).foregroundStyle(.secondary) }
                    }
                }
            }
            .overlay { if phone.recents.isEmpty { ContentUnavailableView(tr("尚無通話紀錄", "No recent calls"), systemImage: "clock") } }
            .navigationTitle(tr("通話紀錄", "Recents"))
        }
    }
}
