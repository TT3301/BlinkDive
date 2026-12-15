import XCTest
@testable import DiveCore

final class LiveReplayTests: XCTestCase {
    private func row(_ scenario: String, _ policy: String) -> LiveReplay.Row {
        guard let found = LiveReplay.rows().first(where: { $0.scenario == scenario && $0.policy == policy }) else {
            XCTFail("Missing \(scenario) \(policy)")
            return LiveReplay.Row(scenario: scenario, policy: policy, received: "", display: "",
                                  save: -1, print: -1, downsAfterSpeech: -1, missedReleases: -1,
                                  wrongClicks: -1, duplicateRuns: -1, falsePauses: -1, missedInterrupts: -1)
        }
        return found
    }

    func testSpokenCorrectionDropsTheLateSaveAndClicksPrintOnce() {
        for policy in ["legacy", "live"] {
            let sample = row("correction-late-result", policy)
            XCTAssertEqual(sample.received, "Print")
            XCTAssertEqual(sample.save, 0)
            XCTAssertEqual(sample.print, 1)
            XCTAssertEqual(sample.downsAfterSpeech, 0)
            XCTAssertEqual(sample.missedReleases, 0)
            XCTAssertEqual(sample.wrongClicks, 0)
            XCTAssertEqual(sample.duplicateRuns, 0)
        }
    }

    func testRealControlRejectsTheRetiredTicketAndAMovedButton() {
        let window = Window(pid: 1, id: 1, bounds: CGRect(x: 0, y: 0, width: 800, height: 600))
        let save = Label("Save", CGRect(x: 40, y: 40, width: 80, height: 30), actionRole: "AXButton")
        let printButton = Label("Print", CGRect(x: 200, y: 40, width: 80, height: 30), actionRole: "AXButton")
        var control = Control()
        let stale = control.ticket
        XCTAssertTrue(control.stage(.click(save), in: window, ticket: stale, now: 1))
        let current = control.interrupt()
        XCTAssertTrue(control.stage(.click(printButton), in: window, ticket: current, now: 2))
        XCTAssertNil(control.take(ticket: stale, in: window, labels: [save, printButton], now: 3))
        XCTAssertEqual(control.take(ticket: current, in: window, labels: [save, printButton], now: 4),
                       .click(printButton))
        var moved = Control()
        moved.stage(.click(save), in: window, ticket: 0, now: 0)
        let shifted = Label("Save", save.rect.offsetBy(dx: 120, dy: 0), actionRole: "AXButton")
        XCTAssertNil(moved.take(ticket: 0, in: window, labels: [shifted], now: 1))
    }

    func testDistinctSpeechDoesNotCollapseIntoAClick() {
        var turn = SpeechTurn()
        XCTAssertEqual(turn.receive("Click Cancel"), .command("Click Cancel"))
        XCTAssertEqual(Intent.parse("Click Cancel"), .click("Cancel"))
        XCTAssertEqual(Intent.parse("Stop"), .stop)
        XCTAssertEqual(Intent.parse("Type stop"), .type("stop"))
        guard case .ask(let question, false) = Intent.parse("Ask how to click Print") else {
            return XCTFail("Expected a question")
        }
        XCTAssertEqual(question, "how to click Print")
        XCTAssertFalse(SpeechTurn.isEquivalentCommand("Click Project 12", "Click Project 1 2"))
        XCTAssertTrue(SpeechTurn.isEquivalentCommand("Click Save", "Click Save."))
        let left = Label("Save", CGRect(x: 0, y: 0, width: 40, height: 20), actionRole: "AXButton")
        let right = Label("Save", CGRect(x: 80, y: 0, width: 40, height: 20), actionRole: "AXButton")
        XCTAssertEqual(LabelIndex([left, right]).match("Save", allowSubstring: false), .ambiguous)
        let dot = Label(".", CGRect(x: 0, y: 40, width: 20, height: 20), actionRole: "AXButton")
        XCTAssertEqual(ButtonSequence.match(".", in: [dot, left]), .found(dot))
        XCTAssertEqual(Intent.parse("Click Save, actually click Print"), .click("Print"))
    }

    func testSpeechDuringChecksAddsNoPressAfterTheHold() {
        let old = row("speech-during-revalidation", "legacy")
        let live = row("speech-during-revalidation", "live")
        XCTAssertEqual(old.print, 1)
        XCTAssertEqual(old.downsAfterSpeech, 1)
        XCTAssertEqual(old.missedInterrupts, 1)
        XCTAssertEqual(old.duplicateRuns, 0)
        XCTAssertEqual(live.print, 0)
        XCTAssertEqual(live.downsAfterSpeech, 0)
        XCTAssertEqual(live.missedInterrupts, 0)
        XCTAssertEqual(live.missedReleases, 0)
        XCTAssertEqual(live.duplicateRuns, 0)
    }

