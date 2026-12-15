import XCTest
@testable import DiveCore

final class CodexTests: XCTestCase {
    func testOnlyCompletedTextTurnsReachThePlanner() throws {
        let item = #"{"type":"item.completed","item":{"type":"agent_message","text":"{\"answer\":\"Ready\"}"}}"#
        let done = #"{"type":"turn.completed","usage":{"input_tokens":42,"output_tokens":9,"cached_input_tokens":12}}"#
        let data = try CodexCLI.reply(Data((item + "\n" + done).utf8))
        let planner = try Planner(model: "test", api: .adapter, endpoint: ModelAPI.adapter.defaultEndpoint)
        XCTAssertEqual(try planner.decodeAnswer(data), "Ready")
        let usage = Planner.Usage(response: data, api: .adapter)
        XCTAssertEqual(usage.prompt, 42)
        XCTAssertEqual(usage.completion, 9)
        XCTAssertEqual(usage.cached, 12)
        XCTAssertThrowsError(try CodexCLI.reply(Data(item.utf8)))
        let tool = item.replacingOccurrences(of: "agent_message", with: "command_execution")
        XCTAssertThrowsError(try CodexCLI.reply(Data((tool + "\n" + done).utf8)))
    }
}
