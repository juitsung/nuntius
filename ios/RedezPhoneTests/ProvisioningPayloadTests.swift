import XCTest
@testable import RedezPhone

final class ProvisioningPayloadTests: XCTestCase {
    func testURIForm() throws {
        let p = try ProvisioningPayload.parse(
            "redez://provision?v=1&user=1001&pass=abc&domain=pbx.example.com&transport=tcp&name=%E6%B8%AC%E8%A9%A6")
        XCTAssertEqual(p.user, "1001")
        let a = p.makeAccount()
        XCTAssertEqual(a.domain, "pbx.example.com")
        XCTAssertEqual(a.transport, .tcp)
        XCTAssertEqual(a.port, 5060)
        XCTAssertEqual(a.displayName, "測試")
    }

    func testJSONForm() throws {
        let p = try ProvisioningPayload.parse(#"{"v":1,"user":"1002","pass":"x","domain":"pbx.lan","port":5080}"#)
        XCTAssertEqual(p.makeAccount().port, 5080)
        XCTAssertEqual(p.makeAccount().transport, .udp)
    }

    func testMissingField() {
        XCTAssertThrowsError(try ProvisioningPayload.parse("redez://provision?user=1&domain=x")) {
            XCTAssertEqual($0 as? ProvisioningPayload.ParseError, .missingField("pass"))
        }
    }

    func testGarbage() {
        XCTAssertThrowsError(try ProvisioningPayload.parse("https://example.com"))
    }

    func testSTUNField() throws {
        let p = try ProvisioningPayload.parse(
            "redez://provision?user=1001&pass=x&domain=pbx.example.com&stun=stun.example.com:3478&ice=1")
        let n = p.makeAccount().natSettings
        XCTAssertTrue(n.stunEnabled)
        XCTAssertEqual(n.effectiveSTUNServer, "stun.example.com:3478")
        XCTAssertTrue(n.iceEnabled)
    }

    func testNATDefaultsWhenAbsent() throws {
        let p = try ProvisioningPayload.parse("redez://provision?user=1001&pass=x&domain=pbx.example.com")
        XCTAssertNil(p.makeAccount().nat)
        XCTAssertNil(p.makeAccount().natSettings.effectiveSTUNServer)
    }

    /// redez:// 與改名前的 etxphone:// 解析結果相同；其他 scheme 不接受
    /// redez:// and the pre-rename etxphone:// parse identically; other schemes are rejected
    func testAcceptsNewAndLegacyScheme() throws {
        let query = "://provision?v=1&user=1001&pass=abc&domain=pbx&transport=tcp&vm=8500"
        let new = try ProvisioningPayload.parse("redez" + query)
        XCTAssertEqual(new.user, "1001")
        XCTAssertEqual(try ProvisioningPayload.parse("etxphone" + query), new)
        XCTAssertEqual(try ProvisioningPayload.parse("REDEZ" + query), new)
        XCTAssertThrowsError(try ProvisioningPayload.parse("other" + query))
    }
}
