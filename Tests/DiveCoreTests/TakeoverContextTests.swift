import DiveCore
import XCTest

final class TakeoverContextTests: XCTestCase {
    func testPauseKeyDefaultsAndHints() {
        XCTAssertEqual(PauseKeyOption.space.displayLabel, "Space")
        XCTAssertEqual(PauseKeyOption.space.carbonKeyCode, 49)
        XCTAssertEqual(PauseKeyOption.f8.carbonKeyCode, 100)
        XCTAssertTrue(PauseKeyOption.space.controllingHint(language: .english).contains("Space"))
        XCTAssertTrue(PauseKeyOption.space.controllingHint(language: .english).contains("Esc"))
        XCTAssertTrue(PauseKeyOption.space.controllingHint(language: .zhHant).contains("暫停"))
        XCTAssertTrue(PauseKeyOption.space.controllingHint(language: .zhHans).contains("暂停"))
        XCTAssertTrue(PauseKeyOption.pausedHint(language: .english).contains("Paused"))
        XCTAssertTrue(PauseKeyOption.resumedStatus(language: .zhHans, observedCount: 2).contains("2"))
    }

    func testPauseActivityLogTracksCapAndClears() {
        let log = PauseActivityLog()
        log.seedInitialWindow(app: "Safari", title: "Docs", visibleTokens: ["Home", "API"])

        XCTAssertFalse(log.recordWindowAndScreen(app: "Safari", title: "Docs", visibleTokens: ["Home", "API"]))
        XCTAssertEqual(log.count, 0)

        XCTAssertTrue(log.recordWindowAndScreen(app: "Xcode", title: "Session.swift", visibleTokens: ["Build", "Run"]))
        XCTAssertEqual(log.count, 1)

        XCTAssertTrue(log.recordWindowAndScreen(app: "Xcode", title: "Session.swift", visibleTokens: ["Build", "Run", "Tests", "Pass"]))
        XCTAssertEqual(log.count, 2)

        for i in 0..<14 {
            _ = log.recordWindowAndScreen(app: "App\(i)", title: "Win\(i)", visibleTokens: [])
        }
        XCTAssertEqual(log.count, 12)

        let result = log.consumeForPlannerPrompt()
        XCTAssertEqual(result.count, 12)
        XCTAssertEqual(log.count, 0)
        XCTAssertTrue(result.summary.contains("Do NOT ask the user what they did"))
        XCTAssertTrue(result.summary.contains("App13"))
        XCTAssertFalse(result.summary.contains("Xcode"))

        let second = log.consumeForPlannerPrompt()
        XCTAssertEqual(second.count, 0)
        XCTAssertEqual(second.summary, "")
    }
}
