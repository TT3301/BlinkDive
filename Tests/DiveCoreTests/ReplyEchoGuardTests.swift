import XCTest
@testable import DiveCore

final class ReplyEchoGuardTests: XCTestCase {
    func testExactAndPartialReplyAreEchoes() {
        var guardEcho = ReplyEchoGuard()
        guardEcho.start("Ready. Confirm to proceed.")
        XCTAssertTrue(guardEcho.isEcho("Ready. Confirm to proceed"))
        XCTAssertTrue(guardEcho.isEcho("ready conf"))
        XCTAssertTrue(guardEcho.isEcho("confirm to"))
        XCTAssertFalse(guardEcho.isEcho("click settings"))
        guardEcho.stop()
        XCTAssertFalse(guardEcho.isEcho("ready conf"))
    }

    func testEchoLongerThanReplyIsNotIgnored() {
        var guardEcho = ReplyEchoGuard()
        guardEcho.start("Done")
        XCTAssertTrue(guardEcho.isEcho("done"))
        XCTAssertFalse(guardEcho.isEcho("done click settings"))
    }
}
