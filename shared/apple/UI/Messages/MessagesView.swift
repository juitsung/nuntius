import SwiftUI

// 訊息（SIP MESSAGE，RFC 3428）：類似 LINE 的聊天列表與對話畫面。
// 需 PBX 開啟訊息轉送，例如 chan_sip 的 `accept_outofcall_message=yes` 與 message context（見 shared/docs/REDEZ_LEGACY.md）。

/// 聊天配色（淺藍灰背景、綠色自己的泡泡、白色對方的泡泡）
enum ChatStyle {
    static let background = Color(red: 0.78, green: 0.85, blue: 0.92)
    static let outgoing = Color(red: 0.55, green: 0.89, blue: 0.40)
    static let incoming = Color.white
    static let accent = Color(red: 0.02, green: 0.73, blue: 0.33)

    /// 依號碼固定挑一個頭像顏色
    static func avatarColor(_ key: String) -> Color {
        let palette: [Color] = [.blue, .orange, .purple, .teal, .pink, .indigo, .brown, .cyan]
        let sum = key.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return palette[abs(sum) % palette.count]
    }

    /// 列表時間：今天顯示時:分、昨天顯示「昨天」、一週內顯示星期、其他顯示月/日
    static func listTime(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return tr("昨天", "Yesterday") }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day, days < 7 {
            return d.formatted(.dateTime.weekday(.wide).locale(L10n.locale))
        }
        return d.formatted(.dateTime.month(.defaultDigits).day())
    }

    /// 對話中的日期分隔：今天／昨天／11月28日（六）
    static func dayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return tr("今天", "Today") }
        if cal.isDateInYesterday(d) { return tr("昨天", "Yesterday") }
        return d.formatted(.dateTime.month().day().weekday(.abbreviated).locale(L10n.locale))
    }
}

/// 圓形頭像：自訂名稱的第一個字；沒有名稱時顯示號碼（超過三碼為「頭兩碼…最後一碼」）
struct ChatAvatar: View {
    let peer: String
    let name: String?
    var size: CGFloat = 44

    private var initials: String {
        if let name, let first = name.trimmingCharacters(in: .whitespaces).first { return String(first) }
        return Self.numberLabel(peer)
    }

    /// 沒有名稱時顯示號碼：三碼以內顯示完整號碼；超過三碼顯示「頭兩碼…最後一碼」，例如 1234 → 12…4
    static func numberLabel(_ number: String) -> String {
        let n = number.trimmingCharacters(in: .whitespaces)
        guard n.count > 3 else { return n }
        return "\(n.prefix(2))…\(n.suffix(1))"
    }

    var body: some View {
        Circle()
            .fill(ChatStyle.avatarColor(peer).gradient)
            .frame(width: size, height: size)
            .overlay(
                Text(initials)
                    .font(.system(size: size * (initials.count <= 1 ? 0.42 : initials.count == 2 ? 0.36 : 0.28),
                                  weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, size * 0.08)
                    .foregroundStyle(.white))
            .accessibilityHidden(true)
    }
}

// MARK: - 聊天列表

/// 聊天列表：每個對方分機一列，顯示最後一則訊息、時間與未讀數
struct ConversationListView: View {
    @EnvironmentObject var phone: PhoneController
    @State private var showNewChat = false
    // 新聊天開啟的對象。用 isPresented 形式推入，不用 value 形式：
    // 這個畫面是從「更多」以 view 形式 NavigationLink 推進來的，
    // 在這裡宣告 navigationDestination(for:) 不一定會被登錄，會造成點了沒反應、返回時出現黃色三角空白頁。
    @State private var newChatPeer: String?
    @State private var showNewChatPeer = false
    @State private var pendingPeer: String?

