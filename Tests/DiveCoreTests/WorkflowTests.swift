import XCTest
@testable import DiveCore

final class WorkflowTests: XCTestCase {
    func testRevisionAfterDispatchPreservesOnlyUnsentSteps() throws {
        let plan = try Workflow(clicks: ["Settings", "Appearance", "Light"], evidence: "Light mode enabled")
        let remaining = try XCTUnwrap(plan.remainingCommand(after: 1))
        XCTAssertEqual(remaining, "Click Appearance then Click Light then verify Light mode enabled")
        let revised = try Workflow.parse(remaining.replacingOccurrences(of: "Light", with: "Dark"))
        XCTAssertEqual(revised.clicks, ["Appearance", "Dark"])
        XCTAssertEqual(revised.evidence, "Dark mode enabled")
        XCTAssertNil(plan.remainingCommand(after: 3))
        XCTAssertNil(try Workflow(clicks: ["Settings", "Save then Exit"]).remainingCommand(after: 1))
        XCTAssertNil(try Workflow(clicks: ["Settings", "Save actually Print"]).remainingCommand(after: 1))
    }

    private let settings = Label("Settings", CGRect(x: 10, y: 10, width: 40, height: 20))
    private let dark = Label("Dark", CGRect(x: 10, y: 50, width: 40, height: 20))
    private let proof = Label("Enabled", CGRect(x: 10, y: 80, width: 40, height: 20))

    func testNaturalCommandsAndCorrections() throws {
        let command = "Please open Settings, then choose Light, actually Dark then verify Enabled"
        XCTAssertEqual(Intent.parse(command), .sequence(String(command.dropFirst(7))))
        XCTAssertEqual(try Workflow.parse(command), try Workflow(clicks: ["Settings","Dark"], evidence: "Enabled"))
        XCTAssertEqual(Intent.parse("Could you click on Save"), .click("Save"))
        XCTAssertEqual(Intent.parse("Open Settings then select Dark actually stop"), .stop)
        XCTAssertEqual(Intent.parse("Click Save actually scroll down"), .scroll(up: false, amount: .lines(5)))
        XCTAssertEqual(Intent.parse("Type red then blue"), .type("red then blue"))
        XCTAssertThrowsError(try Workflow.parse("Open Settings then type Hello"))
        XCTAssertThrowsError(try Workflow.parse("Open Settings then click Settings"))
    }

    @MainActor
    func testTransitionAndFinalVerification() async throws {
        let plan = try Workflow(clicks: ["Settings", "Dark"], evidence: "Enabled")
        var events: [Label] = []
        var observations = [[dark], [], [dark], [dark], [proof], [proof]]
        let result = try await plan.run(first: settings, initial: [settings], observe: {
            XCTAssertFalse(observations.isEmpty)
            guard !observations.isEmpty else { throw WorkflowError.expired }
            return observations.removeFirst()
        }, click: { events.append($0) }, progress: { _ in })
        XCTAssertTrue(result.contains("Enabled"))
        XCTAssertEqual(events, [settings, dark])
        XCTAssertTrue(observations.isEmpty)
    }

    @MainActor
    func testFinalCheckRequiresTwoFreshReadsAfterConflict() async throws {
        let plan = try Workflow(clicks: ["Dark"], evidence: "Enabled")
        let stale = Label("Light", proof.rect, actionRole: "AXButton")
        for conflict in [[proof, stale], [proof, proof]] {
            var observations = [[proof], conflict, [proof], [proof]]
            var clicks = [Label]()
            _ = try await plan.run(first: dark, initial: [dark], observe: {
                guard !observations.isEmpty else { throw WorkflowError.expired }
                return observations.removeFirst()
            }, click: { clicks.append($0) }, progress: { _ in })
            XCTAssertTrue(observations.isEmpty)
            XCTAssertEqual(clicks, [dark])
        }
    }

    @MainActor
    func testRepeatedFinalConflictStopsWithoutReplayingClicks() async throws {
        let plan = try Workflow(clicks: ["Dark"], evidence: "Enabled")
        var clicks = [Label]()
        do {
            _ = try await plan.run(first: dark, initial: [dark], observe: { [self.proof, self.proof] },
                                   click: { clicks.append($0) }, progress: { _ in })
            XCTFail("Conflicting evidence accepted")
        } catch let error as WorkflowError {
            XCTAssertEqual(error, .ambiguous)
            XCTAssertEqual(clicks, [dark])
        }
    }

