#if targetEnvironment(simulator)
import XCTest
import BlinkDiveMobileCore

/// Fresh Simulator only. Audio is replaced by test utterances and completion callbacks.
final class OceanFlow: XCTestCase {
    @MainActor
    func testSettingsSkipsHitTestingDuringLayout() {
        var calls = 0
        func check() -> Bool { calls += 1; return true }
        let invalid: [CGRect] = [
            .null, .zero, .infinite, CGRect(x: CGFloat.infinity, y: CGFloat.infinity, width: 0, height: 0),
            CGRect(x: 0, y: 0, width: 44, height: 0),
            CGRect(x: CGFloat.nan, y: 0, width: 44, height: 44)
        ]
        for frame in invalid {
            XCTAssertFalse(PhoneRunner.hitTest(frame: frame, check))
        }
        XCTAssertEqual(calls, 0)
        let visible = CGRect(x: 8, y: 60, width: 44, height: 44)
        XCTAssertTrue(PhoneRunner.hitTest(frame: visible, check))
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(PhoneRunner.hitTest(frame: visible) { false })
    }

    // Run the same production Runner in a separate session. The simulator is
    // the only test owner here, so there is no app microphone or pairing file.
    private func session(for route: LiveNavigation) throws -> (DeviceTicket, Task<DeviceReceipt, Error>) {
        let listener = try DeviceListener(interrupted: { false })
        let worker = Task.detached {
            try listener.receive(plan: route.plan, owner: "com.byte271.blinkdive.ios", live: route) { _ in }
        }
        return (listener.ticket, worker)
    }

