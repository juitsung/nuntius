import XCTest
@testable import Nuntius

final class BLFTests: XCTestCase {
    // MARK: QR code provisioning

    func testURIBLFList() throws {
        let p = try ProvisioningPayload.parse(
            
            "nuntius://provision?user=146&pass=x&domain=pbx.example.com&blf=196,198")
        let a = p.makeAccount()
        XCTAssertEqual(a.blfEntries.map(\.number), ["196", "198"])
        XCTAssertNil(a.blfEntries.first?.label)
    }

    func testURIBLFListWithLabelsAndDuplicates() throws {
        // %E6%AB%83%E5%8F%B0 = "front desk" in Chinese
        let p = try ProvisioningPayload.parse(
            "nuntius://provision?user=146&pass=x&domain=pbx&blf=196:%E6%AB%83%E5%8F%B0;198%20196")
        let e = p.makeAccount().blfEntries
        XCTAssertEqual(e.map(\.number), ["196", "198"])
        XCTAssertEqual(e[0].label, "櫃台")
        XCTAssertEqual(e[0].title, "櫃台")
        XCTAssertEqual(e[1].title, "198")
    }

    func testJSONBLFStringArray() throws {
        let p = try ProvisioningPayload.parse(#"{"v":1,"user":"146","pass":"x","domain":"pbx","blf":["196","198"]}"#)
        XCTAssertEqual(p.makeAccount().blfEntries.map(\.number), ["196", "198"])
    }

    func testJSONBLFNumberArray() throws {
        let p = try ProvisioningPayload.parse(#"{"v":1,"user":"146","pass":"x","domain":"pbx","blf":[196,198]}"#)
        XCTAssertEqual(p.makeAccount().blfEntries.map(\.number), ["196", "198"])
    }

    func testJSONBLFObjectsAndString() throws {
        let p = try ProvisioningPayload.parse(
            #"{"v":1,"user":"146","pass":"x","domain":"pbx","blf":[{"number":"196","label":"櫃台"},{"number":198}]}"#)
        let e = p.makeAccount().blfEntries
        XCTAssertEqual(e.map(\.number), ["196", "198"])
        XCTAssertEqual(e[0].label, "櫃台")

        let q = try ProvisioningPayload.parse(#"{"v":1,"user":"146","pass":"x","domain":"pbx","blf":"196,198"}"#)
        XCTAssertEqual(q.makeAccount().blfEntries.map(\.number), ["196", "198"])
    }

    func testPickupFields() throws {
        let p = try ProvisioningPayload.parse(
            "nuntius://provision?user=146&pass=x&domain=pbx&pickup=%2A%2A&gpickup=%2A8")
        let ps = p.makeAccount().pickupSettings
        XCTAssertEqual(ps.directedPrefix, "**")
        XCTAssertEqual(ps.groupCode, "*8")
        XCTAssertEqual(ps.directedPickupNumber(for: "196"), "**196")
    }

    func testNoBLFWhenAbsent() throws {
        let p = try ProvisioningPayload.parse("nuntius://provision?user=146&pass=x&domain=pbx")
        XCTAssertNil(p.blf)
        XCTAssertNil(p.makeAccount().blf)
        XCTAssertNil(p.makeAccount().pickup)
        XCTAssertEqual(p.makeAccount().pickupSettings, .default)
    }

    // MARK: Storage compatibility

    func testOldSavedAccountDecodes() throws {
        // Saved by an older version: no blf / pickup fields
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","displayName":"x","username":"146","domain":"pbx","port":5060,"transport":"udp"}"#
        let acc = try JSONDecoder().decode(SIPAccount.self, from: Data(old.utf8))
        XCTAssertEqual(acc.blfEntries, [])
        XCTAssertEqual(acc.pickupSettings, .default)
    }

    func testAccountRoundTrip() throws {
        var acc = SIPAccount.labDefault
        acc.blfEntries = [BLFEntry(number: "196", label: "櫃台"), BLFEntry(number: "198")]
        acc.pickupSettings = PickupSettings(directedPrefix: "*97", groupCode: "*8")
        let back = try JSONDecoder().decode(SIPAccount.self, from: JSONEncoder().encode(acc))
        XCTAssertEqual(back, acc)
    }

    func testEntryWithoutIDDecodes() throws {
        let e = try JSONDecoder().decode(BLFEntry.self, from: Data(#"{"number":"196"}"#.utf8))
        XCTAssertEqual(e.number, "196")
    }

    // MARK: dialog-info → lamp state

    private func state(_ sub: String = "ACTIVE", dialog: Bool = true, _ st: String = "",
                       dir: String = "", remote: String = "", code: Int = 0, reason: String = "") -> BLFState {
        BLFState.fromDialogInfo(subscription: sub, hasDialog: dialog, dialogState: st, direction: dir,
                                remoteIdentity: remote, termCode: code, termReason: reason)
    }

    func testDialogInfoMapping() {
        // chan_sip idle: <dialog><state>terminated</state></dialog>
        XCTAssertEqual(state("ACTIVE", "terminated"), .idle)
        // No <dialog> element also means idle
        XCTAssertEqual(state("ACTIVE", dialog: false), .idle)
        // notifyringing=yes: early + recipient
        XCTAssertEqual(state("ACTIVE", "early", dir: "recipient", remote: "sip:146@pbx.example.com"),
                       .ringing(from: "146"))
        XCTAssertEqual(state("ACTIVE", "early"), .ringing(from: nil))
        // The monitored extension is placing a call
        XCTAssertEqual(state("ACTIVE", "early", dir: "initiator"), .busy)
        XCTAssertEqual(state("ACTIVE", "confirmed"), .busy)
        XCTAssertEqual(state("active", "CONFIRMED"), .busy)
        // Still subscribing
        XCTAssertEqual(state("SENT", dialog: false), .unknown)
        XCTAssertEqual(state("ACCEPTED", dialog: false), .unknown)
        XCTAssertEqual(state("NULL", dialog: false), .unknown)
        // Subscription rejected: 489 Bad Event (allowsubscribe=no), 404 (no hint)
        XCTAssertEqual(state("TERMINATED", dialog: false, code: 489, reason: "Bad Event"), .offline("489 Bad Event"))
        XCTAssertEqual(state("TERMINATED", dialog: false, code: 200, reason: "noresource"), .offline("noresource"))
        XCTAssertEqual(state("TERMINATED", dialog: false), .offline(nil))
    }

    func testBLFTargetURIUsesAccountTransport() {
        var acc = SIPAccount.labDefault
        acc.transport = .tcp
        XCTAssertEqual(PjsipSIPEngine.targetURI("196", account: acc), "sip:196@pbx.example.com;transport=tcp")
    }
}
