import XCTest
@testable import DiveCore

final class LayaChoiceTests: XCTestCase {
    private func response(_ choice: String, fields: String = #""confidence":0.93"#) -> Data {
        Data(#"{"answers":{"next":{"type":"choice","choice":"\#(choice)",\#(fields)}}}"#.utf8)
    }

    func testDesktopAcceptsOnlyActionsOfferedForThisSnapshot() throws {
        let controls = (1...49).map {
            Planner.DesktopControlSummary(id: $0, text: "Button \($0)", role: "Button", selected: $0 == 2)
        }
        let context = Planner.DesktopAgentContext(
            goal: "開啟 App24", frontmostApp: "Example", openWindows: [],
            installedApps: (1...25).map { "App\($0)" }, controls: controls, history: [])
        let request = LayaChoice.desktopRequest(model: "convaiinnovations/laya", context: context)
        XCTAssertEqual(request.body["lang_guess"] as? String, "zh")
        let questions = try XCTUnwrap(request.body["questions"] as? [String: [String: Any]])
        let criteria = try XCTUnwrap(questions["next"]?["criteria"] as? [String: String])
        XCTAssertEqual(request.criteria, Set(criteria.keys))
        XCTAssertEqual(try LayaChoice.desktopAction(response("click:48"), criteria: request.criteria).id, 48)
        XCTAssertEqual(try LayaChoice.desktopAction(response("launch:App24"), criteria: request.criteria).app, "App24")
        for choice in ["click:0", "click:2", "click:49", "launch:App25", "launch:Unlisted"] {
            XCTAssertThrowsError(try LayaChoice.desktopAction(response(choice), criteria: request.criteria))
        }
    }

    func testUncertainDecisionsAskEvenWithAHighConfidenceField() throws {
        for fields in [
            #""confidence":0.5"#,
            #""route":"REVIEW","confidence":0.99"#,
            #""abstain":true,"confidence":0.99"#,
            #""probabilities":{"click:1":0.4379,"click:2":0.2172,"done":0.3182,"ask":0.0267},"confidence":0.98"#
        ] {
            let action = try LayaChoice.desktopAction(response("click:1", fields: fields),
                                                       criteria: ["click:1", "click:2", "done", "ask"])
            XCTAssertEqual(action.action, "ask")
            XCTAssertNil(action.id)
        }
    }

    func testInvalidDistributionsNeverAuthorizeActions() {
        for fields in [
            #""confidence":true"#,
            #""confidence":1.2"#,
            #""probabilities":{"click:1":0.85,"ask":0.8}"#,
            #""probabilities":{"click:1":0.85,"click:9":0.15}"#,
            #""probabilities":{"click:1":1.1,"ask":-0.1}"#,
            #""probabilities":{"click:1":0.2,"ask":0.8}"#,
            #""probabilities":{"ask":1},"confidence":0.99"#
        ] {
            XCTAssertThrowsError(try LayaChoice.desktopAction(response("click:1", fields: fields),
                                                               criteria: ["click:1", "ask"]))
        }
    }

    func testL4SelectedProbabilityOverridesOverallConfidence() throws {
        let data = Data(#"{"answers":{"target":{"type":"choice","choice":"c0","probabilities":{"c0":0.7073,"none":0.0755,"c1":0.2172},"confidence":0.2976,"answer_confidence":0.7073}}}"#.utf8)
        let reply = try LayaChoice.reply(data, candidates: ["Save", "Cancel"], goal: "Select Save")
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: reply), ["target": "Save"])
    }
}
