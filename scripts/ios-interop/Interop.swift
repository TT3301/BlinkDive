// Optional test adapter, compiled only in a disposable copy of the external test suite.
import XCTest
@testable import PokiCore

private struct LocalTestWire: PhoneTransport {
    let core: PokiCore
    func exchange(_ packet: PhonePacket) async throws -> PhonePacket {
        var headers = [String: String]()
        if let id = packet.session { headers["mcp-session-id"] = id }
        let request = RelayRequest(id: "test", method: packet.method, headers: headers,
                                   body: String(decoding: packet.body, as: UTF8.self))
        let result = await core.handle(request)
        guard (200..<300).contains(result.status) else { throw PhoneIssue.rejected }
        return PhonePacket(session: result.headers["mcp-session-id"], body: Data(result.body.utf8))
    }
    func close() {}
}

extension PathTests {
    func testBlinkDiveReceipt() async throws {
        let (core, _, app) = core(RoutineStore(url: nil))
        app.go(0)
        let session = PhoneSession(transport: LocalTestWire(core: core))
        let plan = try XCTUnwrap(PhonePlan.local("Check iOS version"))
        let answer = try await session.run(plan)
        XCTAssertEqual(answer.evidence, "iOS Version = 27.3")
        XCTAssertEqual(answer.extraReads, 0)
        XCTAssertFalse(answer.returned) // The fixture begins in Settings, never in BlinkDive.
        XCTAssertEqual(app.tapped.value, ["General", "About"])
    }

    func testBlinkDiveBatchComparison() async throws {
        let plan = try XCTUnwrap(PhonePlan.local("Check iOS version"))
        let encoded = try JSONSerialization.data(withJSONObject: plan.actionArguments)
        let args = try JSON.parse(String(decoding: encoded, as: UTF8.self))
        var batched = [Double](), separate = [Double]()
        for round in 0..<21 {
            for grouped in (round % 2 == 0 ? [true, false] : [false, true]) {
                let (core, _, app) = core(RoutineStore(url: nil))
                app.go(0)
                let start = ProcessInfo.processInfo.systemUptime
                var response = ""
                if grouped {
                    let end = await core.call("do", args)
                    XCTAssertFalse(end.isError)
                    response = end.text
                } else {
                    for (action, value) in [("launch", "com.apple.Preferences"), ("tap", "General"), ("tap", "About")] {
                        let a: JSON = action == "launch" ? ["launch": .string(value)] :
                            ["path": ["steps": [["tap": .string(value)]]]]
                        let result = await core.call("do", ["actions": [a], "full": true, "picture": false,
                                                           "intent": "read the iOS version"])
                        XCTAssertFalse(result.isError)
                        response = result.text
                    }
                }
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                XCTAssertEqual(app.tapped.value, ["General", "About"])
                XCTAssertEqual(PhoneSession.evidence(response, expected: plan.expected), "iOS Version = 27.3")
                if round > 0 {
                    if grouped { batched.append(ms) } else { separate.append(ms) }
                }
            }
        }
        for (label, series) in [("batched", batched.sorted()), ("separate", separate.sorted())] {
            print(label, "simulated ms", series, "p50", (series[9] + series[10]) / 2, "p95", series[18])
        }
    }
}
