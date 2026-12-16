import XCTest

/// Run on a clean simulator. Never grants speech access or sends an external task.
final class OceanFlow: XCTestCase {
    @MainActor
    func testIntroAndReviewedPhoneTask() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-blinkdive.language", "simplified"]
        app.launch()

        func capture(_ name: String) {
            // Allow the 1.15 s lighting transition to finish before capturing the frame.
            Thread.sleep(forTimeInterval: 1.4)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        for page in 0..<4 {
            let next = app.buttons["intro.next.\(page)"]
            XCTAssertTrue(next.waitForExistence(timeout: 30), app.debugDescription)
            capture("Ocean-\(page)")
            if page == 0 { app.swipeLeft() } else { next.tap() }
        }

        let phone = app.buttons["dock.phone"]
        XCTAssertTrue(phone.waitForExistence(timeout: 20), app.debugDescription)
        capture("Talk")
        let mic = app.buttons["talk.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 10))
        XCTAssertTrue(mic.isHittable)
        XCTAssertLessThanOrEqual(mic.frame.maxY, phone.frame.minY, "Dock obscures the composer")
        phone.tap()
        let example = app.buttons["example.Check iOS version"]
        XCTAssertTrue(example.waitForExistence(timeout: 15), app.debugDescription)
        example.tap()
        let run = app.buttons["phone.run"]
        XCTAssertTrue(run.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(run.isEnabled)
        XCTAssertTrue(app.staticTexts["com.apple.Preferences"].exists)
        capture("Phone-review")
        app.buttons["phone.cancel"].tap()
        XCTAssertTrue(example.waitForExistence(timeout: 10))
        XCTAssertFalse(run.exists)
        app.buttons["example.Add reminder Buy milk"].tap()
        XCTAssertTrue(run.waitForExistence(timeout: 10))
        app.buttons["phone.cancel"].tap()
        XCTAssertTrue(example.waitForExistence(timeout: 10))
        app.buttons["dock.skills"].tap()
        XCTAssertTrue(app.buttons["dock.skills"].isSelected)
    }
}
