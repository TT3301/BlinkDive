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

#if os(macOS)
extension CodexTests {
    @MainActor
    func testSignInRegistrationAndPlannerThroughCLI() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("codex")
        let script = #"""
        #!/bin/sh
        set -eu
        case "$1" in
          login)
            if [ "$#" -eq 1 ]; then touch "$0.ready"; else test -e "$0.ready"; fi ;;
          debug)
            echo '{"models":[{"slug":"selected","visibility":"list"}]}' ;;
          mcp)
            test "$2" = add && test "$3" = blinkdive && test "$4" = -- &&
            test "$5" = "/Applications/BlinkDive Preview.app/Contents/MacOS/BlinkDive" &&
            test "$6" = --mcp ;;
          exec)
            case "$*" in *"--model selected -") ;; *) exit 1 ;; esac
            case "$(cat)" in
              *'"labels":["Settings"]'*) text='{\"clicks\":[\"Settings\"],\"evidence\":\"Ready\"}' ;;
              *'"previous"'*) text='{\"answer\":\"Second\"}' ;;
              *) text='{\"answer\":\"First\"}' ;;
            esac
            echo "{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"$text\"}}"
            echo '{"type":"turn.completed"}' ;;
          *) exit 1 ;;
        esac
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let cli = CodexCLI(executable: executable, path: "/usr/bin:/bin")
        var signIns = 0
        let catalog = try await cli.connect { signIns += 1 }
        XCTAssertEqual(catalog, [CodexCLI.defaultModel, "selected"])
        _ = try await cli.connect { signIns += 1 }
        XCTAssertEqual(signIns, 1)
        try await cli.register(app: URL(fileURLWithPath: "/Applications/BlinkDive Preview.app/Contents/MacOS/BlinkDive"))
        let planner = Planner(codex: cli, model: "selected")
        let first = try await planner.answer("What is next?")
        XCTAssertEqual(first.answer, "First")
        let second = try await planner.answer("And then?", previous: first)
        XCTAssertEqual(second.answer, "Second")
        let label = Label("Settings", CGRect(x: 0, y: 0, width: 80, height: 24))
        let decision = try await planner.plan(goal: "Open settings", labels: [label])
        guard case .propose(let workflow) = decision else { return XCTFail("Expected a workflow") }
        XCTAssertEqual(workflow.clicks, ["Settings"])
        XCTAssertEqual(workflow.evidence, "Ready")
    }
}
#endif
