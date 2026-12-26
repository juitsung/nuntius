import Foundation

/// One conversation (like a chat in LINE): all messages with the same extension.
struct Conversation: Identifiable, Equatable {
    var peer: String
    var lastMessage: SIPTextMessage
    var unread: Int
    var id: String { peer }
}

/// Stores messages and read times on the phone (Application Support/messages.json; keeps the latest 1000 messages).
struct MessageStore {
    static let limit = 1000
    private let url: URL
    private let defaults: UserDefaults
    static let lastReadKey = "redez.messages.lastRead"

    init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = directory ?? appSupport
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("messages.json")
        self.defaults = defaults
    }

    func loadMessages() -> [SIPTextMessage] {
        guard let data = try? Data(contentsOf: url),
              var list = try? JSONDecoder().decode([SIPTextMessage].self, from: data) else { return [] }
        // Still sending when the app was last closed: treat as undelivered
        for i in list.indices where list[i].status == .sending { list[i].status = .failed(tr("App 已關閉，未確認是否送達", "App was closed; delivery not confirmed")) }
        return list
    }

    func saveMessages(_ messages: [SIPTextMessage]) {
        let kept = Array(messages.suffix(Self.limit))
        guard let data = try? JSONEncoder().encode(kept) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func loadLastRead() -> [String: Date] {
        (defaults.dictionary(forKey: Self.lastReadKey) as? [String: Date]) ?? [:]
    }

    func saveLastRead(_ value: [String: Date]) {
        defaults.set(value, forKey: Self.lastReadKey)
    }

    /// Conversations sorted by the time of their last message
    static func conversations(_ messages: [SIPTextMessage], lastRead: [String: Date]) -> [Conversation] {
        var byPeer: [String: (last: SIPTextMessage, unread: Int)] = [:]
        for m in messages {
            var entry = byPeer[m.peer] ?? (m, 0)
            if m.date >= entry.last.date { entry.last = m }
            if m.incoming, m.date > (lastRead[m.peer] ?? .distantPast) { entry.unread += 1 }
            byPeer[m.peer] = entry
        }
        return byPeer.map { Conversation(peer: $0.key, lastMessage: $0.value.last, unread: $0.value.unread) }
            .sorted { $0.lastMessage.date > $1.lastMessage.date }
    }
}
