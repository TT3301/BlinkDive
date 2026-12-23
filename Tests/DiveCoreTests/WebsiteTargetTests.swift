import XCTest
@testable import DiveCore
final class WebsiteTargetTests: XCTestCase {
    func testKnownWebsitesAreNotAppLaunches() {
        XCTAssertEqual(Intent.parse("Open YouTube"), .openAddress("https://www.youtube.com/"))
        XCTAssertEqual(Intent.parse("打开 YouTube"), .openAddress("https://www.youtube.com/"))
        XCTAssertEqual(Intent.parse("Visit GitHub"), .openAddress("https://github.com/"))
        XCTAssertEqual(Intent.parse("Open the YouTube app"), .openApplication("YouTube"))
        XCTAssertEqual(Intent.parse("Open Project Settings"), .click("Project Settings"))
        XCTAssertEqual(Intent.parse("启动 YouTube"), .openApplication("YouTube"))
        XCTAssertEqual(Intent.parse("打开 YouTube应用"), .openApplication("YouTube"))
        XCTAssertEqual(Intent.parse("访问 https://example.com"), .openAddress("https://example.com"))
        XCTAssertNil(WebsiteTarget.knownAddress("Unseen site name"))
    }
}