    @MainActor
    func testLaunchSettingsFromHomeAndSpotlight() async throws {
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let general = settings.descendants(matching: .any).matching(
            NSPredicate(format: "label IN %@", ["General", "通用", "一般"])
        ).firstMatch
        // Exercise both Back transitions even when this test runs alone.
        let about = LiveNavigation(.about)
        let (start, setup) = try session(for: about)
        try PhoneRunner.perform(start)
        let initial = try await setup.value
        XCTAssertTrue(initial.verifies(about.plan), initial.fault ?? "Could not open About")
        let visible = PhoneRunner.scene(settings)
        XCTAssertFalse(visible?.elements.isEmpty ?? true, "Expected bounded visible controls after opening About")
        if let version = visible?.elements.first(where: { $0.label.localizedCaseInsensitiveContains("iOS Version") }) {
            XCTAssertTrue(PhoneRunner.coordinateEvidence(in: settings, label: "iOS Version", x: version.x, y: version.y),
                          "Expected the visible row to prove its normalized coordinate")
            let point = try PhoneRunner.normalizedCoordinate(in: settings, x: version.x, y: version.y)
            XCTAssertGreaterThan(point.screenPoint.x, 0)
        }
        XCTAssertFalse(visible?.prompt.contains("passcode") ?? true)
        XCTAssertFalse(visible?.elements.contains(where: { $0.label.localizedCaseInsensitiveContains("Serial Number") }) ?? true,
                       "Diagnostic scenes must scrub device identifiers")
        for phrase in ["在桌面找设置", "下拉搜索设置"] {
            let route = try XCTUnwrap(LiveNavigation.parse(phrase))
            XCTAssertNotEqual(route.launch, .direct)
            let (ticket, worker) = try session(for: route)
            try PhoneRunner.perform(ticket)
            let receipt = try await worker.value
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "Launch-" + route.launch.rawValue
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertTrue(receipt.verifies(route.plan), receipt.fault ?? "Unverified Settings page")
            // Foreground reporting can lag the transition out of Spotlight.
            // Require both the final foreground state and a real tappable
            // control after the transition. Do not reactivate Settings here.
            XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 6))
            XCTAssertTrue(general.waitForExistence(timeout: 4))
            XCTAssertTrue(general.isHittable)
            XCTAssertEqual(settings.state, .runningForeground)
        }
    }




    @MainActor
    func testDirectInputLatencyBenchmark() throws {
        // Controlled comparison on one stable screen: alternate swipe up/down
        // so the list stays in place, measure public XCTest dispatch against
        // BlinkDive's evidence-checked direct synthesis.
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let cancel = settings.buttons.matching(
            NSPredicate(format: "label IN %@", ["Cancel", "取消"])
        ).firstMatch
        if cancel.exists, cancel.isHittable { cancel.tap() }
        _ = try PhoneRunner.settingsPage(settings, goal: 0)
        let general = settings.buttons["com.apple.settings.general"]
        XCTAssertTrue(general.waitForExistence(timeout: 20))

        func bench(_ body: () -> Void, iterations: Int) -> Double {
            // Warm up once so both paths include no first-use setup.
            body()
            Thread.sleep(forTimeInterval: 0.3)
            var total = 0.0
            for _ in 0..<iterations {
                let started = ProcessInfo.processInfo.systemUptime
                body()
                total += ProcessInfo.processInfo.systemUptime - started
                Thread.sleep(forTimeInterval: 0.15)
            }
            return total / Double(iterations) * 1000
        }

        var up = false
        let publicMs = bench({
            up.toggle()
            if up { settings.swipeUp() } else { settings.swipeDown() }
        }, iterations: 3)
        let directMs = bench({
            up.toggle()
            XCTAssertTrue(PhoneRunner.fastSwipe(in: settings, direction: up ? "up" : "down"))
        }, iterations: 3)
        print(String(format: "Swipe latency benchmark ms public=%.0f direct=%.0f", publicMs, directMs))
        XCTAssertLessThan(directMs, publicMs,
                          "Direct synthesis should beat public dispatch (public \(publicMs) ms, direct \(directMs) ms)")
    }


    @MainActor
    func testFastFlickOpensSpotlightAndPages() throws {
        // Physics experiment: does a synthesized quick flick open Spotlight,
        // or does iOS require the slower press-drag gesture?
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(board.wait(for: .runningForeground, timeout: 4))
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(PhoneRunner.fastSwipe(in: board, direction: "down"))
        let deadline = ProcessInfo.processInfo.systemUptime + 1.2
        var opened = false
        repeat {
            if board.searchFields.count > 0 ||
                XCUIApplication(bundleIdentifier: "com.apple.Spotlight").searchFields.count > 0 {
                opened = true
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while ProcessInfo.processInfo.systemUptime < deadline
        print("Flick down opened Spotlight: \(opened)")
        XCTAssertFalse(opened, "If flicks ever start opening Spotlight, the runner route should be re-optimized")

        // A slow drag with the same direction is the gesture iOS expects.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(board.wait(for: .runningForeground, timeout: 4))
        Thread.sleep(forTimeInterval: 0.5)
        let bounds = UIScreen.main.bounds
        let dragStart = CGPoint(x: bounds.midX, y: bounds.height * 0.37)
        let dragEnd = CGPoint(x: bounds.midX, y: bounds.height * 0.82)
        XCTAssertTrue(PhoneRunner.fastDrag(in: board, from: dragStart, to: dragEnd, duration: 0.35))
        let dragDeadline = ProcessInfo.processInfo.systemUptime + 1.5
        var dragOpened = false
        repeat {
            if board.searchFields.count > 0 ||
                XCUIApplication(bundleIdentifier: "com.apple.Spotlight").searchFields.count > 0 {
                dragOpened = true
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while ProcessInfo.processInfo.systemUptime < dragDeadline
        print("Slow drag opened Spotlight: \(dragOpened)")
        XCTAssertFalse(dragOpened,
            "Directly synthesized drags do not open Spotlight either. If this ever changes, replace the slower public press-drag in the runner route.")
    }

    @MainActor
    func testFastSwipeChangesSettingsScrollPosition() throws {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        // The typing test can leave Settings state restoration inside Search.
        // Dismiss that mode explicitly so this gesture check is independent of
        // test ordering.
        let cancel = settings.buttons.matching(
            NSPredicate(format: "label IN %@", ["Cancel", "取消"])
        ).firstMatch
        if cancel.exists, cancel.isHittable { cancel.tap() }
        _ = try PhoneRunner.settingsPage(settings, goal: 0)
        // Language-independent row identifier; visible labels vary by locale.
        let general = settings.buttons["com.apple.settings.general"]
        XCTAssertTrue(general.waitForExistence(timeout: 20))
        let before = general.frame
        XCTAssertTrue(PhoneRunner.fastSwipe(in: settings, direction: "up"))
        Thread.sleep(forTimeInterval: 0.4)
        // Scrolling up pushes upper rows off screen or moves them up.
        if general.exists {
            XCTAssertLessThan(general.frame.midY, before.midY - 20,
                              "Swipe up did not move the Settings list")
        }
        XCTAssertTrue(PhoneRunner.fastSwipe(in: settings, direction: "down"))
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertTrue(general.waitForExistence(timeout: 5),
                      "Swipe down did not bring the General row back")
        XCTAssertLessThan(abs(general.frame.midY - before.midY), 60,
                          "Swipe down did not restore the list near its original position")
    }

    @MainActor
    func testReviewedSettingsSearchTyping() async throws {
        continueAfterFailure = false
        let plan = try PhonePlan(steps: [.init(.launch, "com.apple.Preferences"),
                                         .init(.type, "General", field: "Search")],
                                 expected: "General")
        let listener = try DeviceListener(interrupted: { false })
        let worker = Task.detached {
            try listener.receive(plan: plan, owner: "com.byte271.blinkdive.ios") { _ in }
        }
        try PhoneRunner.perform(listener.ticket)
        let receipt = try await worker.value
        XCTAssertTrue(receipt.verifies(plan), receipt.fault ?? "Could not type in Settings search")
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let field = settings.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "General")
    }

    @MainActor
    func testIntroAndReviewedPhoneTask() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-blinkdive.language", "simplified", "-blinkdive.reset"]
        let ticket = DeviceTicket(port: UInt16.random(in: 50000...60000))
        let review = DeviceTicket(port: UInt16.random(in: 40000...49000))
        let live = DeviceTicket(port: UInt16.random(in: 30000...39000))
        app.launchEnvironment["BLINK_LIVE_CHANNEL"] = live.text
        app.launchEnvironment["BLINK_UI_CHANNEL"] = ticket.text
        app.launchEnvironment["BLINK_REVIEW_CHANNEL"] = review.text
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
            if page == 0 {
                // Keep this a real horizontal gesture. Give the simulator time
                // to dispatch it even when the first Metal frame is expensive.
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.56))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.56))
                start.press(forDuration: 0.22, thenDragTo: end)
                let second = app.buttons["intro.next.1"]
                if !second.waitForExistence(timeout: 8), next.exists {
                    capture("First-drag-missed")
                    app.swipeLeft(velocity: .slow)
                }
                XCTAssertTrue(second.waitForExistence(timeout: 20), app.debugDescription)
            } else {
                next.tap()
            }
        }

        let phone = app.buttons["dock.phone"]
        XCTAssertTrue(phone.waitForExistence(timeout: 20), app.debugDescription)
        capture("Talk")
        let mic = app.buttons["talk.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 10))
        XCTAssertTrue(mic.isHittable)
        XCTAssertLessThanOrEqual(mic.frame.maxY, phone.frame.minY, "Dock obscures the composer")
        phone.tap()
        let setup = app.buttons["phone.setup"]
        XCTAssertTrue(setup.waitForExistence(timeout: 15))
        setup.tap()
        let check = app.buttons["setup.check"]
        XCTAssertTrue(check.waitForExistence(timeout: 15))
        capture("Setup")

        // Simulator can evict Settings during the first Metal launch and
        // onboarding. Prepare its accessibility session here, before the
        // timed order. The Runner must still bring Settings to the front,
        // perform both taps, read the version and return to BlinkDive.
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let main = settings.descendants(matching: .any).matching(
            NSPredicate(format: "label IN %@", ["General", "通用", "一般"])
        ).firstMatch
        XCTAssertTrue(main.waitForExistence(timeout: 90), "Simulator Settings did not finish booting")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(check.waitForExistence(timeout: 15))
        check.tap()
        let verify = app.buttons["setup.verify"]
        XCTAssertTrue(verify.waitForExistence(timeout: 15))
        verify.tap()
        try PhoneRunner.perform(ticket, capture: capture)
        let result = app.staticTexts["setup.result"]
        capture("Receipt")
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(result.label.contains("."), result.label)
        app.buttons["setup.close"].tap()
        let example = app.buttons["example.Check iOS version"]
        XCTAssertTrue(example.waitForExistence(timeout: 15))
        example.tap()
        let run = app.buttons["phone.run"]
        XCTAssertTrue(run.waitForExistence(timeout: 10))
        XCTAssertTrue(run.isEnabled)
        XCTAssertTrue(run.isHittable)
        XCTAssertLessThanOrEqual(run.frame.maxY, phone.frame.minY, "Dock obscures the approval button")
        capture("Phone-review")
        run.tap()
        try PhoneRunner.perform(review, capture: { capture("Review-" + $0) })
        let evidence = app.staticTexts["phone.evidence"]
        XCTAssertTrue(evidence.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(evidence.label.contains("."), evidence.label)
        capture("Verified-task")
        XCTAssertFalse(run.exists)
        let reminder = app.buttons["example.Add reminder Buy milk"]
        if !reminder.isHittable { app.swipeUp() }
        reminder.tap()
        XCTAssertTrue(run.waitForExistence(timeout: 10))
        let cancel = app.buttons["phone.cancel"]
        if !cancel.isHittable { app.swipeUp() }
        cancel.tap()
        XCTAssertFalse(run.exists)
        app.buttons["dock.skills"].tap()
        XCTAssertTrue(app.buttons["dock.skills"].isSelected)

        app.buttons["dock.talk"].tap()
        let start = app.buttons["live.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        start.tap()
        XCTAssertTrue(app.descendants(matching: .any)["live.step"].waitForExistence(timeout: 15), app.debugDescription)
        capture("Live-start")
        var turns = [LiveNavigation.Destination]()
        try PhoneRunner.perform(live, completed: { destination in
            turns.append(destination)
            if destination == .general {
                capture("Live-general")
                // Touch the bird in the compact Island on the CI iPhone Pro.
                // Dismiss the system presentation by tapping the empty area
                // below the General header, without activating a row.
                settings.coordinate(withNormalizedOffset: CGVector(dx: 0.318, dy: 0.037))
                    .press(forDuration: 1.1)
                capture("Live-island")
                settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.424)).tap()
            }
        })
        XCTAssertEqual(turns, [.settings, .general, .about, .serial])
        XCTAssertEqual(settings.state, .runningForeground, "Live stole focus from Settings")
        app.activate()
        let redacted = app.staticTexts["已读取序列号，记录中已隐藏"]
        XCTAssertTrue(redacted.waitForExistence(timeout: 15), app.debugDescription)
        capture("Live-receipt")
    }
}
#endif