    @MainActor
    func testAlreadyVisibleOrAmbiguousEvidence() async throws {
        let plan = try Workflow(clicks: ["Settings", "Dark"])
        for initial in [[settings], [settings, dark]] {
            var events: [Label] = []
            do {
                _ = try await plan.run(first: settings, initial: initial, observe: { [self.dark, self.dark] },
                                       click: { events.append($0) }, progress: { _ in })
                XCTFail("Invalid transition accepted")
            } catch let error as WorkflowError {
                XCTAssertEqual(error, initial.count == 1 ? .ambiguous : .unchanged)
                XCTAssertEqual(events, initial.count == 1 ? [settings] : [])
            }
        }
    }

    @MainActor
    func testLaterStepsAndEvidenceAreRecheckedBeforeTheFirstClick() async throws {
        let plan = try Workflow(clicks: ["Settings", "Dark", "Apply"], evidence: "Enabled")
        let first = try plan.resolve(in: [settings])
        let apply = Label("Apply", dark.rect)
        for changed in [proof, apply] {
            var clicks = [Label]()
            do {
                _ = try await plan.run(first: first, initial: [settings, changed],
                                       observe: { throw WorkflowError.expired },
                                       click: { clicks.append($0) }, progress: { _ in })
                XCTFail("Expected the stale plan to stop")
            } catch let error as WorkflowError {
                XCTAssertEqual(error, .unchanged)
            }
            XCTAssertTrue(clicks.isEmpty)
        }
    }

    @MainActor
    func testInterruptDuringObservation() async throws {
        let plan = try Workflow(clicks: ["Settings", "Dark"])
        var events: [Label] = []
        let task = Task { @MainActor in
            try await plan.run(first: settings, initial: [settings], observe: {
                withUnsafeCurrentTask { $0?.cancel() }
                return [self.dark]
            }, click: { events.append($0) }, progress: { _ in })
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled sequence finished")
        } catch is CancellationError {
            XCTAssertEqual(events, [settings])
        }
    }