    var body: some View {
        let list = phone.conversations
        Group {
            if list.isEmpty {
                ContentUnavailableView {
                    Label(tr("還沒有訊息", "No messages yet"), systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text(tr("按右上角的「新聊天」，輸入分機號碼即可開始傳訊息。", "Tap “New Chat” at the top right and enter an extension number to start messaging."))
                } actions: {
                    Button(tr("新聊天", "New Chat")) { showNewChat = true }.buttonStyle(.borderedProminent).tint(ChatStyle.accent)
                }
            } else {
                List {
                    if phone.registration != .ok { registrationBanner }
                    ForEach(list) { c in
                        NavigationLink { ChatView(peer: c.peer) } label: { ConversationRow(conversation: c) }
                            .swipeActions {
                                Button(role: .destructive) { phone.deleteConversation(c.peer) } label: {
                                    Label(tr("刪除", "Delete"), systemImage: "trash")
                                }
                            }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(tr("訊息", "Messages"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showNewChat = true } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel(tr("新聊天", "New Chat"))
            }
        }
        .navigationDestination(isPresented: $showNewChatPeer) {
            if let peer = newChatPeer { ChatView(peer: peer) }
        }
        .sheet(isPresented: $showNewChat, onDismiss: {
            // 等 sheet 完全收起後再推入聊天畫面，避免推入動作被忽略
            if let peer = pendingPeer {
                pendingPeer = nil
                newChatPeer = peer
                showNewChatPeer = true
            }
        }) {
            NewChatSheet { peer in
                pendingPeer = peer
                showNewChat = false
            }
        }
    }

    private var registrationBanner: some View {
        Label(phone.isRegistrationEnabled ? tr("尚未註冊，暫時無法收發訊息", "Not registered; messaging is unavailable for now") : tr("已停用註冊，無法收發訊息", "Registration is off; messaging is unavailable"),
              systemImage: "exclamationmark.triangle.fill")
            .font(.footnote).foregroundStyle(.orange)
    }
}

struct ConversationRow: View {
    @EnvironmentObject var phone: PhoneController
    let conversation: Conversation

    var body: some View {
        let name = phone.displayName(for: conversation.peer)
        let m = conversation.lastMessage
        HStack(spacing: 12) {
            ChatAvatar(peer: conversation.peer, name: name, size: 50)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(name ?? tr("分機 \(conversation.peer)", "Ext. \(conversation.peer)")).font(.headline).lineLimit(1)
                    if name != nil {
                        Text(conversation.peer).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(ChatStyle.listTime(m.date)).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Group {
                        if case .failed = m.status, !m.incoming {
                            Label(m.text, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                        } else {
                            Text(m.text).foregroundStyle(.secondary)
                        }
                    }
                    .font(.subheadline).lineLimit(1)
                    Spacer()
                    if conversation.unread > 0 {
                        Text(conversation.unread > 99 ? "99+" : "\(conversation.unread)")
                            .font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(ChatStyle.accent, in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// 新聊天：輸入分機號碼，或從分機狀態（BLF）清單、iPhone 聯絡人挑選
struct NewChatSheet: View {
    @EnvironmentObject var phone: PhoneController
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @FocusState private var focused: Bool
    var onStart: (String) -> Void

    private var trimmed: String { number.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField(tr("分機號碼", "Extension number"), text: $number)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focused)
                            .submitLabel(.go)
                            .onSubmit { if !trimmed.isEmpty { onStart(trimmed) } }
                        Button {
                            ContactPicker.shared.present { number = $0 }
                        } label: {
                            Image(systemName: "person.crop.circle")
                        }
                        .accessibilityLabel(tr("從聯絡人選擇", "Choose from Contacts"))
                    }
                } footer: { Text(tr("輸入要傳訊息的分機號碼。", "Enter the extension number to message.")) }

                if !phone.blfEntries.isEmpty {
                    Section(tr("分機", "Extensions")) {
                        ForEach(phone.blfEntries, id: \.number) { e in
                            Button { onStart(e.number) } label: {
                                HStack(spacing: 12) {
                                    ChatAvatar(peer: e.number, name: phone.displayName(for: e.number), size: 36)
                                    Text(phone.displayName(for: e.number) ?? tr("分機 \(e.number)", "Ext. \(e.number)")).foregroundStyle(.primary)
                                    Spacer()
                                    Text(e.number).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(tr("新聊天", "New Chat"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("取消", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("開始", "Start")) { onStart(trimmed) }.disabled(trimmed.isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 對話畫面

struct ChatView: View {
    @EnvironmentObject var phone: PhoneController
    let peer: String
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    /// 對話中的一列：日期分隔或一則訊息
    private enum Row: Identifiable {
        case day(Date)
        case message(SIPTextMessage, showAvatar: Bool, showTail: Bool)
        var id: String {
            switch self {
            case .day(let d): return "day-\(d.timeIntervalSince1970)"
            case .message(let m, _, _): return m.id.uuidString
            }
        }
    }

    private var rows: [Row] {
        let cal = Calendar.current
        var result: [Row] = []
        var prev: SIPTextMessage?
        for m in phone.messages(with: peer) {
            let newDay = prev.map { !cal.isDate($0.date, inSameDayAs: m.date) } ?? true
            if newDay { result.append(.day(cal.startOfDay(for: m.date))) }
            // 同一方連續、5 分鐘內的訊息合成一組：只有第一則顯示頭像與泡泡尾巴
            let grouped = !newDay && prev?.incoming == m.incoming
                && m.date.timeIntervalSince(prev?.date ?? .distantPast) < 300
            result.append(.message(m, showAvatar: m.incoming && !grouped, showTail: !grouped))
            prev = m
        }
        return result
    }

    var body: some View {
        let name = phone.displayName(for: peer)
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(rows) { row in
                            switch row {
                            case .day(let d):
                                Text(ChatStyle.dayLabel(d))
                                    .font(.caption2.weight(.medium)).foregroundStyle(.white)
                                    .padding(.horizontal, 10).padding(.vertical, 3)
                                    .background(.black.opacity(0.22), in: Capsule())
                                    .padding(.vertical, 8)
                            case .message(let m, let showAvatar, let showTail):
                                MessageRow(message: m, name: name, showAvatar: showAvatar, showTail: showTail)
                                    .padding(.top, showTail ? 6 : 0)
                            }
                        }
                        Color.clear.frame(height: 4).id("bottom")
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(ChatStyle.background)
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: phone.messages(with: peer).count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    phone.markRead(peer)
                }
                .onChange(of: inputFocused) { _, focused in
                    if focused {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                    }
                }
            }
            if phone.registration != .ok {
                Text(phone.isRegistrationEnabled ? tr("尚未註冊，訊息暫時無法送出", "Not registered; messages can’t be sent for now") : tr("已停用註冊，無法傳送訊息", "Registration is off; messages can’t be sent"))
                    .font(.caption).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                    .background(.orange)
            }
            inputBar
        }
        .navigationTitle(name ?? tr("分機 \(peer)", "Ext. \(peer)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { phone.dial(peer) } label: { Image(systemName: "phone") }
                    .disabled(phone.registration != .ok)
                    .accessibilityLabel(tr("撥打 \(peer)", "Call \(peer)"))
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .onAppear { phone.openChat(peer) }
        .onDisappear { phone.closeChat(peer) }
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(tr("輸入訊息", "Message"), text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 20))
                .focused($inputFocused)
            Button(action: send) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(canSend ? ChatStyle.accent : Color(.systemGray4), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel(tr("傳送", "Send"))
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        guard canSend else { return }
        phone.sendMessage(draft, to: peer)
        draft = ""
    }
}

/// 對話中的一則訊息：對方在左（頭像＋白泡泡），自己在右（綠泡泡）；時間與狀態顯示在泡泡旁
struct MessageRow: View {
    @EnvironmentObject var phone: PhoneController
    let message: SIPTextMessage
    let name: String?
    let showAvatar: Bool
    let showTail: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.incoming {
                Group {
                    if showAvatar { ChatAvatar(peer: message.peer, name: name, size: 34) }
                    else { Color.clear.frame(width: 34, height: 1) }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                bubble
                meta(alignment: .leading)
                Spacer(minLength: 48)
            } else {
                Spacer(minLength: 48)
                meta(alignment: .trailing)
                bubble
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var bubble: some View {
        Text(message.text)
            .font(.body)
            .foregroundStyle(.black)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(
                ChatBubbleShape(incoming: message.incoming, tail: showTail)
                    .fill(message.incoming ? ChatStyle.incoming : ChatStyle.outgoing)
            )
            .contextMenu {
                Button {
                    UIPasteboard.general.string = message.text
                } label: { Label(tr("複製", "Copy"), systemImage: "doc.on.doc") }
                if case .failed = message.status {
                    Button { phone.resendMessage(message.id) } label: { Label(tr("重新傳送", "Resend"), systemImage: "arrow.clockwise") }
                }
                Button(role: .destructive) { phone.deleteMessage(message.id) } label: { Label(tr("刪除", "Delete"), systemImage: "trash") }
            }
    }

    @ViewBuilder
    private func meta(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            if !message.incoming {
                switch message.status {
                case .sending:
                    Text(tr("傳送中", "Sending")).foregroundStyle(.secondary)
                case .sent:
                    Text(tr("已送達", "Delivered")).foregroundStyle(.secondary)
                case .failed(let reason):
                    Button { phone.resendMessage(message.id) } label: {
                        Label(tr("重送", "Resend"), systemImage: "exclamationmark.circle.fill").labelStyle(.titleAndIcon)
                    }
                    .foregroundStyle(.red)
                    .accessibilityHint(tr("未送達：\(reason)", "Not delivered: \(reason)"))
                }
            }
            Text(message.date.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
        }
        .font(.system(size: 10))
    }
}

/// 圓角泡泡，第一則帶一個小尾巴（對方在左上、自己在右上）
struct ChatBubbleShape: Shape {
    let incoming: Bool
    let tail: Bool

    func path(in rect: CGRect) -> Path {
        var p = Path(roundedRect: rect, cornerRadius: 16)
        guard tail else { return p }
        let w: CGFloat = 8
        if incoming {
            p.move(to: CGPoint(x: rect.minX + 2, y: rect.minY + 6))
            p.addQuadCurve(to: CGPoint(x: rect.minX - w, y: rect.minY + 2),
                           control: CGPoint(x: rect.minX - 2, y: rect.minY + 6))
            p.addQuadCurve(to: CGPoint(x: rect.minX + 10, y: rect.minY),
                           control: CGPoint(x: rect.minX, y: rect.minY))
            p.closeSubpath()
        } else {
            p.move(to: CGPoint(x: rect.maxX - 2, y: rect.minY + 6))
            p.addQuadCurve(to: CGPoint(x: rect.maxX + w, y: rect.minY + 2),
                           control: CGPoint(x: rect.maxX + 2, y: rect.minY + 6))
            p.addQuadCurve(to: CGPoint(x: rect.maxX - 10, y: rect.minY),
                           control: CGPoint(x: rect.maxX, y: rect.minY))
            p.closeSubpath()
        }
        return p
    }
}
