import XCTest
@testable import Nuntius

final class VoicemailSummaryTests: XCTestCase {
    func testParsesAsteriskNotify() {
        let body = "Messages-Waiting: yes\r\nMessage-Account: sip:*97@pbx.example.com\r\nVoice-Message: 2/8 (1/0)\r\n"
        let s = VoicemailSummary.parse(body)
        XCTAssertEqual(s, VoicemailSummary(messagesWaiting: true, newCount: 2, oldCount: 8, urgentNew: 1, urgentOld: 0,
                                           account: "sip:*97@pbx.example.com"))
        XCTAssertEqual(s?.accountUser, "*97")
        XCTAssertEqual(s?.effectiveNewCount, 2)
    }

    func testParsesWithoutUrgentAndLowercase() {
        let s = VoicemailSummary.parse("messages-waiting: no\nvoice-message: 0/3\n")
        XCTAssertEqual(s?.messagesWaiting, false)
        XCTAssertEqual(s?.newCount, 0)
        XCTAssertEqual(s?.oldCount, 3)
        XCTAssertNil(s?.urgentNew)
        XCTAssertEqual(s?.effectiveNewCount, 0)
    }

    func testWaitingWithoutCountsCountsAsOne() {
        let s = VoicemailSummary.parse("Messages-Waiting: yes\r\n")
        XCTAssertEqual(s?.messagesWaiting, true)
        XCTAssertNil(s?.newCount)
        XCTAssertEqual(s?.effectiveNewCount, 1)
    }

    func testInvalidBodyReturnsNil() {
        XCTAssertNil(VoicemailSummary.parse(""))
        XCTAssertNil(VoicemailSummary.parse("Foo: bar"))
    }

    func testExplainReasons() {
        XCTAssertTrue(VoicemailEvent.explain("Not Found").contains("mailbox="))
        XCTAssertTrue(VoicemailEvent.explain("Bad Event").contains("不支援"))
    }

    func testProvisioningVoicemailNumber() throws {
        let p = try ProvisioningPayload.parse("nuntius://provision?v=1&user=146&pass=x&domain=pbx.example.com&vm=8500")
        XCTAssertEqual(p.makeAccount().voicemailSettings.number, "8500")
        let q = try ProvisioningPayload.parse("nuntius://provision?v=1&user=146&pass=x&domain=pbx.example.com")
        XCTAssertNil(q.makeAccount().voicemail)
        XCTAssertEqual(q.makeAccount().voicemailSettings.number, "*97")
    }

    func testOldSavedAccountDecodesWithDefaultVoicemail() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","displayName":"a","username":"146","domain":"pbx","port":5060,"transport":"udp"}"#
        let acc = try JSONDecoder().decode(SIPAccount.self, from: Data(json.utf8))
        XCTAssertEqual(acc.voicemailSettings.number, "*97")
    }
}

@MainActor
final class VoicemailControllerTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var store: AccountStore!

    override func setUp() async throws {
        suiteName = "redez.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = AccountStore(defaults: defaults, passwords: MemoryPasswordStorage())
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func testSummaryAfterRegistrationAndResetOnDisable() async {
        store.save(.labDefault, password: "pw")
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        await waitUntil { phone.voicemail.summary != nil }
        XCTAssertEqual(phone.voicemail.badgeCount, 2)
        XCTAssertEqual(phone.voicemail.voicemailRowText, "2 則新留言")

        phone.setRegistrationEnabled(false)
        XCTAssertEqual(phone.voicemail, .unknown)
        XCTAssertEqual(phone.voicemail.badgeCount, 0)
    }

    func testTerminatedKeepsExistingSummary() async {
        store.save(.labDefault, password: "pw")
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        await waitUntil { phone.voicemail.summary != nil }
        phone.handleVoicemail(.terminated(reason: "Not Found"))
        XCTAssertNotNil(phone.voicemail.summary)
    }

    func testTerminatedWithoutSummaryIsUnavailable() async {
        store.save(.labDefault, password: "pw")
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        await waitUntil { phone.registration == .ok }
        // Simulate the PBX rejecting the subscription first (no summary received yet)
        phone.handleVoicemail(.subscribing)
        if phone.voicemail.summary == nil {
            phone.handleVoicemail(.terminated(reason: "Not Found"))
            guard case .unavailable(let text) = phone.voicemail else { return XCTFail("應為無法取得") }
            XCTAssertTrue(text.contains("Not Found"))
        }
        // The PBX then sends a NOTIFY on its own: show the message counts instead
        let s = VoicemailSummary(messagesWaiting: true, newCount: 1, oldCount: 0)
        phone.handleVoicemail(.summary(s, solicited: false))
        XCTAssertEqual(phone.voicemail.badgeCount, 1)
    }

    func testUpdateVoicemailNumberPersists() async {
        store.save(.labDefault, password: "pw")
        let phone = PhoneController(engine: CountingSIPEngine(), store: store, settingsDefaults: defaults)
        phone.updateVoicemailSettings(VoicemailSettings(number: " 8500 "))
        XCTAssertEqual(phone.voicemailSettings.number, "8500")
        XCTAssertEqual(store.load()?.0.voicemailSettings.number, "8500")
    }
}
