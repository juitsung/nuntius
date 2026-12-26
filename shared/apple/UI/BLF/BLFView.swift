import SwiftUI

/// Extension status (BLF): lamps show whether other extensions are idle, ringing or on a call.
/// Tap = call the extension; touch and hold = call / pick up / edit / delete.
struct BLFView: View {
    @EnvironmentObject var phone: PhoneController
    @State private var editing: BLFEditTarget?
    @State private var refreshing = false

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        NavigationStack {
            Group {
                if phone.blfEntries.isEmpty {
                    ContentUnavailableView {
                        Label(tr("尚未加入分機", "No extensions added"), systemImage: "square.grid.2x2")
                    } description: {
                        Text(tr("加入常用分機後，可在這裡看到對方是否閒置、響鈴或通話中，並可一鍵撥號或代接。", "Add extensions you call often to see whether they are idle, ringing or busy, and call or pick up with one tap."))
                    } actions: {
                        Button(tr("新增分機", "Add Extension")) { editing = .new }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ScrollView {
                        if phone.registration != .ok {
                            Label(phone.isRegistrationEnabled ? tr("尚未註冊，燈號暫時無法更新", "Not registered; lamps can’t update right now")
                                                              : tr("已停用註冊，燈號不會更新", "Registration is off; lamps won’t update"),
                                  systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                        }
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(phone.blfEntries) { entry in
                                BLFKey(entry: entry, state: phone.blfState(for: entry.number),
                                       onEdit: { editing = .existing(entry) })
                            }
                        }
                        .padding()
                        lastUpdatedLine
                        legend
                    }
                    // Pull to refresh: send SUBSCRIBE again and wait for the PBX's NOTIFY
                    .refreshable { await phone.refreshBLFAndWait() }
                }
            }
            .navigationTitle(tr("分機狀態", "Extensions"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { phone.groupPickup() } label: {
                        Label(tr("群組代接", "Group Pickup"), systemImage: "phone.arrow.down.left")
                    }
                    .disabled(phone.activeCall != nil)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !phone.blfEntries.isEmpty {
                        Button {
                            Task {
                                refreshing = true
                                await phone.refreshBLFAndWait()
                                refreshing = false
                            }
                        } label: { Label(tr("更新分機狀態", "Refresh Extension Status"), systemImage: "arrow.clockwise") }
                        .disabled(refreshing || phone.registration != .ok)
                    }
                    Button { editing = .new } label: { Label(tr("新增分機", "Add Extension"), systemImage: "plus") }
                }
            }
            .sheet(item: $editing) { target in
                BLFEditView(target: target)
            }
            // Refresh right away when the tab opens or the app returns to the foreground
            .onAppear { phone.refreshBLF(trigger: .appear) }
        }
    }

