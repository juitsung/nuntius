import SwiftUI

struct DialPad: View {
    var onKey: (String) -> Void
    private let keys: [(String, String)] = [
        ("1", " "), ("2", "ABC"), ("3", "DEF"),
        ("4", "GHI"), ("5", "JKL"), ("6", "MNO"),
        ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"),
        ("*", " "), ("0", "+"), ("#", " "),
    ]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 18) {
            ForEach(keys, id: \.0) { key, sub in
                Button { onKey(key) } label: {
                    VStack(spacing: 0) {
                        Text(key).font(.system(size: 34, weight: .regular))
                        Text(sub).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .frame(width: 78, height: 78)
                    .background(Color(.systemGray5), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct DialerView: View {
    @EnvironmentObject var phone: PhoneController
    @State private var number = ""

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Text(phone.account?.displayName ?? "").font(.headline)
                Spacer()
                VoicemailButton()
                registrationMenu
            }
            .padding(.horizontal)

            if !phone.isRegistrationEnabled {
                Label(tr("已停用註冊，無法撥打或接聽電話", "Registration is off; you can’t make or receive calls"), systemImage: "phone.down.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Spacer()
            Text(number.isEmpty ? " " : number)
                .font(.system(size: 40, weight: .light)).lineLimit(1).minimumScaleFactor(0.5)
                .padding(.horizontal)
            Text(phone.displayName(for: number) ?? " ")
                .font(.subheadline).foregroundStyle(.secondary)
                .id(phone.contactsRevision)

            DialPad { number += $0 }.padding(.horizontal, 30)

            HStack {
                // Pick a number from iOS Contacts (no contacts permission needed)
                Button { ContactPicker.shared.present { number = $0 } } label: {
                    Image(systemName: "person.crop.circle").font(.title2).frame(width: 78, height: 78)
                }
                .accessibilityLabel(tr("從聯絡人選擇", "Choose from Contacts"))
                Spacer()
                Button { phone.dial(number) } label: {
                    Image(systemName: "phone.fill").font(.title)
                        .foregroundStyle(.white).frame(width: 78, height: 78)
                        .background(.green, in: Circle())
                }
                .disabled(number.isEmpty || phone.registration != .ok)
                Spacer()
                Button { if !number.isEmpty { number.removeLast() } } label: {
                    Image(systemName: "delete.left").font(.title2).frame(width: 78, height: 78)
                }
                .opacity(number.isEmpty ? 0 : 1)
                .simultaneousGesture(LongPressGesture().onEnded { _ in number = "" })
            }
            .padding(.horizontal, 30)
            Spacer()
        }
        .padding(.vertical)
    }

    /// Registration indicator: when enabled, tap to register again or touch and hold for a menu; when disabled, a tap offers "Turn On Registration"
    @ViewBuilder
    private var registrationMenu: some View {
        if phone.isRegistrationEnabled {
            Menu {
                Button { phone.reRegister() } label: { Label(tr("重新註冊", "Re-register"), systemImage: "arrow.clockwise") }
                Button(role: .destructive) { phone.setRegistrationEnabled(false) } label: {
                    Label(tr("停用註冊", "Turn Off Registration"), systemImage: "pause.circle")
                }
            } label: {
                RegistrationBadge(state: phone.registration)
            } primaryAction: {
                phone.reRegister()
            }
            .buttonStyle(.plain)
        } else {
            Menu {
                Button { phone.setRegistrationEnabled(true) } label: {
                    Label(tr("啟用註冊", "Turn On Registration"), systemImage: "play.circle")
                }
            } label: {
                RegistrationBadge(state: phone.registration)
            }
            .buttonStyle(.plain)
        }
    }
}