    func testUsageIsIndependentOfPlanValidity() {
        let response = Data(#"{"choices":[],"usage":{"prompt_tokens":100,"completion_tokens":0,"prompt_tokens_details":{"cached_tokens":60}}}"#.utf8)
        let usage = Planner.Usage(response: response)
        XCTAssertEqual(usage.prompt, 100)
        XCTAssertEqual(usage.completion, 0)
        XCTAssertEqual(usage.cached, 60)
        XCTAssertNil(Planner.Usage(response: nil).prompt)
        XCTAssertNil(Planner.Usage(response: Data("{}".utf8)).completion)
        let malformed = Data(#"{"usage":{"prompt_tokens":2,"completion_tokens":-1,"prompt_tokens_details":{"cached_tokens":3}}}"#.utf8)
        XCTAssertNil(Planner.Usage(response: malformed).cached)
        XCTAssertNil(Planner.Usage(response: malformed).completion)
    }

    func testLocalBridge() throws {
        func reply(_ content: String) throws -> Planner.Decision {
            let data = try JSONSerialization.data(withJSONObject: ["choices":[["message":["content":content]]]])
            return try Planner.decode(data, labels: [settings])
        }
        let plan = try Workflow(clicks: ["Settings","Dark"], evidence: "Enabled")
        XCTAssertEqual(try reply(#"{"clicks":["Settings","Dark"],"evidence":"Enabled"}"#), .propose(plan))
        XCTAssertEqual(try reply(#"{"question":"Which app?"}"#), .ask("Which app?"))
        XCTAssertThrowsError(try reply(#"{"clicks":["Other"],"evidence":"Enabled"}"#))
        XCTAssertThrowsError(try reply(#"{"clicks":["Settings"]}"#))
        XCTAssertThrowsError(try reply(#"{"clicks":["Settings"],"evidence":"Settings"}"#))
        XCTAssertThrowsError(try reply("invalid"))
        XCTAssertThrowsError(try reply(#"{"question":"  "}"#))
        XCTAssertThrowsError(try reply(#"{"question":"Which one?","evidence":"Success"}"#))
        let response = try JSONSerialization.data(withJSONObject: ["choices": [["message": [
            "content": #"{"clicks":["Settings"],"evidence":"Enabled"}"#
        ]]]])
        XCTAssertThrowsError(try Planner.decode(response, labels: [settings, proof]))
    }

    func testLocalGoalRequiresAnUnambiguousActionableControl() {
        let tab = Label("Drafts", dark.rect, actionRole: "AXRadioButton")
        let save = Label("Save", settings.rect, actionRole: "AXButton")
        let labels = [tab, save]
        XCTAssertEqual(LocalGoal.resolve("Open the Drafts section", in: labels), .found(tab))
        XCTAssertEqual(LocalGoal.resolve("Save the file", in: labels), .found(save))
        XCTAssertEqual(LocalGoal.resolve("Save the file as a PDF", in: labels), .missing)
        XCTAssertEqual(LocalGoal.resolve("Click Settings", in: [settings]), .missing)
        XCTAssertEqual(LocalGoal.resolve("Click Save", in: labels + [Label("Save", proof.rect)]), .ambiguous)
        XCTAssertEqual(LocalGoal.resolve("Open Drafts then choose Dark", in: labels), .missing)
        let ocr = Label("Save", save.rect.insetBy(dx: 2, dy: 2))
        let merged = Label.merge([ocr], [save])
        XCTAssertEqual(merged.first?.actionRole, "AXButton")
        XCTAssertEqual(merged.first?.rect, ocr.rect)
        XCTAssertFalse(save.sameLocation(as: Label("Save", save.rect, actionRole: "AXLink")))
    }

    func testSettingsPaneRequiresMatchingRoleAndUniqueName() {
        let pane = Label("Graphics", .zero, actionRole: "AXRadioButton")
        let button = Label("Graphics", .zero, actionRole: "AXButton")
        let literal = Label("Graphics Settings", .zero, actionRole: "AXButton")
        XCTAssertEqual(LocalGoal.evaluate("Show graphics settings", in: [pane]), .found(pane))
        XCTAssertEqual(LocalGoal.evaluate("Show graphics settings", in: [button]), .missing)
        XCTAssertEqual(LocalGoal.evaluate("Show graphics settings", in: [pane, literal]), .ambiguous)
        XCTAssertEqual(LocalGoal.evaluate("Open the Graphics tab for app preferences", in: [pane]), .found(pane))
        let goal = "Open the Graphics tab for Studio preferences"
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [pane]), .missing)
        let title = Label("Studio preferences", .zero, isStaticText: true)
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [pane, title]), .found(pane))
    }

    func testNaturalNavigationRequiresUniqueActionableText() {
        let home = Label("Home", settings.rect, actionRole: "AXTab")
        let summary = Label("Summary", dark.rect, actionRole: "AXTab")
        let copy = Label("Copy_Caption", proof.rect, actionRole: "AXButton")
        let screen = [home, summary, copy]
        XCTAssertEqual(LocalGoal.resolve("Go to the Home screen", in: screen), .found(home))
        XCTAssertEqual(LocalGoal.resolve("Show the Summary tab", in: screen), .found(summary))
        XCTAssertEqual(LocalGoal.resolve("Show me Summary", in: screen), .missing)
        XCTAssertEqual(LocalGoal.resolve("Copy the caption", in: screen), .found(copy))
        XCTAssertEqual(LocalGoal.resolve("Copy the caption to a file", in: screen), .missing)
        XCTAssertEqual(LocalGoal.resolve("Show Summary", in: screen + [Label("Show Summary", proof.rect)]),
                       .ambiguous)
    }

    @MainActor
    func testChangingLabelMustSettleBeforeDispatch() async throws {
        let plan = try Workflow(clicks: ["Settings", "Dark"])
        let moved = Label("Dark", dark.rect.offsetBy(dx: 120, dy: 0))
        var observations = [[dark], [moved], [moved]]
        var events = [Label]()
        _ = try await plan.run(first: settings, initial: [settings], observe: {
            guard !observations.isEmpty else { throw WorkflowError.expired }
            return observations.removeFirst()
        }, click: { events.append($0) }, progress: { _ in })
        XCTAssertTrue(observations.isEmpty)
        XCTAssertEqual(events, [settings, moved])
    }

    @MainActor
    func testTimeoutPreventsAnotherClick() async throws {
        let plan = try Workflow(clicks: ["Settings", "Dark"])
        var events = [Label]()
        do {
            _ = try await plan.run(first: settings, initial: [settings], observe: { [] },
                                   click: { events.append($0) }, progress: { _ in },
                                   transitionTimeout: .milliseconds(30))
            XCTFail("Missing transition accepted")
        } catch let error as WorkflowError {
            XCTAssertEqual(error, .expired)
            XCTAssertEqual(events, [settings])
        }
    }
}
