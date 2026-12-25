import XCTest
@testable import RedezPhone

/// 測試 bundle 載入時執行：單元測試固定以繁體中文執行（斷言使用中文字串）。
/// Runs when the test bundle loads: unit tests always run in Traditional Chinese (assertions use Chinese strings).
@objc(RedezPhoneTestsSetup)
final class RedezPhoneTestsSetup: NSObject {
    override init() {
        super.init()
        L10n.setForTest(.chinese)
    }
}

final class L10nTests: XCTestCase {
    override func tearDown() {
        L10n.setForTest(.chinese)
        super.tearDown()
    }

    func testChineseAndEnglish() {
        L10n.setForTest(.chinese)
        XCTAssertFalse(L10n.isEnglish)
        XCTAssertEqual(tr("撥號", "Keypad"), "撥號")
        XCTAssertEqual(RegistrationState.ok.label, "已註冊")
        XCTAssertEqual(BLFRefreshInterval.seconds30.label, "30 秒")

        L10n.setForTest(.english)
        XCTAssertTrue(L10n.isEnglish)
        XCTAssertEqual(tr("撥號", "Keypad"), "Keypad")
        XCTAssertEqual(RegistrationState.ok.label, "Registered")
        XCTAssertEqual(BLFRefreshInterval.seconds30.label, "30 sec")
        XCTAssertEqual(RegistrationState.failed("408").label, "Registration failed: 408")
    }

    func testLanguageCodes() {
        XCTAssertEqual(AppLanguage(rawValue: "zh-TW"), .chinese)
        XCTAssertEqual(AppLanguage(rawValue: "en"), .english)
        XCTAssertEqual(AppLanguage(rawValue: "system"), .system)
        XCTAssertEqual(AppLanguage(rawValue: "zh-Hans"), .simplifiedChinese)
        // 兩種語言名稱固定用該語言本身表示 / Language names are always shown in their own language
        L10n.setForTest(.english)
        XCTAssertEqual(AppLanguage.chinese.label, "繁體中文")
        L10n.setForTest(.chinese)
        XCTAssertEqual(AppLanguage.english.label, "English")
    }

    /// 简体中文：由繁體原文轉換，並換成大陸用語 / Simplified Chinese: converted from Traditional with Mainland terms
    func testSimplifiedChinese() {
        L10n.setForTest(.simplifiedChinese)
        XCTAssertFalse(L10n.isEnglish)
        XCTAssertEqual(tr("撥號", "Keypad"), "拨号")
        XCTAssertEqual(tr("設定", "Settings"), "设置")
        XCTAssertEqual(tr("網路已變更", "Network changed"), "网络已变更")
        XCTAssertEqual(tr("尚未設定分機帳號，無法撥號", "x"), "尚未设置分机账号，无法拨号")
        XCTAssertEqual(tr("通話紀錄", "Recents"), "通话记录")
        XCTAssertEqual(tr("保留", "Hold"), "保持")
        XCTAssertEqual(tr("掃描 QR Code", "Scan QR Code"), "扫描二维码")
        XCTAssertEqual(tr("將 QR Code 對準框內", "x"), "将二维码对准框内")
        XCTAssertEqual(tr("請到「更多 → 語音信箱」設定。", "x"), "请到“更多 → 语音信箱”设置。")
        XCTAssertEqual(RegistrationState.ok.label, "已注册")
        XCTAssertEqual(BLFRefreshInterval.seconds30.label, "30 秒")
        XCTAssertEqual(AppLanguage.simplifiedChinese.label, "简体中文")
        XCTAssertEqual(L10n.locale.language.script?.identifier ?? "Hans", "Hans")
        XCTAssertEqual(L10n.locale.language.languageCode?.identifier, "zh")
    }

    /// 寫入 AppleLanguages 的值與系統語言對應 / AppleLanguages values and system-language mapping
    func testAppleLanguagesAndSystemMapping() {
        XCTAssertNil(AppLanguage.system.appleLanguages)
        XCTAssertEqual(AppLanguage.chinese.appleLanguages, ["zh-Hant"])
        XCTAssertEqual(AppLanguage.simplifiedChinese.appleLanguages, ["zh-Hans"])
        XCTAssertEqual(AppLanguage.english.appleLanguages, ["en"])
        XCTAssertEqual(AppLanguage.selectable, [.system, .chinese, .simplifiedChinese, .english])

        XCTAssertEqual(AppLanguage.resolve(systemLanguage: "zh-Hant-TW"), .chinese)
        XCTAssertEqual(AppLanguage.resolve(systemLanguage: "zh-HK"), .chinese)
        XCTAssertEqual(AppLanguage.resolve(systemLanguage: "zh-Hans-CN"), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.resolve(systemLanguage: "zh-CN"), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.resolve(systemLanguage: "en-US"), .english)
        XCTAssertEqual(AppLanguage.resolve(systemLanguage: "ja-JP"), .english)
    }
}
