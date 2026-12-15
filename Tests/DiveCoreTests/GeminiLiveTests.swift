import XCTest
@testable import DiveCore

final class GeminiLiveTests: XCTestCase {
    func testSetupNamesTheLiveModelAndDoesNotCarryAKey() throws {
        let setup = try JSONSerialization.jsonObject(with: GeminiLive.setup()) as? [String: Any]
        let body = setup?["setup"] as? [String: Any]
        XCTAssertEqual(body?["model"] as? String, "models/gemini-4-live")
        XCTAssertNil(setup?["apiKey"])
        let frame = try JSONSerialization.jsonObject(with: GeminiLive.audioFrame(Data([1, 2, 3, 4]))) as? [String: Any]
        let audio = (frame?["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any]
        XCTAssertEqual(audio?["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertEqual(audio?["data"] as? String, Data([1, 2, 3, 4]).base64EncodedString())
    }

    func testOneEventKeepsEveryPartAndATurnBecomesAProposal() {
        let event = Data(#"""
        {"serverContent":{"inputTranscription":{"text":"Click Print"},"modelTurn":{"parts":[{"inlineData":{"data":"AAA="}},{"text":"Okay"}]},"turnComplete":true}}
        """#.utf8)
        XCTAssertEqual(GeminiLive.decode(event).map(\.kind), [
            .inputTranscript("Click Print"), .audio, .outputTranscript("Okay"), .turnComplete
        ])
        var turn = GeminiLiveTurn()
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.inputTranscript("Click Print"))), .partial("Click Print"))
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.outputTranscript("Okay"))), .ignore)
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.audio)), .ignore)
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.turnComplete)), .final("Click Print"))
    }

    func testInterruptHoldsAndGoAwayFreezesWithoutASecondToolRun() {
        var turn = GeminiLiveTurn()
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.interrupted)), .hold)
        XCTAssertEqual(turn.receive(GeminiLiveMessage(.goAway)), .freeze)
        let call = GeminiLiveMessage(.toolCall(id: "tool-9", name: "click"))
        XCTAssertEqual(turn.receive(call), .ignore)
        XCTAssertEqual(turn.receive(call), .duplicate)
        let packed = Data(#"""
        {"setupComplete":{},"goAway":{"timeLeft":"1s"},"toolCall":{"functionCalls":[{"id":"a","name":"click"},{"id":"a","name":"click"}]}}
        """#.utf8)
        XCTAssertEqual(GeminiLive.decode(packed).map(\.kind), [
            .setupComplete, .goAway, .toolCall(id: "a", name: "click"), .toolCall(id: "a", name: "click")
        ])
        XCTAssertTrue(GeminiLive.decode(Data("not-json".utf8)).isEmpty)
    }
}
