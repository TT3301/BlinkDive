import XCTest
@testable import DiveCore

final class GeminiLiveTests: XCTestCase {
    func testSetupNamesTheLiveModelAndDoesNotCarryAKey() throws {
        let setup = try JSONSerialization.jsonObject(with: GeminiLive.setup()) as? [String: Any]
        let body = setup?["setup"] as? [String: Any]
        XCTAssertEqual(body?["model"] as? String, "models/gemini-4-live")
        XCTAssertNotNil(body?["systemInstruction"])
        let tools = body?["tools"] as? [[String: Any]]
        let declarations = tools?.first?["functionDeclarations"] as? [[String: Any]]
        XCTAssertEqual(declarations?.compactMap { $0["name"] as? String },
                       ["click_control", "point_to_control", "scroll", "type_text", "stop_action"])
        XCTAssertNil(setup?["apiKey"])
        let frame = try JSONSerialization.jsonObject(with: GeminiLive.audioFrame(Data([1, 2, 3, 4]))) as? [String: Any]
        let audio = (frame?["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any]
        XCTAssertEqual(audio?["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertEqual(audio?["data"] as? String, Data([1, 2, 3, 4]).base64EncodedString())
        let video = try JSONSerialization.jsonObject(with: GeminiLive.videoFrame(Data([5, 6]))) as? [String: Any]
        let realtime = video?["realtimeInput"] as? [String: Any]
        let videoFrame = realtime?["video"] as? [String: Any]
        XCTAssertEqual(videoFrame?["mimeType"] as? String, "image/jpeg")
        XCTAssertEqual(videoFrame?["data"] as? String, Data([5, 6]).base64EncodedString())
    }

    func testOneEventKeepsEveryPartAndATurnBecomesAProposal() {
        let event = Data(#"""
        {"serverContent":{"inputTranscription":{"text":"Click Print"},"modelTurn":{"parts":[{"inlineData":{"data":"AAA="}},{"text":"Okay"}]},"turnComplete":true}}
        """#.utf8)
        let audio = GeminiLiveMessage.Kind.audio(data: Data([0, 0]), mimeType: "audio/pcm;rate=24000")
        XCTAssertEqual(GeminiLive.decode(event).map(\.kind), [
            .inputTranscript("Click Print"), audio, .outputTranscript("Okay"), .turnComplete
        ])
        var turn = GeminiLiveTurn()
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.inputTranscript("Click Print"))), .partial("Click Print"))
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.outputTranscript("Okay"))), .ignore)
        XCTAssertEqual(turn.receive(GeminiLiveMessage(audio)), .ignore)
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.turnComplete)), .final("Click Print"))
    }

    func testInterruptHoldsAndGoAwayFreezesWithoutASecondToolRun() {
        var turn = GeminiLiveTurn()
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.interrupted)), .hold)
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.goAway)), .freeze)
        let call = GeminiLiveMessage(.toolCall(id: "tool-9", name: "click", arguments: "{}"))
        XCTAssertEqual(turn.receive(call), .ignore)
        XCTAssertEqual(turn.receive(call), .duplicate)
        let packed = Data(#"""
        {"setupComplete":{},"goAway":{"timeLeft":"1s"},"toolCall":{"functionCalls":[{"id":"a","name":"click"},{"id":"a","name":"click"}]}}
        """#.utf8)
        XCTAssertEqual(GeminiLive.decode(packed).map(\.kind), [
            .setupComplete, .goAway,
            .toolCall(id: "a", name: "click", arguments: "{}"),
            .toolCall(id: "a", name: "click", arguments: "{}")
        ])
        XCTAssertTrue(GeminiLive.decode(Data("not-json".utf8)).isEmpty)
    }

    func testToolArgumentsAndResponseUseTheLiveWireFormat() throws {
        let event = Data(#"""
        {"toolCall":{"functionCalls":[{"id":"tool-1","name":"click_control","args":{"label":"Settings"}}]}}
        """#.utf8)
        XCTAssertEqual(GeminiLive.decode(event).map(\.kind), [
            .toolCall(id: "tool-1", name: "click_control", arguments: #"{"label":"Settings"}"#)
        ])
        let response = try JSONSerialization.jsonObject(
            with: GeminiLive.toolResponse(id: "tool-1", name: "click_control", status: "previewing", detail: "Validate locally")
        ) as? [String: Any]
        let replies = (response?["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]]
        XCTAssertEqual(replies?.count, 1)
        XCTAssertEqual(replies?.first?["id"] as? String, "tool-1")
        XCTAssertEqual(replies?.first?["name"] as? String, "click_control")
        let result = (replies?.first?["response"] as? [String: Any])?["result"] as? [String: Any]
        XCTAssertEqual(result?["status"] as? String, "previewing")
    }

    func testClientContentUsesTheLiveWireFormat() throws {
        let update = try JSONSerialization.jsonObject(
            with: GeminiLive.clientContent("Execution completed", turnComplete: true)
        ) as? [String: Any]
        let content = update?["clientContent"] as? [String: Any]
        let turns = content?["turns"] as? [[String: Any]]
        XCTAssertEqual(content?["turnComplete"] as? Bool, true)
        XCTAssertEqual(turns?.count, 1)
        XCTAssertEqual(turns?.first?["role"] as? String, "user")
        let parts = turns?.first?["parts"] as? [[String: Any]]
        XCTAssertEqual(parts?.first?["text"] as? String, "Execution completed")
    }
}
