import XCTest
@testable import Nuntius

final class PjsipSIPEngineTests: XCTestCase {
    /// Extracts the extension number from a SIP From/Remote string
    func testUsernameFromSIP() {
        XCTAssertEqual(PjsipSIPEngine.username(fromSIP: "\"王小明\" <sip:1002@pbx.example.com>"), "1002")
        XCTAssertEqual(PjsipSIPEngine.username(fromSIP: "<sip:1003@pbx.lan;transport=tcp>"), "1003")
        XCTAssertEqual(PjsipSIPEngine.username(fromSIP: "sip:1004@pbx.lan"), "1004")
        XCTAssertEqual(PjsipSIPEngine.username(fromSIP: "sips:1005@pbx.lan:5061"), "1005")
        XCTAssertEqual(PjsipSIPEngine.username(fromSIP: ""), "未知")
    }

    /// Dial targets must include a non-default port; TCP accounts add transport=tcp
    func testTargetURI() {
        var acc = SIPAccount.labDefault
        XCTAssertEqual(PjsipSIPEngine.targetURI("1002", account: acc), "sip:1002@pbx.example.com")
        acc.port = 5080
        XCTAssertEqual(PjsipSIPEngine.targetURI("1002", account: acc), "sip:1002@pbx.example.com:5080")
        acc.transport = .tcp
        XCTAssertEqual(PjsipSIPEngine.targetURI("1002", account: acc),
                       "sip:1002@pbx.example.com:5080;transport=tcp")
        acc = SIPAccount.labDefault
        XCTAssertEqual(PjsipSIPEngine.targetURI("1002@pbx.lan", account: acc), "sip:1002@pbx.lan")
    }

    /// Identity (MWI SUBSCRIBE target), voicemail and BLF URIs all carry the port and transport
    func testAccountURIsIncludePortAndTransport() {
        let cases: [(SIPTransport, Int, String)] = [
            (.udp, 5060, ""),
            (.udp, 5080, ":5080"),
            (.tcp, 5060, ";transport=tcp"),
            (.tcp, 5080, ":5080;transport=tcp"),
            (.tls, 5061, ";transport=tls"),
            (.tls, 5060, ":5060;transport=tls"),
            (.tls, 5071, ":5071;transport=tls"),
        ]
        for (transport, port, suffix) in cases {
            var acc = SIPAccount.labDefault
            acc.transport = transport
            acc.port = port
            let host = "pbx.example.com"
            XCTAssertEqual(acc.identityURI, "sip:1001@\(host)\(suffix)")
            XCTAssertEqual(PjsipSIPEngine.targetURI("*97", account: acc), "sip:*97@\(host)\(suffix)")
            XCTAssertEqual(PjsipSIPEngine.targetURI("196", account: acc), "sip:196@\(host)\(suffix)")
            XCTAssertEqual(acc.serverURI, "sip:\(host):\(port);transport=\(transport.rawValue)")
        }
    }
}
