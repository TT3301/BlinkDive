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