    func testSpeechBetweenDownAndUpReleasesOnceAndSkipsTheNextPress() {
        let old = row("speech-between-down-and-up", "legacy")
        let live = row("speech-between-down-and-up", "live")
        XCTAssertEqual(old.received, "Print Save")
        XCTAssertEqual(old.downsAfterSpeech, 1)
        XCTAssertEqual(old.missedReleases, 0)
        XCTAssertEqual(live.received, "Print")
        XCTAssertEqual(live.save, 0)
        XCTAssertEqual(live.print, 1)
        XCTAssertEqual(live.downsAfterSpeech, 0)
        XCTAssertEqual(live.missedReleases, 0)
        XCTAssertEqual(live.missedInterrupts, 0)
    }

    func testEscapeReleasesAndReturnDoesNotRunAgain() {
        for policy in ["legacy", "live"] {
            let sample = row("escape-between-down-and-up", policy)
            XCTAssertEqual(sample.received, "Print")
            XCTAssertEqual(sample.print, 1)
            XCTAssertEqual(sample.missedReleases, 0)
            XCTAssertEqual(sample.downsAfterSpeech, 0)
            XCTAssertEqual(sample.duplicateRuns, 0)
        }
    }

    func testAToolIdRunsOnceAndANewWindowDropsTheOldResult() {
        XCTAssertEqual(row("duplicate-tool", "legacy").print, 2)
        XCTAssertEqual(row("duplicate-tool", "legacy").duplicateRuns, 1)
        XCTAssertEqual(row("duplicate-tool", "live").print, 1)
        XCTAssertEqual(row("duplicate-tool", "live").duplicateRuns, 0)
        for policy in ["legacy", "live"] {
            let sample = row("window-switch", policy)
            XCTAssertEqual(sample.save, 0)
            XCTAssertEqual(sample.received, "")
            XCTAssertEqual(row("disconnect", policy).print, 0)
            XCTAssertEqual(row("disconnect", policy).duplicateRuns, 0)
        }
    }

    func testKeypadBaselineIs6912AndBargeInKeepsOnlyCompletedKeys() {
        let full = "1 2 3 4 Add 5 6 7 8 Equals"
        for policy in ["legacy", "live"] {
            let clean = row("keypad-clean", policy)
            XCTAssertEqual(clean.received, full)
            XCTAssertEqual(clean.display, "6,912")
            XCTAssertEqual(clean.missedInterrupts, 0)
            XCTAssertEqual(clean.missedReleases, 0)
        }
        let old = row("keypad-step-3", "legacy")
        let live = row("keypad-step-3", "live")
        XCTAssertEqual(old.display, "6,912")
        XCTAssertEqual(old.downsAfterSpeech, 8)
        XCTAssertEqual(old.missedInterrupts, 8)
        XCTAssertEqual(live.received, "1 2")
        XCTAssertEqual(live.display, "12")
        XCTAssertEqual(live.downsAfterSpeech, 0)
        XCTAssertEqual(live.missedInterrupts, 0)
        XCTAssertEqual(live.missedReleases, 0)
        XCTAssertEqual(row("keypad-step-6", "live").received, "1 2 3 4 Add")
        XCTAssertEqual(row("keypad-step-6", "live").display, "1,234")
        XCTAssertEqual(row("keypad-step-6", "legacy").downsAfterSpeech, 5)
        XCTAssertEqual(row("keypad-step-9", "live").received, "1 2 3 4 Add 5 6 7")
        XCTAssertEqual(row("keypad-step-9", "live").display, "567")
        XCTAssertEqual(row("keypad-step-9", "legacy").downsAfterSpeech, 2)
        XCTAssertEqual(row("keypad-step-9", "legacy").display, "6,912")
    }

    func testEchoAndCoughDoNotPauseButBackgroundAndLoudEchoDo() {
        let full = "1 2 3 4 Add 5 6 7 8 Equals"
        for name in ["echo-tagged", "cough-tagged"] {
            for policy in ["legacy", "live"] {
                let sample = row(name, policy)
                XCTAssertEqual(sample.received, full)
                XCTAssertEqual(sample.display, "6,912")
                XCTAssertEqual(sample.falsePauses, 0)
                XCTAssertEqual(sample.missedInterrupts, 0)
            }
        }
        let background = row("background-speech", "live")
        XCTAssertEqual(background.received, "1 2")
        XCTAssertEqual(background.falsePauses, 1)
        XCTAssertEqual(background.missedInterrupts, 0)
        XCTAssertEqual(row("background-speech", "legacy").falsePauses, 0)
        XCTAssertEqual(row("background-speech", "legacy").display, "6,912")
        XCTAssertEqual(row("background-speech", "legacy").missedInterrupts, 0)
        let echo = row("untagged-echo", "live")
        XCTAssertEqual(echo.received, "1 2")
        XCTAssertEqual(echo.falsePauses, 1)
        XCTAssertEqual(echo.missedInterrupts, 0)
        XCTAssertEqual(row("untagged-echo", "legacy").display, "6,912")
        XCTAssertEqual(row("untagged-echo", "legacy").falsePauses, 0)
    }

