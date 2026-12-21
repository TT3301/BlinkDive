import XCTest
@testable import DiveCore

final class StreamingClausesTests: XCTestCase {
    func testEnglishThenSplitsAndCommitsFirstClauseWhileSpeaking() {
        let spoken = "Open Chrome then open apple.com"
        let split = StreamingClauses.split(spoken)
        XCTAssertEqual(split, ["Open Chrome", "open apple.com"])
        let partial = StreamingClauses.extractReady("Open Chrome then", isFinal: false, dispatchedCores: [])
        XCTAssertEqual(partial.ready, ["Open Chrome"])
        XCTAssertEqual(partial.pendingTail, "")
        let mid = StreamingClauses.extractReady("Open Chrome then open", isFinal: false, dispatchedCores: ["openchrome"])
        XCTAssertTrue(mid.ready.isEmpty)
        XCTAssertEqual(mid.pendingTail, "open")
    }

    func testChineseThenStartsChromeBeforeTheURLIsFinished() {
        let first = StreamingClauses.extractReady("打开chrome然后", isFinal: false, dispatchedCores: [])
        XCTAssertEqual(first.ready, ["打开chrome"])
        let later = StreamingClauses.extractReady(
            "打开chrome然后打开apple.com",
            isFinal: true,
            dispatchedCores: [StreamingClauses.coreKey("打开chrome")]
        )
        XCTAssertEqual(later.ready, ["打开apple.com"])
    }

    func testDoesNotSplitLiteralTyping() {
        XCTAssertEqual(StreamingClauses.split("Type hello then goodbye"), ["Type hello then goodbye"])
        XCTAssertEqual(StreamingClauses.split("输入你好，世界"), ["输入你好，世界"])
    }

    func testAskPayloadIsNotSplitIntoActions() {
        XCTAssertEqual(
            StreamingClauses.split("Ask how to open Chrome and then open Safari"),
            ["Ask how to open Chrome and then open Safari"]
        )
    }

    func testSingleFinishedClauseCanStartBeforeSpeechEnds() {
        XCTAssertEqual(StreamingClauses.readyTail("打开chrome"), "打开chrome")
        XCTAssertEqual(StreamingClauses.readyTail("Open Chrome"), "Open Chrome")
        XCTAssertNil(StreamingClauses.readyTail("打开"))
        XCTAssertNil(StreamingClauses.readyTail("Open Chrome then"))
        XCTAssertNil(StreamingClauses.readyTail("打开chrome然后打开apple.com"))
    }

    func testLongerRevisionOfTheSameClauseIsAlreadyDispatched() {
        XCTAssertTrue(StreamingClauses.alreadyDispatched(
            "scroll down three times",
            at: 0,
            in: [StreamingClauses.coreKey("scroll down")]
        ))
        let repeated = StreamingClauses.extractReady(
            "scroll down then scroll down",
            isFinal: true,
            dispatchedCores: [StreamingClauses.coreKey("scroll down")]
        )
        XCTAssertEqual(repeated.ready, ["scroll down"])
        XCTAssertFalse(StreamingClauses.alreadyDispatched(
            "open apple.com",
            at: 1,
            in: [StreamingClauses.coreKey("open chrome")]
        ))
    }

    func testOpenEndingWaits() {
        XCTAssertTrue(StreamingClauses.endsOpen("Open Chrome then"))
        XCTAssertFalse(StreamingClauses.isActionable("打开"))
        XCTAssertTrue(StreamingClauses.isActionable("打开chrome"))
    }
}
