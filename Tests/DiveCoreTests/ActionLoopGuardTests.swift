import XCTest
@testable import DiveCore

final class ActionLoopGuardTests: XCTestCase {
    func testStopsAfterRepeatingTheSameClick() {
        var guardrail = ActionLoopGuard()
        XCTAssertFalse(guardrail.record(actionKey: "click:256gb", changed: false))
        XCTAssertTrue(guardrail.shouldSkipRepeat(actionKey: "click:256gb", alreadySelected: false))
        XCTAssertTrue(guardrail.record(actionKey: "click:256gb", changed: false))
    }

    func testAlreadySelectedOptionIsSkipped() {
        var guardrail = ActionLoopGuard()
        XCTAssertTrue(guardrail.shouldSkipRepeat(actionKey: "click:blue", alreadySelected: true))
    }

    func testProgressResetsTheNoChangeCounter() {
        var guardrail = ActionLoopGuard()
        XCTAssertFalse(guardrail.record(actionKey: "click:256gb", changed: true))
        XCTAssertFalse(guardrail.record(actionKey: "click:blue", changed: true))
        XCTAssertEqual(guardrail.noChange, 0)
    }

    func testSameLabelCanBeClickedAgainAfterThePageChanges() {
        var guardrail = ActionLoopGuard()
        XCTAssertFalse(guardrail.record(actionKey: "click:continue", changed: true))
        XCTAssertFalse(guardrail.shouldSkipRepeat(actionKey: "click:continue", alreadySelected: false))
    }
}
