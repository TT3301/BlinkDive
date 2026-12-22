import XCTest
@testable import DiveCore

final class ModelRuntimeProfileTests: XCTestCase {
    func testLayaUsesTypedChoiceAndAShortTimeout() {
        let profile = ModelRuntimeProfile.resolve(model: "convaiinnovations/laya", api: .laya)
        XCTAssertEqual(profile.family, .laya)
        XCTAssertTrue(profile.usesTypedChoice)
        XCTAssertFalse(profile.sendsScreenshot)
        XCTAssertFalse(profile.supportsConversation)
        XCTAssertEqual(profile.requestTimeout, 8)
        XCTAssertGreaterThan(profile.maxAutonomousSteps, 16)
    }

    func testCompactQwenVisionUsesASmallerTokenBudget() {
        let compact = ModelRuntimeProfile.resolve(model: "Qwen/Qwen3-VL-4B-Instruct", api: .chat)
        let balanced = ModelRuntimeProfile.resolve(model: "Qwen/Qwen3-VL-8B-Instruct-FP8", api: .chat)
        XCTAssertEqual(compact.family, .qwenVision)
        XCTAssertLessThan(compact.maxTokens, balanced.maxTokens)
        XCTAssertLessThan(compact.requestTimeout, 60)
    }

    func testLayaMapsAConfidentControlChoice() throws {
        let data = Data(#"{"answers":{"target":{"type":"choice","choice":"c0","confidence":0.91,"probabilities":{"c0":0.91,"none":0.09},"route":"auto"}}}"#.utf8)
        let reply = try LayaChoice.reply(data, candidates: ["New Document"], goal: "Start a blank document")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: String])
        XCTAssertEqual(object["target"], "New Document")
    }

    func testLayaReviewRouteAsksInsteadOfClicking() throws {
        let data = Data(#"{"answers":{"target":{"type":"choice","choice":"c0","confidence":0.91,"probabilities":{"c0":0.91,"none":0.09},"route":"review"}}}"#.utf8)
        let reply = try LayaChoice.reply(data, candidates: ["New Document"], goal: "Start a blank document")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: String])
        XCTAssertEqual(object["question"], "Which control do you mean?")
    }

    func testLayaDesktopChoiceBecomesAClick() throws {
        let data = Data(#"{"answers":{"next":{"type":"choice","choice":"click:2","confidence":0.88,"route":"auto"}}}"#.utf8)
        let action = try LayaChoice.desktopAction(data, criteria: ["click:2"])
        XCTAssertEqual(action.action, "click")
        XCTAssertEqual(action.id, 2)
    }
}
