import Foundation
import XCTest
@testable import BlinkDiveMobileCore

final class DeviceChannelTests: XCTestCase {
    private static let good = DeviceReceipt(count: 3, label: "iOS 版本", value: "26.5", returned: true)

    func testRealLoopbackRoundTripAndOrderedActions() async throws {
        let listener = try DeviceListener(interrupted: { false })
        let service = Task.detached {
            var steps: [Int] = []
            let proof = try listener.receive(plan: .verification, owner: "test.owner") { steps.append($0) }
            return (proof, steps)
        }
        let fresh = try XCTUnwrap(DeviceTicket(listener.ticket.text))
        let client = try RunnerChannel(ticket: fresh)
        XCTAssertEqual(client.order.owner, "test.owner")
        XCTAssertEqual(client.order.plan, .verification)
        XCTAssertThrowsError(try client.authorize(1))
        for number in 0...2 { try client.authorize(number) }
        XCTAssertThrowsError(try client.authorize(2))
        try client.finish(Self.good)
        let (receipt, sequence) = try await service.value
        XCTAssertEqual(receipt, Self.good)
        XCTAssertEqual(sequence, [0, 1, 2])
    }

    func testWrongRunnerGetsNoOrder() async throws {
        let listener = try DeviceListener(interrupted: { false })
        let service = Task.detached {
            try listener.receive(plan: .verification, owner: "test.owner") { _ in XCTFail() }
        }
        XCTAssertThrowsError(try RunnerChannel(ticket: DeviceTicket(port: listener.ticket.port)))
        do { _ = try await service.value; XCTFail() }
        catch { XCTAssertEqual(error as? PhoneIssue, .untrusted) }
    }

    func testPrematureSuccessRejected() async throws {
        let listener = try DeviceListener(interrupted: { false })
        let service = Task.detached {
            try listener.receive(plan: .verification, owner: "test.owner") { _ in }
        }
        let client = try RunnerChannel(ticket: listener.ticket)
        try client.authorize(0)
        try client.finish(Self.good)
        do { _ = try await service.value; XCTFail() }
        catch { XCTAssertEqual(error as? PhoneIssue, .rejected) }
    }

    func testCancelledListenerDoesNotWaitForRunner() throws {
        let listener = try DeviceListener(interrupted: { true })
        XCTAssertThrowsError(try listener.receive(plan: .verification, owner: "test.owner") { _ in XCTFail() }) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testEvidenceMustNameTheFieldAndReadItsValue() {
        let plan = PhonePlan.verification
        XCTAssertTrue(Self.good.verifies(plan))
        for receipt in [
            DeviceReceipt(count: 3, label: "iOS Version", value: "", returned: true),
            DeviceReceipt(count: 3, label: "Model Name", value: "26.5", returned: true),
            DeviceReceipt(count: 3, label: "iOS Version", value: "26.5", returned: true, fault: "cancelled"),
            DeviceReceipt(count: 2, label: "iOS Version", value: "26.5", returned: true)
        ] { XCTAssertFalse(receipt.verifies(plan)) }
    }

    func testOfflineInputOnlyWithExplicitField() throws {
        let order = try XCTUnwrap(PhonePlan.local("打开备忘录，点击搜索，输入 搜索=周末计划，验证周末计划"))
        XCTAssertEqual(order.steps.last, .init(.type, "周末计划", field: "搜索"))
        XCTAssertEqual(PhonePlan.local("Open Notes, type Search: weekend trip, verify Matches")?.steps.last,
                       .init(.type, "weekend trip", field: "Search"))
        XCTAssertNil(PhonePlan.local("打开备忘录，输入 周末，验证结果"))
        XCTAssertNil(PhonePlan.local("Open Notes, type =weekend, verify Matches"))
    }

    func testModelNameNeedsAValue() throws {
        let check = try XCTUnwrap(PhonePlan.local("打开设置，点击通用，点击关于本机，验证型号名称"))
        XCTAssertFalse(DeviceReceipt(count: 3, label: "Model Name", value: "", returned: true).verifies(check))
        XCTAssertTrue(DeviceReceipt(count: 3, label: "Model Name", value: "iPhone 17", returned: true).verifies(check))
    }

    func testInvalidTicketAndUnreviewableInputs() throws {
        XCTAssertNil(DeviceTicket("9000|abc|def"))
        XCTAssertNil(DeviceTicket("1|\(UUID())|\(UUID())"))
        XCTAssertNil(PhonePlan.local("Open unknown, tap Show, verify Result"))
        let invalid = #"{"steps":[{"kind":"tap","value":"General"}],"expected":"iOS Version"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(PhonePlan.self, from: Data(invalid.utf8)))
    }
}

final class PhoneSceneTests: XCTestCase {
    func testSanitizesAndNormalizesVisibleControl() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let frame = CGRect(x: 100, y: 200, width: 200, height: 44)
        let element = PhoneScene.sanitized(kind: "button", label: "  General   Settings  ", frame: frame, in: bounds)
        XCTAssertEqual(element?.kind, "button")
        XCTAssertEqual(element?.label, "General Settings")
        XCTAssertEqual(element?.x, 500)
        XCTAssertEqual(element?.y, 278)
        XCTAssertEqual(element?.width, 500)
        XCTAssertEqual(element?.height, 55)
    }

