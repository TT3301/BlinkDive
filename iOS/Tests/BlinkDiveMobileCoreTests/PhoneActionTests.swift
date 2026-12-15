import XCTest
@testable import BlinkDiveMobileCore

final class PhoneActionTests: XCTestCase {
    func testSpokenAndTypedActions() throws {
        XCTAssertEqual(PhoneAction(" Find coffee in Maps. "), .maps("coffee"))
        XCTAssertEqual(PhoneAction("SEARCH FOR live music"), .search("live music"))
        XCTAssertEqual(PhoneAction("运行快捷指令 回家"), .shortcut("回家"))
        XCTAssertNil(PhoneAction("Find   in maps"))
        XCTAssertNil(PhoneAction("How do I run shortcut Home?"))
        XCTAssertNil(PhoneAction("Search for "))
    }

    func testShortcutNameIsOneParameter() throws {
        XCTAssertEqual(PhoneAction("Run shortcut Home!"), .shortcut("Home!"))
        XCTAssertEqual(PhoneAction("Run shortcut Home.", spoken: true), .shortcut("Home"))
        let action = PhoneAction("Run shortcut C++ & tea?#")
        let url = try XCTUnwrap(action?.url)
        XCTAssertEqual(url.scheme, "shortcuts")
        XCTAssertEqual(url.host, "run-shortcut")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "name", value: "C++ & tea?#")])
    }

    func testCorrectedRequestCannotRevertToWithdrawnAction() {
        var request = SpokenRequest()
        XCTAssertEqual(request.receive("Find tea in Maps, actually"), .waiting)
        XCTAssertEqual(request.receive("Find tea in Maps."), .waiting)
        XCTAssertEqual(request.receive("Find tea in Maps, actually, find coffee in Maps"), .command("find coffee in Maps"))
        XCTAssertEqual(request.receive("Find tea in Maps actually find coffee in Maps"), .command("find coffee in Maps"))
        XCTAssertEqual(request.receive("Stop."), .stop)
    }

    func testQuestionsContainingCorrectionWordsStayIntact() {
        var request = SpokenRequest()
        for question in ["When should I actually stop?", "What do I mean by stop?", "Do I actually need a ticket?"] {
            XCTAssertEqual(request.receive(question), .command(question))
        }
        XCTAssertEqual(request.receive("Search for when should I actually stop?"),
                       .command("Search for when should I actually stop?"))
        XCTAssertEqual(request.receive("Search for tea actually search for coffee"), .command("search for coffee"))
        XCTAssertEqual(request.receive("Find tea in Maps actually"), .waiting)
        XCTAssertEqual(request.receive("Find tea in Maps"), .waiting)
        XCTAssertEqual(request.receive("Find tea in Maps actually stop"), .stop)
    }

    func testLiteralCorrectionWordsReachPhoneReview() {
        for prefix in ["Search for ", "Run shortcut "] {
            for name in ["Love Actually", "how to actually stop", "how to actually cancel", "What I Mean"] {
                var request = SpokenRequest()
                let text = prefix + name
                XCTAssertEqual(request.receive(text), .command(text))
                XCTAssertEqual(request.receive(text + "."), .command(text + "."))
            }
        }
    }

    func testSpokenCancellationAfterAction() {
        var request = SpokenRequest()
        XCTAssertEqual(request.receive("Search for tea actually"), .command("Search for tea actually"))
        XCTAssertEqual(request.receive("Search for tea actually cancel."), .stop)
        XCTAssertEqual(request.receive("Run shortcut Home I mean stop please"), .stop)
        XCTAssertEqual(request.receive("Search for tea."), .waiting)
        XCTAssertEqual(request.receive("Search for coffee, actually"), .waiting)
        XCTAssertEqual(request.receive("Search for coffee."), .waiting)
        XCTAssertEqual(request.receive("Search for when should I actually stop"), .command("Search for when should I actually stop"))
    }

    func testCorrectedBrowserCommandStillRunsLocally() throws {
        var request = SpokenRequest()
        XCTAssertEqual(request.receive("Scroll down actually"), .waiting)
        XCTAssertEqual(request.receive("Scroll down."), .waiting)
        guard case .command(let revised) = request.receive("Scroll down actually scroll up.") else {
            return XCTFail("Expected a corrected command")
        }
        XCTAssertEqual(BrowserAgentPlanner.localPlan(for: revised)?.steps, [.scroll(direction: .up)])
        XCTAssertEqual(request.receive("Read page I mean cancel"), .stop)
    }

    func testSpeechWaitsLongerForUnfinishedThoughts() {
        XCTAssertLessThan(SpokenRequest.pause(after: "Find coffee in Maps"), .milliseconds(700))
        XCTAssertGreaterThan(SpokenRequest.pause(after: "Find coffee in"), .seconds(1))
        XCTAssertGreaterThan(SpokenRequest.pause(after: "Search for fish and"), .seconds(1))
    }

    func testLocalReviewStopsRecordingAndPreservesModelHistory() {
        var engine = VoiceTurnEngine()
        _ = engine.submitTyped("Hello")
        _ = engine.receiveAnswer("Hi", forQuestion: "Hello", generation: engine.activeGeneration, speakReplies: false)
        _ = engine.startOrInterrupt()
        _ = engine.finishUtterance("Find tea in Maps")
        engine.awaitLocalReview()
        XCTAssertEqual(engine.phase, .idle)
        XCTAssertEqual(engine.previousExchange?.question, "Hello")
        XCTAssertEqual(BrowserAgentPlanner.localPlan(for: "Scroll down")?.steps, [.scroll(direction: .down)])
        XCTAssertNil(BrowserAgentPlanner.localPlan(for: "Scroll down and tap"))
    }
}