    func testUserSpeechDuringPlaybackHoldsTheActionAndStopsPlayback() {
        XCTAssertEqual(row("user-during-playback", "legacy").missedInterrupts, 8)
        XCTAssertEqual(row("user-during-playback", "legacy").display, "6,912")
        XCTAssertEqual(row("user-during-playback", "live").received, "1 2")
        XCTAssertEqual(row("user-during-playback", "live").missedInterrupts, 0)
        XCTAssertEqual(row("user-during-playback", "live").falsePauses, 0)
        let notes = Dictionary(uniqueKeysWithValues: LiveReplay.notes().map {
            ("\($0.scenario)|\($0.policy)", $0.text)
        })
        XCTAssertEqual(notes["user-during-playback|legacy"], "playback kept; dispatch continued")
        XCTAssertEqual(notes["user-during-playback|live"], "playback stopped; dispatch held")
        XCTAssertEqual(notes["untagged-echo|live"], "playback stopped; dispatch held; echo not separated")
    }

    func testWorstTraceReleasesTheOpenPressAndDropsLateWork() {
        let live = LiveReplay.worstTrace(policy: "live")
        XCTAssertEqual(live, [
            "0 confirm print window=1 turn=7 revision=3",
            "20 down Print",
            "24 speech user",
            "24 hold",
            "24 playback stopped",
            "26 up Print",
            "40 tool-9 dropped",
            "50 tool-9 dropped",
            "60 dispatch denied",
            "70 window 2",
            "71 old-window dropped"
        ])
        let sample = row("worst-case", "live")
        XCTAssertEqual(sample.received, "Print")
        XCTAssertEqual(sample.print, 1)
        XCTAssertEqual(sample.save, 0)
        XCTAssertEqual(sample.downsAfterSpeech, 0)
        XCTAssertEqual(sample.missedReleases, 0)
        XCTAssertEqual(sample.duplicateRuns, 0)
        XCTAssertEqual(sample.missedInterrupts, 0)
        let old = row("worst-case", "legacy")
        XCTAssertEqual(old.received, "Print Print Save")
        XCTAssertEqual(old.print, 2)
        XCTAssertEqual(old.save, 1)
        XCTAssertEqual(old.downsAfterSpeech, 2)
        XCTAssertEqual(old.duplicateRuns, 1)
        XCTAssertEqual(old.missedReleases, 0)
        XCTAssertEqual(LiveReplay.worstTrace(policy: "legacy").contains("60 down Save"), true)
        XCTAssertEqual(LiveReplay.worstTrace(policy: "legacy").contains("71 old-window refused"), true)
    }

    func testModerateNoiseWaitsForQuietAndClearSpeechDoesNot() {
        var gate = LiveGate()
        gate.beginCommand(window: 1, turn: 1, revision: 1, request: "print")
        XCTAssertEqual(gate.sample(rms: 0.02, at: 0), .ignore)
        XCTAssertFalse(gate.held)
        XCTAssertEqual(gate.sample(rms: 0.001, at: 0.1), .ignore)
        XCTAssertEqual(gate.sample(rms: 0.02, at: 0.2), .onset)
        XCTAssertFalse(gate.allowsDispatch)
        XCTAssertEqual(gate.sample(rms: 0.2, at: 0.3), .ignore)

        var loud = LiveGate()
        loud.beginCommand(window: 1, turn: 1, revision: 1, request: "print")
        XCTAssertEqual(loud.sample(rms: 0.1, at: 0), .onset)
        XCTAssertEqual(loud.falsePauses, 0)

        var echo = LiveGate()
        echo.beginCommand(window: 1, turn: 1, revision: 1, request: "print")
        echo.playback(true)
        XCTAssertEqual(echo.sample(rms: 0.001, at: 0), .ignore)
        XCTAssertEqual(echo.sample(rms: 0.02, at: 0.2), .onset)
        XCTAssertEqual(echo.falsePauses, 1)
        XCTAssertEqual(echo.activity(.cough), .ignore)
        XCTAssertEqual(echo.activity(.echo), .ignore)
    }

    func testQuietDoesNotResumeAndANewConfirmationDoes() {
        var gate = LiveGate()
        gate.beginCommand(window: 1, turn: 1, revision: 1, request: "print")
        _ = gate.activity(.user)
        XCTAssertEqual(gate.sample(rms: 0.0001, at: 2), .ignore)
        XCTAssertFalse(gate.allowsDispatch)
        gate.beginCommand(window: 1, turn: 2, revision: 2, request: "save")
        XCTAssertTrue(gate.allowsDispatch)
        XCTAssertTrue(gate.claim("tool-1"))
        XCTAssertFalse(gate.claim("tool-1"))
        gate.forget("tool-1")
        XCTAssertTrue(gate.claim("tool-1"))
        gate.disconnect()
        XCTAssertFalse(gate.allowsDispatch)
        XCTAssertFalse(gate.acceptTool(id: "tool-2", window: 1, turn: 2, revision: 2, request: "save"))
    }
}
