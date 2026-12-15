import XCTest
@testable import BlinkDiveMobileCore

final class SetupTests: XCTestCase {
    func testProfileDateInsideEnvelope() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["ExpirationDate": date], format: .xml, options: 0)
        XCTAssertEqual(ProvisioningProfile.expiration(in: Data([0xff]) + plist + Data([0xfc])), date)
        XCTAssertNil(ProvisioningProfile.expiration(in: Data("<plist>".utf8)))
        XCTAssertNil(ProvisioningProfile.expiration(in: Data()))
    }

    func testLocalizedPhoneAndBrowserRequests() {
        XCTAssertEqual(PhoneAction("地圖搜尋咖啡店。", spoken: true), .maps("咖啡店"))
        XCTAssertEqual(PhoneAction("搜尋電影"), .search("電影"))
        XCTAssertEqual(PhoneAction("執行捷徑 回家！"), .shortcut("回家！"))
        XCTAssertEqual(BrowserAgentPlanner.localPlan(for: "向下捲動。")?.steps, [.scroll(direction: .down)])
        XCTAssertEqual(BrowserAgentPlanner.localPlan(for: "Read page.")?.steps, [.extractText])
    }

    func testLanguageSelection() {
        XCTAssertEqual(AppLanguage.system.locale(preferred: "fr-FR").language.languageCode, "fr")
        XCTAssertTrue(AppLanguage.traditional.replyInstruction.contains("Traditional Chinese"))
        XCTAssertTrue(AppLanguage.simplified.replyInstruction.contains("Simplified Chinese"))
        XCTAssertEqual(AppLanguage.english.locale().language.languageCode, "en")
    }
}
