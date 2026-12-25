import XCTest
@testable import Nuntius

final class ProvisioningPayloadTests: XCTestCase {
    func testURIForm() throws {
        let p = try ProvisioningPayload.parse(
            "nuntius://provision?v=1&user=1001&pass=abc&domain=pbx.example.com&transport=tcp&name=%E6%B8%AC%E8%A9%A6")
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
        XCTAssertThrowsError(try ProvisioningPayload.parse("nuntius://provision?user=1&domain=x")) {
            XCTAssertEqual($0 as? ProvisioningPayload.ParseError, .missingField("pass"))
        }
    }

    func testGarbage() {
        XCTAssertThrowsError(try ProvisioningPayload.parse("https://example.com"))
    }

    func testSTUNField() throws {
        let p = try ProvisioningPayload.parse(
            "nuntius://provision?user=1001&pass=x&domain=pbx.example.com&stun=stun.example.com:3478&ice=1")
        let n = p.makeAccount().natSettings
        XCTAssertTrue(n.stunEnabled)
        XCTAssertEqual(n.effectiveSTUNServer, "stun.example.com:3478")
        XCTAssertTrue(n.iceEnabled)
    }

    func testNATDefaultsWhenAbsent() throws {
        let p = try ProvisioningPayload.parse("nuntius://provision?user=1001&pass=x&domain=pbx.example.com")
        XCTAssertNil(p.makeAccount().nat)
        XCTAssertNil(p.makeAccount().natSettings.effectiveSTUNServer)
    }

    /// nuntius:// 與舊的 redez://、etxphone:// 解析結果相同；其他 scheme 不接受
    /// nuntius:// and the legacy redez:// and etxphone:// parse identically; other schemes are rejected
    func testAcceptsNewAndLegacySchemes() throws {
        let query = "://provision?v=1&user=1001&pass=abc&domain=pbx&transport=tcp&vm=8500"
        let new = try ProvisioningPayload.parse("nuntius" + query)
        XCTAssertEqual(new.user, "1001")
        for scheme in ["redez", "etxphone", "NUNTIUS", "REDEZ", "ETXPHONE"] {
            XCTAssertEqual(try ProvisioningPayload.parse(scheme + query), new, scheme)
        }
        XCTAssertThrowsError(try ProvisioningPayload.parse("other" + query))
    }

    /// Info.plist 註冊的 scheme 必須與解析器接受的一致，且 nuntius 排第一
    /// The schemes registered in Info.plist must match the ones the parser accepts, with nuntius first
    func testRegisteredURLSchemes() throws {
        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertEqual(schemes, ["nuntius", "redez", "etxphone"])
        XCTAssertEqual(Set(schemes), ProvisioningPayload.acceptedSchemes)
    }
}
