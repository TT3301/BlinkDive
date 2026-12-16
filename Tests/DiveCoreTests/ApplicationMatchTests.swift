import DiveCore
import XCTest

final class ApplicationMatchTests: XCTestCase {
    func testApplicationNamesMatchExactlyAndUnambiguously() {
        let apps = ["Safari", "Google Chrome", "Visual Studio Code", "Calculator"]
        XCTAssertEqual(ApplicationMatch.match("safari", in: apps), "Safari")
        XCTAssertEqual(ApplicationMatch.match("chrome", in: apps), "Google Chrome")
        XCTAssertEqual(ApplicationMatch.match("Visual Studio", in: apps), "Visual Studio Code")
        XCTAssertNil(ApplicationMatch.match("a", in: apps))
        XCTAssertNil(ApplicationMatch.match("missing", in: apps))
        XCTAssertEqual(ApplicationMatch.exactMatch("Safari", in: apps), "Safari")
        XCTAssertNil(ApplicationMatch.exactMatch("Chrome", in: apps))
    }

    func testRejectsPathsAndControlCharacters() {
        XCTAssertFalse(ApplicationMatch.validRequest("../Safari"))
        XCTAssertFalse(ApplicationMatch.validRequest("Safari\\evil"))
        XCTAssertFalse(ApplicationMatch.validRequest("Safari\nX"))
        XCTAssertTrue(ApplicationMatch.validRequest("Visual Studio Code"))
    }
}
