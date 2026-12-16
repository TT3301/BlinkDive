import XCTest
@testable import BlinkDiveMobileCore

final class OceanLiveTests: XCTestCase {
    func testCorrectionAndLocalMapAlias() {
        var turn = SpokenRequest()
        XCTAssertEqual(turn.receive("搜索北京，不对，搜索上海"), .command("搜索上海"))
        XCTAssertEqual(turn.receive("搜索北京"), .waiting)
        XCTAssertEqual(PhoneAction("帮我在地图上找附近的咖啡店"), .maps("附近的咖啡店"))
        XCTAssertEqual(turn.receive("停止任务"), .stop)
    }

    func testVoiceCanDifferFromInterface() {
        XCTAssertEqual(LiveLanguage.french.locale(interface: .simplified).identifier, "fr-FR")
        XCTAssertTrue(LiveLanguage.interface.instruction(interface: .simplified).contains("Simplified"))
        XCTAssertEqual(LiveLanguage.allCases.count, 9)
    }

    func testNoiseTailIsNotASpokenInterruption() {
        var gate = LiveOnset()
        for _ in 1...20 { XCTAssertFalse(gate.sample(level: 0.6, duration: 0.02)) }
        for _ in 1...12 { XCTAssertFalse(gate.sample(level: 0.01, duration: 0.02)) }
        XCTAssertFalse(gate.sample(level: 0.9, duration: 0.02))
        XCTAssertFalse(gate.sample(level: 0.01, duration: 0.02))
        XCTAssertFalse(gate.sample(level: .nan, duration: 0.02))
        for _ in 1...5 { XCTAssertFalse(gate.sample(level: 0.28, duration: 0.02)) }
        XCTAssertTrue(gate.sample(level: 0.28, duration: 0.02))
        XCTAssertFalse(gate.sample(level: 0.5, duration: 0.02))
    }

    func testReminderIsAnExplicitTitleOnlyCommand() {
        XCTAssertEqual(PersonalRequest.reminder("新建提醒事项 买牛奶"), "买牛奶")
        XCTAssertEqual(PersonalRequest.reminder("Add reminder Buy milk"), "Buy milk")
        XCTAssertNil(PersonalRequest.reminder("What is a reminder?"))
        XCTAssertNil(PersonalRequest.reminder("新建提醒事项"))
    }

    func testBatchedWithoutScreenshots() throws {
        let plan = try XCTUnwrap(PhonePlan.local("打开设置，点击通用，点击关于本机，验证型号名称"))
        XCTAssertEqual(plan.steps.count, 3)
        XCTAssertEqual(plan.steps.first?.value, "com.apple.Preferences")
        XCTAssertEqual(plan.expected, "型号名称")
        XCTAssertEqual(try JSONDecoder().decode(PhonePlan.self, from: JSONEncoder().encode(plan)), plan)
        XCTAssertNotNil(PhonePlan.local("Check iOS version"))
        XCTAssertNotNil(PhonePlan.local("查看系統版本"))
        XCTAssertEqual(PhonePlan.stripped("手机任务，查看系统版本"), "查看系统版本")
    }

    func testInvalidPlansNeverDispatch() {
        XCTAssertNil(PhonePlan.local("Open Notes, tap Add"))
        XCTAssertNil(PhonePlan.local("Open Notes, verify Draft, tap Add"))
        XCTAssertNil(PhonePlan.local("tap Add, verify Title"))
        XCTAssertThrowsError(try PhonePlan.decode(#"{"steps":[{"kind":"unknown","value":"X"}],"expected":"X"}"#))
        XCTAssertThrowsError(try PhonePlan(steps: [.init(.launch, "A"), .init(.type, "text")], expected: "ok"))
        XCTAssertThrowsError(try PhonePlan(steps: [.init(.launch, "A"), .init(.tap, "x\ny")], expected: "ok"))
        XCTAssertThrowsError(try PhonePlan(steps: [.init(.launch, "A"), .init(.launch, "B")], expected: "ok"))
    }

}

extension OceanLiveTests {
    func testExactBrowserTapWithRenderedOutcome() throws {
        let target = WebElement(id: "e1", tag: "button", role: "button", label: "展开")
        let plan = try XCTUnwrap(BrowserAgentPlanner.localTap(for: "点击展开，验证详细说明。", elements: [target]))
        XCTAssertEqual(plan.expectedText, "详细说明")
        XCTAssertEqual(plan.steps, [.tap(elementID: "e1", label: "展开", snapshot: .init(element: target))])
        XCTAssertFalse(plan.requiresExtraApproval)
        XCTAssertNil(try BrowserAgentPlanner.localTap(for: "Summarize this", elements: [target]))
        XCTAssertThrowsError(try BrowserAgentPlanner.localTap(for: "点击展开，验证", elements: [target]))
        XCTAssertThrowsError(try BrowserAgentPlanner.localTap(for: "点击展开，验证文字", elements: []))
        XCTAssertThrowsError(try BrowserAgentPlanner.localTap(for: "点击展开", elements: [target, target]))
    }

    func testLocalBrowserTapRetainsPrivacyAndReview() throws {
        let pin = WebElement(id: "e1", tag: "input", role: "textbox", label: "验证码", inputType: "text")
        XCTAssertThrowsError(try BrowserAgentPlanner.localTap(for: "点击验证码", elements: [pin]))
        for (text, command) in [("Delete", "Tap delete then verify Removed"), ("删除", "点击删除，验证成功")] {
            let item = WebElement(id: "e2", tag: "button", role: "button", label: text)
            let plan = try XCTUnwrap(BrowserAgentPlanner.localTap(for: command, elements: [item]))
            XCTAssertTrue(plan.requiresExtraApproval)
            XCTAssertNotNil(plan.expectedText)
        }
    }
}

extension OceanLiveTests {
    func testReceiptStaysInLocalConversationAndCannotBeReplayed() throws {
        var engine = VoiceTurnEngine()
        _ = engine.submitTyped("phone: Check iOS version")
        let id = try XCTUnwrap(engine.messages.last?.id)
        engine.awaitLocalReview()
        engine.recordLocalReceipt(for: id, text: "iOS Version = 27.3", badge: "iPhone", failed: false)
        engine.recordLocalReceipt(for: id, text: "Late receipt", badge: "iPhone", failed: false)
        XCTAssertEqual(engine.messages.last?.text, "iOS Version = 27.3")
        XCTAssertNil(engine.previousExchange)
        _ = engine.submitTyped("New question")
        engine.awaitLocalReview()
        engine.recordLocalReceipt(for: id, text: "Old receipt", badge: "iPhone", failed: true)
        XCTAssertEqual(engine.messages.last?.text, "New question")
        XCTAssertNil(engine.failedQuestion)
    }
}
