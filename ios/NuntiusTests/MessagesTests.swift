import XCTest
@testable import Nuntius

final class MessageStoreTests: XCTestCase {
    func testConversationsGroupSortAndUnread() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let msgs = [
            SIPTextMessage(peer: "196", text: "a", incoming: true, date: t0),
            SIPTextMessage(peer: "198", text: "b", incoming: true, date: t0.addingTimeInterval(10)),
            SIPTextMessage(peer: "196", text: "c", incoming: true, date: t0.addingTimeInterval(20)),
            SIPTextMessage(peer: "196", text: "d", incoming: false, date: t0.addingTimeInterval(30)),
        ]
        let list = MessageStore.conversations(msgs, lastRead: ["196": t0])
        XCTAssertEqual(list.map(\.peer), ["196", "198"])
        XCTAssertEqual(list[0].lastMessage.text, "d")
        XCTAssertEqual(list[0].unread, 1)   // Only c is later than the read time (d was sent by us)
        XCTAssertEqual(list[1].unread, 1)
    }

    func testPersistenceRoundTripAndSendingBecomesFailed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "redez.tests.\(UUID().uuidString)"
        let store = MessageStore(directory: dir, defaults: UserDefaults(suiteName: suite)!)
        store.saveMessages([SIPTextMessage(peer: "196", text: "hi", incoming: false, status: .sending),
                            SIPTextMessage(peer: "196", text: "yo", incoming: true)])
        let loaded = store.loadMessages()
        XCTAssertEqual(loaded.count, 2)
        guard case .failed = loaded[0].status else { return XCTFail("應為未送達") }
        XCTAssertEqual(loaded[1].status, .sent)
        let now = Date()
        store.saveLastRead(["196": now])
        XCTAssertEqual(store.loadLastRead()["196"]?.timeIntervalSince1970 ?? 0, now.timeIntervalSince1970, accuracy: 0.01)
        UserDefaults().removePersistentDomain(forName: suite)
    }
}

@MainActor
final class MessagesControllerTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var store: AccountStore!
    private var messageStore: MessageStore!

    override func setUp() async throws {
        suiteName = "redez.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = AccountStore(defaults: defaults, passwords: MemoryPasswordStorage())
        messageStore = MessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                    defaults: defaults)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func testSendDeliveredReplyUnreadAndMarkRead() async {
        store.save(.labDefault, password: "pw")
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults,
                                    messageStore: messageStore)
        await waitUntil { phone.registration == .ok }
        phone.sendMessage("  你好  ", to: "196")
        XCTAssertEqual(phone.messages.last?.text, "你好")
        await waitUntil { phone.messages.first?.status == .sent && phone.messages.count == 2 }
        XCTAssertEqual(phone.messages.first?.status, .sent)
        XCTAssertEqual(phone.unreadMessageCount, 1)   // The mock engine sends one reply
        phone.openChat("196")
        XCTAssertEqual(phone.unreadMessageCount, 0)
        phone.closeChat("196")
        phone.deleteConversation("196")
        XCTAssertTrue(phone.messages.isEmpty)
    }

    func testSendWhileDisabledFailsAndCanResend() async {
        store.save(.labDefault, password: "pw")
        store.isRegistrationEnabled = false
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults,
                                    messageStore: messageStore)
        phone.sendMessage("hi", to: "198")
        guard case .failed = phone.messages.last?.status else { return XCTFail("應為未送達") }
        phone.setRegistrationEnabled(true)
        await waitUntil { phone.registration == .ok }
        phone.resendMessage(phone.messages.last!.id)
        await waitUntil { phone.messages.first(where: { !$0.incoming })?.status == .sent }
        XCTAssertEqual(phone.messages.first(where: { !$0.incoming })?.status, .sent)
    }
}

final class ChatAvatarLabelTests: XCTestCase {
    func testNumberLabel() {
        XCTAssertEqual(ChatAvatar.numberLabel("5"), "5")
        XCTAssertEqual(ChatAvatar.numberLabel("205"), "205")
        XCTAssertEqual(ChatAvatar.numberLabel("1234"), "12…4")
        XCTAssertEqual(ChatAvatar.numberLabel("0912345678"), "09…8")
    }
}