    func testRejectsEmptyControlAndOutOfBoundsText() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        XCTAssertNil(PhoneScene.sanitized(kind: "button", label: " \n ", frame: CGRect(x: 0, y: 0, width: 10, height: 10), in: bounds))
        XCTAssertNil(PhoneScene.sanitized(kind: "button", label: "General", frame: .zero, in: bounds))
        XCTAssertNil(PhoneScene.sanitized(kind: "button", label: "General", frame: CGRect(x: 500, y: 0, width: 10, height: 10), in: bounds))
    }

    func testPromptIsBoundedAndDoesNotUseAbsoluteScreenPoints() {
        let scene = PhoneScene(elements: [
            PhoneScene.Element(kind: "button", label: "General", x: 500, y: 300, width: 900, height: 55)
        ], truncated: false)
        XCTAssertTrue(scene.prompt.contains("1000x1000"))
        XCTAssertTrue(scene.prompt.contains("button \"General\" at 500,300"))
    }
}

final class PhoneCorrectionPromptTests: XCTestCase {
    func testPromptIncludesApprovedPlanProgressAndVisibleControls() throws {
        let plan = try PhonePlan(steps: [.init(.launch, "com.apple.Preferences"), .init(.tap, "General")], expected: "About")
        let scene = PhoneScene(elements: [
            .init(kind: "cell", label: "General", x: 500, y: 300, width: 900, height: 55)
        ], truncated: false)
        let prompt = PhonePlan.correctionPrompt(original: "Check iOS version", failed: plan, completed: 1, scene: scene)
        XCTAssertTrue(prompt.contains("Check iOS version"))
        XCTAssertTrue(prompt.contains("com.apple.Preferences"))
        XCTAssertTrue(prompt.contains("completing 1 of 2"))
        XCTAssertTrue(prompt.contains("cell \"General\" at 500,300"))
        XCTAssertTrue(prompt.contains("must launch the same app bundle first"))
    }
}

final class PhoneLaunchPlanTests: XCTestCase {
    func testKnownSystemAppLaunchIsLocalAndVerifiable() throws {
        for (phrase, bundle, title) in [
            ("Open Notes", "com.apple.mobilenotes", "Notes"),
            ("打开地图", "com.apple.Maps", "Maps"),
            ("open app store", "com.apple.AppStore", "App Store")
        ] {
            let plan = try XCTUnwrap(PhonePlan.local(phrase))
            XCTAssertEqual(plan.steps.map(\.kind), [.launch])
            XCTAssertEqual(plan.steps.first?.value, bundle)
            XCTAssertEqual(plan.expected, title)
            XCTAssertTrue(DeviceReceipt(count: 1, label: title, value: "", returned: true).verifies(plan))
        }
    }

    func testSettingsLaunchUsesVisibleGeneralProof() throws {
        let plan = try XCTUnwrap(PhonePlan.local("Open Settings"))
        XCTAssertEqual(plan.steps.first?.value, "com.apple.Preferences")
        XCTAssertEqual(plan.expected, "Settings")
        XCTAssertTrue(DeviceReceipt(count: 1, label: "Settings", value: "", returned: true).verifies(plan))
    }
}

final class DeviceReceiptDiagnosticsTests: XCTestCase {
    func testSceneAndStepTimingsSurviveLocalChannelEncoding() throws {
        let scene = PhoneScene(elements: [
            .init(kind: "cell", label: "General", x: 500, y: 300, width: 900, height: 55)
        ], truncated: true)
        let receipt = DeviceReceipt(count: 2, label: "About", value: "", returned: false,
                                    fault: "missing", scene: scene, stepMilliseconds: [420, 311])
        let data = try JSONEncoder().encode(receipt)
        let decoded = try JSONDecoder().decode(DeviceReceipt.self, from: data)
        XCTAssertEqual(decoded.scene, scene)
        XCTAssertEqual(decoded.stepMilliseconds, [420, 311])
        XCTAssertLessThan(data.count, 4096)
    }
}

final class PhoneGesturePlanTests: XCTestCase {
    func testSwipeAndWaitAreValidated() throws {
        XCTAssertNotNil(PhonePlan.local("Open Notes, swipe down, wait 1 second, verify Notes"))
        XCTAssertNil(PhonePlan.local("Open Notes, swipe sideways, verify Notes"))
        XCTAssertNil(PhonePlan.local("Open Notes, wait 20 seconds, verify Notes"))
        XCTAssertThrowsError(try PhonePlan(steps: [.init(.launch, "com.apple.mobilenotes"), .init(.swipe, "diagonal")], expected: "Notes"))
    }

    func testOnlyFirstStepCanLaunch() {
        XCTAssertThrowsError(try PhonePlan(steps: [.init(.wait, "100"), .init(.launch, "com.apple.mobilenotes")], expected: "Notes"))
    }
}

final class PhoneCoordinatePlanTests: XCTestCase {
    func testCoordinateTapRequiresNormalizedPoint() throws {
        let plan = try PhonePlan(steps: [.init(.launch, "com.apple.mobilenotes"),
                                         .init(.tap_at, "New Note", x: 500, y: 900)], expected: "New Note")
        XCTAssertEqual(plan.steps[1].x, 500)
        XCTAssertThrowsError(try PhonePlan(steps: [.init(.launch, "com.apple.mobilenotes"),
                                                   .init(.tap_at, "New Note", x: 1001, y: 900)], expected: "New Note"))
        XCTAssertThrowsError(try PhonePlan(steps: [.init(.launch, "com.apple.mobilenotes"),
                                                   .init(.tap, "New Note", x: 500, y: 900)], expected: "New Note"))
    }

    func testCoordinateTapSurvivesJSON() throws {
        let json = #"{"steps":[{"kind":"launch","value":"com.apple.mobilenotes"},{"kind":"tap_at","value":"New Note","x":500,"y":900}],"expected":"New Note"}"#
        let plan = try PhonePlan.decode(json)
        XCTAssertEqual(plan.steps[1].kind, .tap_at)
        XCTAssertEqual(plan.steps[1].x, 500)
        XCTAssertEqual(plan.steps[1].y, 900)
    }
}
