import XCTest
@testable import DiveCore

final class EndpointingTests: XCTestCase {
    func testCompleteResolvedCommandsUseShortStall() {
        XCTAssertEqual(Endpointing.stallMilliseconds(for: "click save", resolved: true), 500)
        XCTAssertEqual(Endpointing.stallMilliseconds(for: "scroll down", resolved: true), 500)
    }

    func testUnresolvedCommandsKeepConservativeStall() {
        XCTAssertEqual(Endpointing.stallMilliseconds(for: "click save", resolved: false), 1400)
    }

    func testOpenEndingsKeepConservativeStallEvenWhenResolved() {
        for text in ["click save and", "scroll down then", "open the", "type in the",
                     "click save,", "go to", "drag it with"] {
            XCTAssertEqual(Endpointing.stallMilliseconds(for: text, resolved: true), 1400, text)
        }
    }

    func testClosedEndingsDoNotTriggerOpenDetection() {
        for text in ["scroll down", "click save", "press return", "open safari",
                     "type hello in the search field", "save the file"] {
            XCTAssertFalse(Endpointing.endsOpen(text), text)
        }
    }

    func testSelfContainedIntents() {
        XCTAssertTrue(Endpointing.isSelfContained(.scroll(up: false, amount: .pages(1))))
        XCTAssertTrue(Endpointing.isSelfContained(.openApplication("safari")))
        XCTAssertTrue(Endpointing.isSelfContained(.type("hello")))
        XCTAssertFalse(Endpointing.isSelfContained(.click("save")))
        XCTAssertFalse(Endpointing.isSelfContained(.sequence("click a then click b")))
    }
}