    /// "Last updated HH:mm:ss" and the auto-refresh interval
    private var lastUpdatedLine: some View {
        HStack(spacing: 4) {
            if refreshing { ProgressView().controlSize(.mini) }
            if let t = phone.blfLastUpdated {
                Text(tr("最後更新 \(Self.timeFormatter.string(from: t))", "Last updated \(Self.timeFormatter.string(from: t))"))
            } else {
                Text(tr("尚未收到分機狀態", "No extension status received yet"))
            }
            Text("·")
            Text(phone.blfRefreshInterval == .off ? tr("自動更新已關閉", "Auto-refresh off")
                                                  : tr("每 \(phone.blfRefreshInterval.label)自動更新", "Auto-refresh every \(phone.blfRefreshInterval.label)"))
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .padding(.bottom, 4)
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var legend: some View {
        HStack(spacing: 16) {
            ForEach([BLFState.idle, .ringing(from: nil), .busy, .unknown], id: \.label) { s in
                HStack(spacing: 4) {
                    BLFLamp(state: s, size: 10)
                    Text(s == .unknown ? tr("離線/未知", "Offline/Unknown") : s.label)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.bottom)
    }
}

/// One BLF key
private struct BLFKey: View {
    @EnvironmentObject var phone: PhoneController
    let entry: BLFEntry
    let state: BLFState
    let onEdit: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        Button { phone.dial(entry.number) } label: {
            VStack(spacing: 6) {
                BLFLamp(state: state, size: 18)
                Text(entry.title)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if entry.title != entry.number {
                    Text(entry.number).font(.caption).foregroundStyle(.secondary)
                }
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(state.isRinging ? .red : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 96)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(state.isRinging ? Color.red : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .disabled(phone.activeCall != nil)
        .accessibilityLabel(tr("\(entry.title)，\(state.label)", "\(entry.title), \(state.label)"))
        .accessibilityHint(tr("點兩下撥號，長按顯示更多選項", "Double-tap to call; long-press for more options"))
        .contextMenu {
            Button { phone.dial(entry.number) } label: { Label(tr("撥號", "Call"), systemImage: "phone") }
            Button { phone.pickup(entry.number) } label: {
                Label(state.isRinging ? tr("代接（響鈴中）", "Pick Up (ringing)") : tr("代接", "Pick Up"), systemImage: "phone.arrow.down.left")
            }
            Button(action: onEdit) { Label(tr("編輯", "Edit"), systemImage: "pencil") }
            Button(role: .destructive) { confirmDelete = true } label: { Label(tr("刪除", "Delete"), systemImage: "trash") }
        }
        .confirmationDialog(tr("刪除分機「\(entry.title)」？", "Delete extension “\(entry.title)”?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(tr("刪除", "Delete"), role: .destructive) { phone.removeBLF(entry) }
        }
    }

    private var statusText: String {
        switch state {
        case .ringing(let from?): return tr("響鈴 ← \(from)", "Ringing ← \(from)")
        case .offline(let reason?): return tr("離線（\(reason)）", "Offline (\(reason))")
        default: return state.label
        }
    }
}

/// Lamp: green = idle, blinking red = ringing, red = on a call, gray = offline/unknown
struct BLFLamp: View {
    let state: BLFState
    var size: CGFloat = 16

    var body: some View {
        if state.isRinging {
            PhaseAnimator([1.0, 0.15]) { phase in
                lamp.opacity(phase)
            } animation: { _ in .easeInOut(duration: 0.45) }
        } else {
            lamp
        }
    }

    private var lamp: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .shadow(color: color.opacity(state == .unknown ? 0 : 0.6), radius: size / 4)
    }

    private var color: Color {
        switch state {
        case .idle: return .green
        case .ringing, .busy: return .red
        case .unknown, .offline: return .gray
        }
    }
}

enum BLFEditTarget: Identifiable {
    case new
    case existing(BLFEntry)
    var id: String {
        switch self {
        case .new: return "new"
        case .existing(let e): return e.id.uuidString
        }
    }
}

/// Add / edit a BLF extension
struct BLFEditView: View {
    @EnvironmentObject var phone: PhoneController
    @Environment(\.dismiss) private var dismiss
    let target: BLFEditTarget

    @State private var number = ""
    @State private var label = ""

    private var trimmedNumber: String { number.trimmingCharacters(in: .whitespaces) }
    private var existingID: UUID? {
        if case .existing(let e) = target { return e.id }
        return nil
    }
    private var isDuplicate: Bool {
        phone.blfEntries.contains { $0.number == trimmedNumber && $0.id != existingID }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(tr("分機號碼", "Extension number"), text: $number).keyboardType(.phonePad)
                    TextField(tr("顯示名稱（選填）", "Display name (optional)"), text: $label)
                } footer: {
                    if isDuplicate { Text(tr("此分機已在清單中。", "This extension is already in the list.")).foregroundStyle(.red) }
                    else { Text(tr("此功能需 PBX 啟用訂閱(BLF)功能。", "This feature requires subscriptions (BLF) to be enabled on the PBX.")) }
                }
            }
            .navigationTitle(existingID == nil ? tr("新增分機", "Add Extension") : tr("編輯分機", "Edit Extension"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("取消", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("儲存", "Save")) {
                        let l = label.trimmingCharacters(in: .whitespaces)
                        let entry = BLFEntry(id: existingID ?? UUID(), number: trimmedNumber,
                                             label: l.isEmpty ? nil : l)
                        if existingID == nil { phone.addBLF(entry) } else { phone.replaceBLF(entry) }
                        dismiss()
                    }
                    .disabled(trimmedNumber.isEmpty || isDuplicate)
                }
            }
            .onAppear {
                if case .existing(let e) = target { number = e.number; label = e.label ?? "" }
            }
        }
        .presentationDetents([.medium])
    }
}

/// More → Pickup Settings
struct PickupSettingsView: View {
    @EnvironmentObject var phone: PhoneController
    @State private var settings = PickupSettings.default

    var body: some View {
        Form {
            Section {
                TextField(tr("指定代接前綴", "Directed pickup prefix"), text: $settings.directedPrefix)
                    .keyboardType(.phonePad)
            } header: { Text(tr("指定代接", "Directed Pickup")) } footer: {
                Text(tr("在「分機狀態」長按分機選「代接」時，會撥「前綴＋分機號」，例如 \(settings.directedPrefix)196。舊版 Asterisk（chan_sip）需在 dialplan 設定，例如 exten => _**X.,1,Pickup(${EXTEN:2})。", "When you long-press an extension in Extensions and choose “Pick Up”, the app dials prefix + extension, e.g. \(settings.directedPrefix)196. Older Asterisk (chan_sip) needs a dialplan rule such as exten => _**X.,1,Pickup(${EXTEN:2})."))
            }
            Section {
                TextField(tr("群組代接代碼", "Group pickup code"), text: $settings.groupCode)
                    .keyboardType(.phonePad)
            } header: { Text(tr("群組代接", "Group Pickup")) } footer: {
                Text(tr("代接同一代接群組（pickupgroup）中正在響鈴的電話，對應 features.conf 的 pickupexten，預設 *8。", "Picks up a ringing call in the same pickup group (pickupgroup); matches pickupexten in features.conf, default *8."))
            }
            Section {
                Button(tr("恢復預設值", "Restore Defaults")) { settings = .default }
            }
        }
        .navigationTitle(tr("代接設定", "Pickup Settings"))
        .onAppear { if let a = phone.account { settings = a.pickupSettings } }
        .onChange(of: settings) { _, new in phone.updatePickup(new) }
    }
}
