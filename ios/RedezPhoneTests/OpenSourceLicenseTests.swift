import XCTest
@testable import RedezPhone

/// 「開源授權」頁的資源是否確實打包進 App / The license screen's resources are really bundled in the app
final class OpenSourceLicenseTests: XCTestCase {
    override func tearDown() {
        L10n.setForTest(.chinese)
        super.tearDown()
    }

    func testGPLTextIsBundledInFull() throws {
        let text = try XCTUnwrap(OpenSourceInfo.gplText())
        XCTAssertTrue(text.contains("GNU GENERAL PUBLIC LICENSE"))
        XCTAssertTrue(text.contains("Version 2, June 1991"))
        XCTAssertTrue(text.contains("END OF TERMS AND CONDITIONS"))
    }

    func testComponentsDecode() throws {
        let list = OpenSourceInfo.components()
        XCTAssertEqual(Set(list.map(\.id)).count, list.count)
        XCTAssertTrue(list.allSatisfy { !$0.license.isEmpty && !$0.notice.isEmpty && URL(string: $0.url) != nil })
        let pjsip = try XCTUnwrap(list.first { $0.name.contains("PJSIP") })
        XCTAssertEqual(pjsip.license, "GPL-2.0-or-later")
        XCTAssertTrue(pjsip.notice.contains("Teluu"))
    }

    func testStatementInEachLanguage() {
        XCTAssertEqual(OpenSourceInfo.copyright, "Copyright (C) 2026 洪易科技股份有限公司")
        XCTAssertTrue(OpenSourceInfo.statement.contains("GNU GPL 第 2 版或更新版本"))
        XCTAssertTrue(OpenSourceInfo.statement.contains("不提供任何擔保"))
        L10n.setForTest(.english)
        XCTAssertTrue(OpenSourceInfo.statement.contains("version 2 or later"))
    }
}
