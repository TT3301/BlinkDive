import XCTest
@testable import DiveCore
final class ChineseIntentTests: XCTestCase {
    func testStop() {
        XCTAssertEqual(Intent.parse("停止"), .stop)
        XCTAssertEqual(Intent.parse("取消。"), .stop)
    }

    func testScrollDirections() {
        XCTAssertEqual(Intent.parse("向下滚动"), .scroll(up: false, amount: .lines(5)))
        XCTAssertEqual(Intent.parse("向上滚动"), .scroll(up: true, amount: .lines(5)))
        XCTAssertEqual(Intent.parse("往下滚一点"), .scroll(up: false, amount: .lines(2)))
        XCTAssertEqual(Intent.parse("下一页"), .scroll(up: false, amount: .pages(1)))
        XCTAssertEqual(Intent.parse("上一页"), .scroll(up: true, amount: .pages(1)))
    }

    func testRepeat() {
        XCTAssertEqual(Intent.parse("继续"), .repeatScroll(scale: 1))
        XCTAssertEqual(Intent.parse("再来一点"), .repeatScroll(scale: 0.5))
    }

    func testKeys() {
        XCTAssertEqual(Intent.parse("回车"), .key(.return))
        XCTAssertEqual(Intent.parse("按空格"), .key(.space))
    }

    func testClickCarriesChineseLabel() {
        XCTAssertEqual(Intent.parse("点击设置"), .click("设置"))
        XCTAssertEqual(Intent.parse("点一下保存"), .click("保存"))
    }

    func testOpenResolvesThroughClickFallback() {
        XCTAssertEqual(Intent.parse("打开通讯录"), .click("通讯录"))
    }

    func testTypeCarriesChineseText() {
        XCTAssertEqual(Intent.parse("输入你好"), .type("你好"))
    }

    func testUnmatchedChineseFallsBackToModel() {
        if case .point = Intent.parse("帮我查一下明天的天气") {
        } else {
            XCTFail("unparsed Chinese should reach the model path")
        }
    }
}
