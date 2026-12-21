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
        XCTAssertEqual(Intent.parse("点击 Save As"), .click("Save As"))
        XCTAssertEqual(Intent.parse("打印"), .click("打印"))
    }

    func testOpenResolvesThroughClickFallback() {
        XCTAssertEqual(Intent.parse("打开通讯录"), .click("通讯录"))
    }

    func testTypeCarriesChineseText() {
        XCTAssertEqual(Intent.parse("输入你好"), .type("你好"))
        XCTAssertEqual(Intent.parse("输入 hello world"), .type("hello world"))
        XCTAssertEqual(Intent.parse("打字 Draft 1"), .type("Draft 1"))
    }

    func testPrintIsNotParsedAsTyping() {
        XCTAssertEqual(Intent.parse("打印"), .click("打印"))
        if case .type = Intent.parse("打印") {
            XCTFail("打印 should click the Print control, not type 印")
        }
    }

    func testChineseTypeInKeepsPayloadSpaces() {
        XCTAssertEqual(Intent.parse("在搜索框输入 hello world"),
                       .typeIn("hello world", target: "搜索框", submit: false))
        XCTAssertEqual(Intent.parse("在 search field 里输入 Draft 1"),
                       .typeIn("Draft 1", target: "search field", submit: false))
    }

    func testChineseSequenceAndCorrection() {
        XCTAssertEqual(Intent.parse("点击保存然后点击打印"),
                       .sequence("Click 保存 then Click 打印"))
        XCTAssertEqual(Intent.parse("点击保存，其实点击打印"), .click("打印"))
        XCTAssertEqual(Intent.parse("点击保存 不对 打印"), .click("打印"))
    }

    func testUnmatchedChineseFallsBackToModel() {
        if case .point = Intent.parse("帮我查一下明天的天气") {
        } else {
            XCTFail("unparsed Chinese should reach the model path")
        }
    }
}
