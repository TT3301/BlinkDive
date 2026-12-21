import XCTest
@testable import DiveCore

final class ControlTests: XCTestCase {
    let window = Window(pid: 1, id: 10, bounds: CGRect(x: 20, y: 10, width: 700, height: 500))
    let save = Label("Save", CGRect(x: 50, y: 50, width: 60, height: 20))
    let close = Label("Close", CGRect(x: 200, y: 50, width: 60, height: 20))

    func testPauseNeedsFreshQuietAudioAndResetsAfterSpeechOrAGap() {
        var pause = SpeechPause()
        XCTAssertFalse(pause.isQuiet(at: 1.4))
        for tick in 0...20 { pause.sample(rms: 0.08, at: Double(tick) / 10) }
        XCTAssertFalse(pause.isQuiet(at: 2))
        for tick in 21...30 { pause.sample(rms: 0.0001, at: Double(tick) / 10) }
        XCTAssertTrue(pause.isQuiet(at: 3))
        XCTAssertFalse(pause.isQuiet(at: 3.5))
        pause.sample(rms: 0, at: 3.6)
        XCTAssertFalse(pause.isQuiet(at: 3.6))
        for tick in 37...55 { pause.sample(rms: 0.004, at: Double(tick) / 10) }
        XCTAssertTrue(pause.isQuiet(at: 5.5))
        pause.sample(rms: 0.06, at: 5.6)
        XCTAssertFalse(pause.isQuiet(at: 5.6))
    }

    func testUncertainFinalSpeechAndNumericAlternativesRequireReview() {
        XCTAssertTrue(SpeechTurn.requiresReview("Click Save", confidences: [0.95, 0.2], alternatives: []))
        XCTAssertTrue(SpeechTurn.requiresReview("Click Save", confidences: [], alternatives: []))
        XCTAssertTrue(SpeechTurn.requiresReview("Click Project 12", confidences: [0.95],
                                                alternatives: ["Click Project 1 2"]))
        XCTAssertFalse(SpeechTurn.requiresReview("Click Project 12", confidences: [0.95],
                                                 alternatives: ["click Project 12."]))
    }

    func testSearchFocusAndButtonAreDifferentGoals() throws {
        let button = Label("Search", close.rect, actionRole: "AXButton")
        let field = Label("Search", save.rect, actionRole: "AXTextField", isFocused: false)
        let focused = Label("Search", save.rect, actionRole: "AXTextField", isFocused: true)
        let goal = "Focus the search field"
        let screen = [field, button]
        XCTAssertEqual(TargetPreview.resolve(goal, in: screen), .click(field, goal: goal))
        XCTAssertEqual(TargetPreview.resolve("Click the search button", in: screen),
                       .click(button, goal: "Click the search button"))
        XCTAssertEqual(TargetPreview.resolve("Click search", in: screen), .ambiguous)
        XCTAssertEqual(TargetPreview.resolve(goal, in: [focused, button]), .alreadySet)
        XCTAssertEqual(TargetPreview.resolve("Click Search field", in: [focused, button]), .alreadySet)
        XCTAssertEqual(LocalGoal.evaluate("Click the search bar", in: [button]), .missing)
        XCTAssertEqual(LocalGoal.evaluate("Press the Search button", in: [field]), .missing)
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [field, focused]), .ambiguous)
        XCTAssertEqual(LocalGoal.evaluate("Search for invoice.pdf", in: screen), .missing)
        let ocr = Label("Search", save.rect)
        XCTAssertEqual(Label.merge([ocr], [focused]), [focused])
        var control = Control()
        control.stage(.click(field), in: window, ticket: control.ticket, now: 0, localGoal: goal)
        XCTAssertNil(control.take(ticket: control.ticket, in: window, labels: [focused, button], now: 1))
        control.stage(.click(field), in: window, ticket: control.ticket, now: 2, localGoal: goal)
        XCTAssertNil(control.take(ticket: control.ticket, in: window, labels: [button], now: 3))
        let reply = Data(#"{"target":"Search"}"#.utf8)
        for request in [goal, "Search for the file firmware_v1.0.bin", "Click the search box"] {
            XCTAssertThrowsError(try Planner.decode(reply, labels: [button], api: .adapter,
                                                     mode: .target, goal: request))
        }
    }

    func testTypeInRevalidationRequiresTheSameEditableField() {
        let field = Label("Search", save.rect, actionRole: "AXTextField")
        let moved = Label("Search", close.rect, actionRole: "AXTextField")
        let button = Label("Search", save.rect, actionRole: "AXButton")
        var control = Control()
        control.stage(.typeIn(field, "hello", submit: false), in: window, ticket: control.ticket, now: 0)
        XCTAssertEqual(control.take(ticket: control.ticket, in: window, labels: [field], now: 1),
                       .typeIn(field, "hello", submit: false))
        control.stage(.typeIn(field, "hello", submit: false), in: window, ticket: control.ticket, now: 0)
        XCTAssertNil(control.take(ticket: control.ticket, in: window, labels: [moved], now: 1))
        control.stage(.typeIn(field, "hello", submit: false), in: window, ticket: control.ticket, now: 0)
        XCTAssertNil(control.take(ticket: control.ticket, in: window, labels: [button], now: 1))
        let ocr = Label("Search", save.rect)
        control.stage(.typeIn(ocr, "hello", submit: false), in: window, ticket: control.ticket, now: 2)
        XCTAssertEqual(control.take(ticket: control.ticket, in: window, labels: [ocr], now: 3),
                       .typeIn(ocr, "hello", submit: false))
        XCTAssertEqual(LocalGoal.evaluate("Click the search field", in: [ocr]), .found(ocr))
        XCTAssertEqual(TargetPreview.resolve("Click the search field", in: [ocr]),
                       .click(ocr, goal: "Click the search field"))
    }

    func testAppInformationRequiresAnUnambiguousAboutControl() {
        let about = Label("About", save.rect, actionRole: "AXButton")
        let info = Label("App Info", close.rect, actionRole: "AXButton")
        XCTAssertEqual(LocalGoal.evaluate("Show info about this app", in: [about]), .found(about))
        XCTAssertEqual(LocalGoal.evaluate("Show app info", in: [about, info]), .ambiguous)
        XCTAssertEqual(LocalGoal.evaluate("Show info about this file", in: [about]), .missing)
    }

    func testDifferentControlOverClickCenterRevokesProposal() throws {
        let target = Label("Share", save.rect, actionRole: "AXButton")
        let overlay = Label("Export", save.rect.offsetBy(dx: 6, dy: 0), actionRole: "AXMenuButton")
        let screen = [target, overlay]
        XCTAssertEqual(TargetPreview.resolve("Click Share", in: screen), .ambiguous)
        XCTAssertThrowsError(try Workflow(clicks: ["Share"]).resolve(in: screen))
        var control = Control()
        control.stage(.click(target), in: window, ticket: 0, now: 0)
        XCTAssertNil(control.take(ticket: 0, in: window, labels: screen, now: 1))
        let tab = Label("Search", close.rect, actionRole: "AXRadioButton")
        XCTAssertEqual(LocalGoal.evaluate("Open the search bar", in: [tab]), .found(tab))
        XCTAssertEqual(LocalGoal.evaluate("Focus the search bar", in: [tab]), .missing)
    }

    func testIntentAndPartialInput() {
        XCTAssertEqual(Intent.parse("Click Save."), .click("Save."))
        XCTAssertEqual(Intent.parse("CLICK Save"), .click("Save"))
        XCTAssertEqual(Intent.parse("Scroll down"), .scroll(up: false, amount: .lines(5)))
        XCTAssertEqual(Intent.parse("Scroll up a little"), .scroll(up: true, amount: .lines(1)))
        XCTAssertEqual(Intent.parse("Scroll down 3 times"), .scroll(up: false, amount: .lines(3)))
        XCTAssertEqual(Intent.parse("Scroll down three times"), .scroll(up: false, amount: .lines(3)))
        XCTAssertEqual(Intent.parse("Scroll down two pages"), .scroll(up: false, amount: .pages(2)))
        XCTAssertEqual(Intent.parse("Page down"), .scroll(up: false, amount: .pages(1)))
        XCTAssertEqual(Intent.parse("Scroll up half a page"), .scroll(up: true, amount: .pages(0.5)))
        XCTAssertEqual(Intent.parse("Again"), .repeatScroll(scale: 1))
        XCTAssertEqual(Intent.parse("A little more"), .repeatScroll(scale: 0.5))
        XCTAssertEqual(Intent.parse("Back"), .browserCommand(.back))
        XCTAssertEqual(Intent.parse("Reload page"), .browserCommand(.reload))
        XCTAssertEqual(Intent.parse("Open new tab"), .browserCommand(.newTab))
        XCTAssertEqual(Intent.parse("Find"), .browserCommand(.find))
        XCTAssertEqual(Intent.parse("Open the find bar"), .browserCommand(.find))
        XCTAssertEqual(Intent.parse("Next tab"), .browserCommand(.nextTab))
        XCTAssertEqual(Intent.parse("Switch to previous tab"), .browserCommand(.previousTab))
        XCTAssertEqual(Intent.parse("Zoom in"), .browserCommand(.zoomIn))
        XCTAssertEqual(Intent.parse("Undo"), .shortcut(.commandZ))
        XCTAssertEqual(Intent.parse("Redo"), .shortcut(.commandShiftZ))
        XCTAssertTrue(KeyboardShortcut.controlTab.usesControl)
        XCTAssertFalse(KeyboardShortcut.controlTab.usesCommand)
        XCTAssertTrue(KeyboardShortcut.controlShiftTab.usesShift)
        XCTAssertEqual(BrowserCommand.nextTab.shortcut, .controlTab)
        XCTAssertEqual(Intent.parse("Open example.com"), .openAddress("https://example.com"))
        XCTAssertEqual(Intent.parse("Open amazon.com."), .openAddress("https://amazon.com"))
        XCTAssertEqual(Intent.parse("Go to https://example.com/path?q=1"), .openAddress("https://example.com/path?q=1"))
        XCTAssertEqual(Intent.parse("Open not a domain"), .click("not a domain"))
        XCTAssertEqual(Intent.parse("Open https://user@example.com"), .click("https://user@example.com"))
        XCTAssertEqual(Intent.parse("Press Return"), .key(.return))
        XCTAssertEqual(Intent.parse("Press escape"), .key(.escape))
        XCTAssertEqual(Intent.parse("Press right arrow"), .key(.right))
        XCTAssertEqual(Intent.parse("Press command space"), .shortcut(.commandSpace))
        XCTAssertEqual(Intent.parse("Press command shift z"), .shortcut(.commandShiftZ))
        XCTAssertEqual(Intent.parse("Launch Safari"), .openApplication("Safari"))
        XCTAssertEqual(Intent.parse("Open the Visual Studio Code app"), .openApplication("Visual Studio Code"))
        XCTAssertEqual(Intent.parse("Click point 500 250 for blue square"),
                       .clickPoint(x: 500, y: 250, target: "blue square", kind: .single))
        XCTAssertEqual(Intent.parse("Double click point 500 250 for file icon"),
                       .clickPoint(x: 500, y: 250, target: "file icon", kind: .double))
        XCTAssertEqual(Intent.parse("Right click point 500 250"),
                       .clickPoint(x: 500, y: 250, target: nil, kind: .secondary))
        XCTAssertEqual(Intent.parse("Drag point 100 200 to 800 700 for file icon"),
                       .drag(fromX: 100, fromY: 200, toX: 800, toY: 700, target: "file icon"))
        XCTAssertEqual(Intent.parse("Click point 1001 250"), .click("point 1001 250"))
        XCTAssertEqual(Intent.parse("Type hello World"), .type("hello World"))
        XCTAssertEqual(Intent.parse(#"Type "hello World""#), .type("hello World"))
        XCTAssertEqual(Intent.parse("Type hello in the search field"), .typeIn("hello", target: "the search field", submit: false))
        XCTAssertEqual(Intent.parse(#"Type "hello" in the search field"#), .typeIn("hello", target: "the search field", submit: false))
        XCTAssertEqual(Intent.parse("Type hello in the search field then press return"), .typeIn("hello", target: "the search field", submit: true))
        XCTAssertEqual(Intent.parse("Stop!"), .stop)
        XCTAssertEqual(Intent.parse("Click"), .clickAtPointer(.single))
        XCTAssertEqual(Intent.parse("Double click"), .clickAtPointer(.double))
        XCTAssertEqual(Intent.parse("Right click"), .clickAtPointer(.secondary))
        XCTAssertEqual(Intent.parse("Save"), .point("Save"))
        XCTAssertEqual(Intent.parse("Click "), .clickAtPointer(.single))
    }

    func testAmbiguityAndSubstring() {
        let index = LabelIndex([save, close, Label("Save as", .zero)])
        XCTAssertEqual(index.match("Sa ve.", allowSubstring: false), .found(save))
        XCTAssertEqual(index.match("ave", allowSubstring: true), .ambiguous)
        XCTAssertEqual(index.match("Clo", allowSubstring: false), .missing)
        XCTAssertEqual(index.match("", allowSubstring: true), .missing)
        XCTAssertEqual(index.match("Clo", allowSubstring: true), .found(close))
    }

    func testMergeKeepsSeparateButtonsWithTheSameText() {
        let axButton = Label("SAVE", save.rect.insetBy(dx: -10, dy: -6))
        let second = Label("Save", save.rect.offsetBy(dx: 0, dy: 60))
        let labels = Label.merge([save], [axButton, second, close])
        XCTAssertEqual(labels, [save, second, close])
        XCTAssertEqual(LabelIndex(labels).match("Save", allowSubstring: false), .ambiguous)
        XCTAssertEqual(Label.merge([save, close], [axButton]), [save, close])
    }

    func testMergedPreviewKeepsAccessibilitySpellingAndOCRLocation() throws {
        let button = Label("Settings", save.rect, actionRole: "AXButton")
        let recognized = Label("settings", save.rect.insetBy(dx: 3, dy: 2))
        let merged = Label.merge([recognized], [button])
        let target = try Workflow(clicks: ["Settings"]).resolve(in: merged)
        XCTAssertEqual(target.text, button.text)
        XCTAssertEqual(target.rect, recognized.rect)
        XCTAssertEqual(target.actionRole, button.actionRole)
        XCTAssertEqual(Action.click(target).description, Action.click(button).description)
    }

    func testMergingTextKeepsOverlappingControlsDistinct() throws {
        let field = Label("Search", save.rect, actionRole: "AXTextField")
        let button = Label("Search", save.rect.offsetBy(dx: 8, dy: 0), actionRole: "AXButton")
        let ocr = Label("Search", save.rect.insetBy(dx: 3, dy: 3))
        for controls in [[field, button], [button, field]] {
            let labels = Label.merge([ocr], controls)
            XCTAssertEqual(labels.count, 2)
            XCTAssertEqual(TargetPreview.resolve("Focus the search field", in: labels), .ambiguous)
            XCTAssertEqual(TargetPreview.resolve("Click the Search button", in: labels), .ambiguous)
            XCTAssertThrowsError(try Workflow(clicks: ["Search"]).resolve(in: labels))
        }
    }

    func testOCRCannotMoveTheClickOutsideTheControl() {
        let button = Label("Save", save.rect, actionRole: "AXButton")
        let offset = Label("Save", save.rect.offsetBy(dx: 45, dy: 0))
        let merged = Label.merge([offset], [button])
        XCTAssertTrue(merged.contains(button))
        XCTAssertEqual(TargetPreview.resolve("Click Save", in: merged), .ambiguous)
        let obscured = Label("Archive", save.rect)
        XCTAssertEqual(TargetPreview.resolve("Click Archive", in: [obscured, button]), .ambiguous)
    }

    func testCorrectionPreservesLiteralDictation() {
        XCTAssertEqual(Intent.parse("Click Save, actually click Discard"), .click("Discard"))
        XCTAssertEqual(Intent.parse("Click Save I mean Print"), .click("Print"))
        XCTAssertEqual(Intent.parse("Find Save actually stop"), .stop)
        XCTAssertEqual(Intent.parse("Type I mean Save"), .type("I mean Save"))
    }

    func testSpokenCorrectionRevokesFirstTargetThroughPauseAndRollback() {
        let printButton = Label("Print", close.rect, actionRole: "AXButton")
        let buttons = [Label("Save", save.rect, actionRole: "AXButton"), printButton]
        var turn = SpeechTurn()
        XCTAssertEqual(turn.receive("Click"), .waiting)
        XCTAssertEqual(turn.receive("Click save"), .command("Click save"))
        XCTAssertEqual(turn.receive("Click save actually"), .waiting)
        XCTAssertEqual(turn.receive("Click save"), .waiting)
        XCTAssertEqual(turn.receive("Click save actually click"), .waiting)
        guard case .command(let command) = turn.receive("Click save actually print") else {
            return XCTFail("Expected the revised command")
        }
        XCTAssertEqual(command, "click print")
        XCTAssertEqual(TargetPreview.resolve(command, in: buttons), .click(printButton, goal: command))
        XCTAssertEqual(turn.receive("Click save actually print I mean"), .waiting)
        XCTAssertEqual(turn.receive("Click save actually print I mean stop"), .stop)
    }

    func testRollbackAfterBatchedCorrections() {
        var turn = SpeechTurn()
        XCTAssertEqual(turn.receive("Click Save actually Print I mean Export"), .command("click Export"))
        XCTAssertEqual(turn.receive("Click Save"), .waiting)
        XCTAssertEqual(turn.receive("Save"), .waiting)
        XCTAssertEqual(turn.receive("Click Print"), .waiting)
        XCTAssertEqual(turn.receive("Click Save actually Print"), .waiting)
        XCTAssertEqual(turn.receive("Click Save actually Print I mean Save"), .command("click Save"))
        XCTAssertEqual(turn.receive("Click Save cancel"), .stop)
        XCTAssertEqual(turn.receive("Click Cancel"), .command("Click Cancel"))
    }

    func testSpokenCorrectionWithPunctuationAndLiteralInput() {
        var turn = SpeechTurn()
        XCTAssertEqual(turn.receive("Click Save… actually, Print"), .command("click Print"))
        XCTAssertEqual(turn.receive("Click Save, I mean—find Print"), .command("find Print"))
        XCTAssertEqual(turn.receive("Click Save actually, please stop."), .stop)
        XCTAssertEqual(turn.receive("Click Save stop"), .stop)
        XCTAssertEqual(turn.receive("Click Stop"), .command("Click Stop"))
        XCTAssertEqual(turn.receive("Type I mean stop"), .command("Type I mean stop"))
        XCTAssertEqual(turn.receive("Type actually"), .command("Type actually"))
    }

    func testRewordedRollbackCannotReviveAnEarlierCorrection() {
        var turn = SpeechTurn()
        XCTAssertEqual(turn.receive("Click Save actually Print I mean Export"), .command("click Export"))
        XCTAssertEqual(turn.receive("Click Save, actually, Print."), .waiting)
        XCTAssertEqual(turn.receive("Click Save actually click Print"), .waiting)
        XCTAssertEqual(turn.receive("Click Save I mean press Print"), .waiting)
        XCTAssertEqual(turn.receive("Save, actually Print"), .waiting)
        XCTAssertEqual(turn.receive("Click Save actually Print I mean"), .waiting)
        XCTAssertEqual(turn.receive("Click Save actually Print I mean Save"), .command("click Save"))
        XCTAssertEqual(turn.receive("Click Save actually Print I mean Export actually Print"),
                       .command("click Print"))
        var plain = SpeechTurn()
        XCTAssertEqual(plain.receive("Save actually Print I mean Export"), .command("Export"))
        XCTAssertEqual(plain.receive("Print"), .waiting)
        XCTAssertEqual(plain.receive("Save, actually, Print"), .waiting)
    }

    func testChainedVerbCorrectionsAndQuestionSwitchInSpeechTurn() {
        var turn = SpeechTurn()
        XCTAssertEqual(
            turn.receive("Click Save actually find Print I mean Export"),
            .command("find Export")
        )
        XCTAssertEqual(
            Intent.parse("Click Save actually find Print I mean Export"),
            .point("Export")
        )
        XCTAssertEqual(
            turn.receive("Click Save actually find Print"),
            .waiting
        )

        var askTurn = SpeechTurn()
        XCTAssertEqual(askTurn.receive("Click Save"), .command("Click Save"))
        XCTAssertEqual(
            askTurn.receive("Click Save actually ask what time is it"),
            .command("ask what time is it")
        )
        XCTAssertTrue(askTurn.asking)
        XCTAssertEqual(
            askTurn.receive("Click Save actually ask what time is it I mean what date is it"),
            .command("ask what date is it")
        )
        XCTAssertEqual(askTurn.receive("Click Save"), .waiting)

        XCTAssertEqual(
            Intent.parse("Click Save actually ask how to click Save then click Print"),
            .ask("how to click Save then click Print", followUp: false)
        )
    }

    func testQuestionPreservesWordsThatSoundLikeCorrections() {
        for question in ["Ask why is this actually necessary?", "Follow up: what do I mean by this?"] {
            var turn = SpeechTurn()
            XCTAssertEqual(turn.receive(question), .command(question))
            XCTAssertEqual(turn.receive("Click Save"), .waiting)
        }
    }

    func testEquivalentCommandIgnoresPunctuationAndCaseButKeepsTypeLiteral() {
        XCTAssertTrue(SpeechTurn.isEquivalentCommand("click save", "Click Save."))
        XCTAssertTrue(SpeechTurn.isEquivalentCommand("Ask what time", "ask what time?"))
        XCTAssertFalse(SpeechTurn.isEquivalentCommand("click save", "click cancel"))
        XCTAssertFalse(SpeechTurn.isEquivalentCommand("click save", "find save"))
        XCTAssertFalse(SpeechTurn.isEquivalentCommand("Click Subscribe", "Open Subscribe"))
        XCTAssertFalse(SpeechTurn.isEquivalentCommand("Click Project 12", "Click Project 1 2"))
        XCTAssertFalse(SpeechTurn.isEquivalentCommand("Click Send", "Click Send,"))
        XCTAssertFalse(SpeechTurn.isEquivalentCommand("Type hello", "Type hello "))
        XCTAssertFalse(SpeechTurn.isEquivalentCommand("Type hello", "Type hello."))
        XCTAssertTrue(SpeechTurn.isEquivalentCommand("Type hello ", "Type hello "))
    }

    func testRevisionDuringObservation() {
        var control = Control()
        let first = control.interrupt()
        let second = control.interrupt()
        XCTAssertFalse(control.stage(.click(save), in: window, ticket: first, now: 0))
        XCTAssertTrue(control.stage(.click(close), in: window, ticket: second, now: 0))
        XCTAssertNil(control.take(ticket: first, in: window, labels: [save], now: 1))
        XCTAssertEqual(control.take(ticket: second, in: window, labels: [close], now: 1), .click(close))
        XCTAssertNil(control.take(ticket: second, in: window, labels: [close], now: 1))
    }

    func testTargetMovementAndDisappearance() {
        let moved = Label("Save", save.rect.offsetBy(dx: 70, dy: 0))
        for labels in [[], [close], [moved], [save, moved]] {
            var control = Control()
            control.stage(.click(save), in: window, ticket: 0, now: 0)
            XCTAssertNil(control.take(ticket: 0, in: window, labels: labels, now: 1))
        }
    }

    func testMinorOCRJitter() {
        let fresh = Label("Save", save.rect.offsetBy(dx: 1, dy: 1))
        var control = Control()
        control.stage(.click(save), in: window, ticket: 0, now: 0)
        XCTAssertEqual(control.take(ticket: 0, in: window, labels: [fresh], now: 1), .click(fresh))
    }

    func testCaptureBadgeCandidateIsBoundedToSameApplicationAndCorner() {
        let rect = CGRect(x: 30, y: 20, width: 66, height: 20)
        XCTAssertTrue(Window(pid: 1, id: 11, bounds: rect).resemblesCaptureBadge(on: window))
        for other in [Window(pid: 2, id: 11, bounds: rect),
                      Window(pid: 1, id: 10, bounds: rect),
                      Window(pid: 1, id: 11, bounds: rect.offsetBy(dx: 0, dy: 80)),
                      Window(pid: 1, id: 11, bounds: rect.offsetBy(dx: -20, dy: 0)),
                      Window(pid: 1, id: 11, bounds: window.bounds)] {
            XCTAssertFalse(other.resemblesCaptureBadge(on: window))
        }
    }

    func testScrollAmountUsesViewportHeight() {
        let window = Window(pid: 1, id: 10, bounds: CGRect(x: 0, y: 0, width: 800, height: 400))
        XCTAssertEqual(ScrollAmount.lines(0).lines(in: window), 1)
        XCTAssertEqual(ScrollAmount.lines(99).lines(in: window), 10)
        XCTAssertEqual(ScrollAmount.pages(1).lines(in: window), 9)
        XCTAssertEqual(ScrollAmount.pages(0.5).lines(in: window), 4)
    }

    func testBrowserApplicationMatching() {
        for name in ["Safari", "Google Chrome", "Google Chrome Canary", "Firefox", "Microsoft Edge Beta", "Arc"] {
            XCTAssertTrue(BrowserMatch.isBrowser(name), name)
        }
        for name in ["Notes", "TextEdit", "Safari Installer", nil] {
            XCTAssertFalse(BrowserMatch.isBrowser(name), name ?? "nil")
        }
    }

    func testWindowSwitchAndExpiry() {
        for other in [Window(pid: 2, id: 10, bounds: window.bounds),
                      Window(pid: 1, id: 11, bounds: window.bounds),
                      Window(pid: 1, id: 10, bounds: window.bounds.offsetBy(dx: 1, dy: 0))] {
            var control = Control()
            control.stage(.type("hello"), in: window, ticket: 0, now: 1)
            XCTAssertNil(control.take(ticket: 0, in: other, labels: [], now: 2))
        }
        var control = Control()
        control.stage(.scroll(up: true, lines: 5), in: window, ticket: 0, now: 1)
        XCTAssertNil(control.take(ticket: 0, in: window, labels: [], now: 14))
    }

    func testStopDuringValidation() {
        var control = Control()
        control.stage(.click(save), in: window, ticket: 0, now: 1)
        control.interrupt()
        XCTAssertNil(control.take(ticket: 0, in: window, labels: [save], now: 2))
    }

    func testDialogContextMustSurviveConfirmation() {
        let button = Label("Close", close.rect, actionRole: "AXButton")
        let title = Label("Help", save.rect)
        let goal = "Close the Help window."
        XCTAssertEqual(LocalGoal.resolve(goal, in: [button, title]), .found(button))
        for changed in [[button], [button, Label("Help", title.rect, actionRole: "AXLink")],
                        [button, Label("Billing", title.rect)], [button, title, Label(goal, save.rect)]] {
            var control = Control()
            control.stage(.click(button), in: window, ticket: 0, now: 0, localGoal: goal)
            XCTAssertNil(control.take(ticket: 0, in: window, labels: changed, now: 1))
            XCTAssertNil(control.pending)
            control.stage(.click(button), in: window, ticket: 1, now: 2)
            XCTAssertEqual(control.take(ticket: 1, in: window, labels: [button], now: 3), .click(button))
        }
    }

    func testContextualButtonsLoseApprovalWhenTheirDialogChanges() {
        let cancel = Label("Cancel", close.rect, actionRole: "AXButton")
        let cases: [(String, Label, [Label])] = [
            ("Sign in to Cloud Drive", Label("Sign_In", save.rect, actionRole: "AXButton"),
             [Label("Cloud Drive", .zero, isStaticText: true)]),
            ("Cancel exporting annual reports", cancel,
             [Label("Export annual reports", .zero, isStaticText: true)]),
            ("Confirm the selected output folder", Label("Choose", save.rect, actionRole: "AXButton"),
             [cancel, Label("New Folder", .zero, actionRole: "AXButton"),
              Label("Where:", .zero, actionRole: "AXPopUpButton")]),
            ("Log in to my Example account", Label("Sign In", save.rect, actionRole: "AXButton"),
             [Label("Example Login", .zero, isStaticText: true), Label("Email", .zero, isStaticText: true)])
        ]
        for (goal, button, context) in cases {
            let labels = [button] + context
            XCTAssertEqual(TargetPreview.resolve(goal, in: labels), .click(button, goal: goal))
            for index in context.indices {
                var changed = context
                changed.remove(at: index)
                var control = Control()
                control.stage(.click(button), in: window, ticket: 0, now: 0, localGoal: goal)
                XCTAssertNil(control.take(ticket: 0, in: window, labels: [button] + changed, now: 1))
            }
        }
    }

    func testAllowPreferenceRequiresExactUncheckedBox() {
        let goal = "Allow desktop notifications"
        func box(_ value: Bool?) -> Label {
            Label("Allow_desktop_notifications", save.rect, actionRole: "AXCheckBox", isChecked: value)
        }
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [box(false)]), .found(box(false)))
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [box(true)]), .alreadySet)
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [box(nil)]), .unknownState)
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [Label("Allow", save.rect, actionRole: "AXButton")]), .missing)
    }

    func testNavigationNamesPreserveRoleAndAmbiguity() {
        let folders = Label("Folders", save.rect, actionRole: "AXRadioButton")
        let folder = Label("Folder", close.rect, actionRole: "AXTab")
        let goal = "Open folder settings"
        XCTAssertEqual(LocalGoal.resolve(goal, in: [folders]), .found(folders))
        XCTAssertEqual(LocalGoal.resolve(goal, in: [folders, folder]), .ambiguous)
        XCTAssertEqual(LocalGoal.resolve(goal, in: [Label("Folders", save.rect, actionRole: "AXButton")]), .missing)
        XCTAssertEqual(LocalGoal.resolve("Show the folders view", in: [folders]), .found(folders))
        let back = Label("Back", close.rect, actionRole: "AXButton")
        XCTAssertEqual(LocalGoal.resolve("Go back to the previous screen", in: [back]), .found(back))
        let alternative = Label("Return", save.rect, actionRole: "AXButton")
        XCTAssertEqual(LocalGoal.resolve("Go back to the previous screen", in: [back, alternative]), .ambiguous)
        XCTAssertEqual(LocalGoal.resolve("Go back to the previous billing screen", in: [back]), .missing)
    }

    func testFolderHistoryAndSettingsTabRecheckContext() {
        let back = Label("Back", close.rect, actionRole: "AXButton")
        let cancel = Label("Cancel", save.rect, actionRole: "AXButton")
        let whereMenu = Label("Where:", .zero, actionRole: "AXPopUpButton")
        let goal = "Go to the previous folder"
        XCTAssertEqual(LocalGoal.resolve(goal, in: [back, cancel, whereMenu]), .found(back))
        XCTAssertEqual(LocalGoal.resolve(goal, in: [back, cancel]), .missing)
        XCTAssertEqual(LocalGoal.resolve(goal, in: [whereMenu, cancel, Label("Back", close.rect)]), .missing)
        var control = Control()
        control.stage(.click(back), in: window, ticket: 0, now: 0, localGoal: goal)
        XCTAssertNil(control.take(ticket: 0, in: window, labels: [back, cancel], now: 1))

        let general = Label("General", save.rect, actionRole: "AXTab")
        let settings = Label("Settings", close.rect, actionRole: "AXRadioButton")
        XCTAssertEqual(LocalGoal.resolve("Open the General settings tab", in: [general]), .found(general))
        XCTAssertEqual(LocalGoal.resolve("View General preferences", in: [general, settings]), .ambiguous)
        XCTAssertEqual(LocalGoal.resolve("Open General tab for app settings", in: [general, settings]), .found(general))
        XCTAssertEqual(LocalGoal.resolve("Open General settings tab", in: [
            Label("General", save.rect, actionRole: "AXButton")
        ]), .missing)
    }

    func testSelectedSettingsTabDisambiguatesSiblingUntilStateChanges() {
        let goal = "Open the Bluetooth settings"
        let bluetooth = Label("Bluetooth", save.rect, actionRole: "AXRadioButton", isChecked: false)
        let active = Label("Settings", close.rect, actionRole: "AXRadioButton", isChecked: true)
        let inactive = Label("Settings", close.rect, actionRole: "AXRadioButton", isChecked: false)
        let anotherRow = Label("Settings", close.rect.offsetBy(dx: 0, dy: 40),
                               actionRole: "AXRadioButton", isChecked: true)
        XCTAssertEqual(TargetPreview.resolve(goal, in: [bluetooth, active]), .click(bluetooth, goal: goal))
        XCTAssertEqual(TargetPreview.resolve(goal, in: [bluetooth, inactive]), .ambiguous)
        XCTAssertEqual(TargetPreview.resolve(goal, in: [bluetooth, anotherRow]), .ambiguous)
        var control = Control()
        control.stage(.click(bluetooth), in: window, ticket: 0, now: 0, localGoal: goal)
        XCTAssertNil(control.take(ticket: 0, in: window, labels: [bluetooth, inactive], now: 1))
    }

    func testFileFormatPaneRequiresASingleMatchingTab() {
        let goal = "Show archive file format settings"
        let formats = Label("Archive_Formats", save.rect, actionRole: "AXRadioButton")
        let button = Label("File_Format", close.rect, actionRole: "AXButton")
        XCTAssertEqual(TargetPreview.resolve(goal, in: [formats, button]), .click(formats, goal: goal))
        XCTAssertEqual(LocalGoal.resolve(goal, in: [formats,
            Label("Archive File Formats", close.rect, actionRole: "AXTab")
        ]), .ambiguous)
        XCTAssertEqual(LocalGoal.resolve(goal, in: [
            Label("Archive Formats", save.rect, actionRole: "AXButton")
        ]), .missing)
        XCTAssertEqual(LocalGoal.resolve("Show image file format settings", in: [formats]), .missing)
    }

    func testTypedCorrectionReplacesTheVerbForLocalAndModelDecisions() {
        let purchase = Label("Purchase", save.rect, actionRole: "AXButton")
        let revised = "Click Save, actually return to the purchase screen"
        XCTAssertEqual(TargetPreview.resolve(revised, in: [purchase]), .ambiguous)
        XCTAssertEqual(LocalGoal.resolve(revised, in: [purchase]), .ambiguous)
        XCTAssertEqual(TargetPreview.resolve("Open Settings, actually click Purchase", in: [purchase]),
                       .click(purchase, goal: "click Purchase"))
        XCTAssertEqual(TargetPreview.resolve("Click Save, actually open the reports", in: []),
                       .unmatched("open the reports", explicitTask: false))
        XCTAssertEqual(TargetPreview.resolve("Click Save, actually…", in: [save]), .missing)
        XCTAssertEqual(Intent.parse("Type Save, actually click Print"), .type("Save, actually click Print"))
    }

    func testNavigationDoesNotAuthorizePurchasesOrFilePreferences() {
        let purchase = Label("Purchase", save.rect, actionRole: "AXButton")
        let back = Label("Back_to_buy_screen", close.rect, actionRole: "AXButton")
        let goal = "Return to the purchase screen"
        XCTAssertEqual(TargetPreview.resolve(goal, in: [purchase, back]), .ambiguous)
        XCTAssertEqual(TargetPreview.resolve("Open the leftmost Purchase button", in: [
            purchase, Label("Purchase", close.rect, actionRole: "AXButton")
        ]), .ambiguous)
        XCTAssertEqual(TargetPreview.resolve("Click Purchase", in: [purchase]), .click(purchase, goal: "Click Purchase"))
        let preference = Label("Open_Gif", save.rect, actionRole: "AXCheckBox", isChecked: false)
        XCTAssertEqual(TargetPreview.resolve("Open a GIF file", in: [preference]), .ambiguous)
    }

    func testCancelRequiresMatchingFileDialog() {
        let cancel = Label("Cancel", close.rect, actionRole: "AXButton")
        let picker = [cancel, Label("Where:", save.rect), Label("Open", .zero)]
        let saver = [cancel, Label("Save As:", save.rect), save]
        let goal = "Cancel the file selection dialog"
        XCTAssertEqual(LocalGoal.resolve(goal, in: picker), .found(cancel))
        XCTAssertEqual(LocalGoal.resolve("Cancel folder selection", in: picker), .found(cancel))
        XCTAssertEqual(LocalGoal.resolve("Cancel folder selection", in: saver), .missing)
        XCTAssertEqual(LocalGoal.resolve(goal, in: saver), .missing)
        XCTAssertEqual(LocalGoal.resolve("Cancel saving the file", in: saver), .found(cancel))
        XCTAssertEqual(LocalGoal.resolve("Cancel saving the file", in: picker), .missing)
        XCTAssertEqual(LocalGoal.resolve("Cancel the subscription", in: picker), .missing)
        XCTAssertEqual(Intent.parse("Cancel"), .stop)
        var control = Control()
        control.stage(.click(cancel), in: window, ticket: 0, now: 0, localGoal: goal)
        XCTAssertEqual(control.take(ticket: 0, in: window, labels: picker, now: 1), .click(cancel))
    }

    func testPickerAndNavigationRequireAnUnambiguousContext() {
        let open = Label("Open", save.rect, actionRole: "AXButton")
        let cancel = Label("Cancel", close.rect, actionRole: "AXButton")
        let picker = [open, cancel, Label("Where:", .zero)]
        let goal = "Open the selected file"
        XCTAssertEqual(LocalGoal.resolve(goal, in: picker), .found(open))
        XCTAssertEqual(LocalGoal.resolve(goal, in: [open, cancel]), .missing)
        XCTAssertEqual(LocalGoal.resolve("Open the selected file after saving", in: picker), .missing)
        let next = Label("Next", save.rect, actionRole: "AXButton")
        let proceed = Label("Continue", close.rect, actionRole: "AXButton")
        XCTAssertEqual(LocalGoal.resolve("Go to the next step", in: [next, proceed]), .ambiguous)
        XCTAssertEqual(LocalGoal.resolve("Continue to the next step", in: [proceed]), .found(proceed))
        XCTAssertEqual(LocalGoal.resolve("Continue without registration", in: [proceed]), .missing)
    }

    func testModelChoiceLosesSupportWhenMoreSpecificControlAppears() throws {
        let add = Label("Add", save.rect, actionRole: "AXButton")
        let folder = Label("Add Folder", close.rect, actionRole: "AXButton")
        let goal = "Add a folder"
        let reply = Data(#"{"target":"Add"}"#.utf8)
        XCTAssertNoThrow(try Planner.decode(reply, labels: [add], api: .adapter, mode: .target, goal: goal))
        var control = Control()
        control.stage(.click(add), in: window, ticket: 0, now: 0, modelGoal: goal)
        XCTAssertNil(control.take(ticket: 0, in: window, labels: [add, folder], now: 1))
        control.stage(.click(add), in: window, ticket: 1, now: 2, modelGoal: goal)
        XCTAssertEqual(control.take(ticket: 1, in: window, labels: [add], now: 3), .click(add))
    }

    func testFreeContinuationExcludesTrials() {
        let free = Label("Continue_For_Free", save.rect, actionRole: "AXButton")
        let trial = Label("Start free trial", close.rect, actionRole: "AXButton")
        let goal = "Continue for free without subscribing"
        XCTAssertEqual(LocalGoal.resolve(goal, in: [free, trial]), .found(free))
        XCTAssertEqual(LocalGoal.resolve(goal, in: [trial]), .missing)
    }

    func testGoalParaphrasesRespectCompetingControls() {
        let settings = Label("Settings", save.rect, actionRole: "AXButton")
        let prefs = Label("Preferences…", close.rect, actionRole: "AXButton")
        let request = "I'd like to open app preferences."
        XCTAssertEqual(LocalGoal.resolve(request, in: [settings]), .found(settings))
        XCTAssertEqual(LocalGoal.resolve(request, in: [prefs]), .found(prefs))
        XCTAssertEqual(LocalGoal.resolve(request, in: [prefs, settings]), .ambiguous)
        XCTAssertEqual(LocalGoal.resolve("Open Bluetooth settings", in: [settings]), .missing)
        XCTAssertEqual(LocalGoal.resolve("Could you take me to the Settings page?", in: [settings]), .found(settings))
        XCTAssertEqual(LocalGoal.resolve("Find Settings", in: [settings]), .missing)
        XCTAssertEqual(Intent.parse("I want to type actually stop"), .type("actually stop"))
        XCTAssertEqual(Intent.parse("Task open my mail, actually stop"), .stop)
        XCTAssertEqual(Intent.parse("Follow Target for 60 seconds, I mean cancel"), .stop)
    }

    func testDismissRequiresErrorContextAtConfirmation() {
        let ok = Label("OK", save.rect, actionRole: "AXButton")
        let error = Label("An error occurred", close.rect)
        let goal = "Dismiss the error message"
        XCTAssertEqual(LocalGoal.resolve(goal, in: [ok, error]), .found(ok))
        XCTAssertEqual(LocalGoal.resolve(goal, in: [ok]), .missing)
        var control = Control()
        control.stage(.click(ok), in: window, ticket: 0, now: 0, localGoal: goal)
        XCTAssertNil(control.take(ticket: 0, in: window, labels: [ok], now: 1))
        let generic = Label("Close", close.rect, actionRole: "AXButton")
        XCTAssertEqual(LocalGoal.resolve("Close the window", in: [generic]), .missing)
    }

    func testCheckboxGoalRechecksStateBeforeClick() {
        let goal = "Please turn on notifications"
        let off = Label("Notifications", save.rect, actionRole: "AXCheckBox", isChecked: false)
        let on = Label("Notifications", save.rect, actionRole: "AXCheckBox", isChecked: true)
        let unknown = Label("Notifications", save.rect, actionRole: "AXCheckBox")
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [off]), .found(off))
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [on]), .alreadySet)
        XCTAssertEqual(LocalGoal.evaluate(goal, in: [unknown]), .unknownState)
        XCTAssertEqual(LocalGoal.evaluate("Switch notifications off", in: [on]), .found(on))
        XCTAssertEqual(LocalGoal.evaluate("Disable notifications", in: [off]), .alreadySet)
        XCTAssertEqual(LocalGoal.evaluate("Enable notifications", in: [off, on]), .ambiguous)
        XCTAssertEqual(Label.merge([Label("Notifications", save.rect)], [on]), [on])
        var control = Control()
        control.stage(.click(off), in: window, ticket: 0, now: 0, localGoal: goal)
        XCTAssertNil(control.take(ticket: 0, in: window, labels: [on], now: 1))
    }

    func testPreviewPrioritizesActionsAndKeepsFindReadOnly() {
        let goal = "Sign in with Apple"
        let button = Label(goal, save.rect, actionRole: "AXButton")
        XCTAssertEqual(TargetPreview.resolve(goal, in: [button]), .click(button, goal: goal))
        XCTAssertEqual(TargetPreview.resolve("Could you find Sign in with Apple?", in: [button]), .highlight(button))
        XCTAssertEqual(TargetPreview.resolve("Task find Save", in: []), .missing)
        XCTAssertEqual(TargetPreview.resolve("Find Save", in: []), .missing)
        XCTAssertEqual(TargetPreview.resolve("Save", in: [save]), .highlight(save))
        XCTAssertEqual(TargetPreview.resolve("Click Save", in: [save]), .click(save, goal: nil))
        XCTAssertEqual(TargetPreview.resolve("Task review my changes", in: []),
                       .unmatched("review my changes", explicitTask: true))
        let other = Label("Settings", close.rect, actionRole: "AXButton")
        let prefs = Label("Preferences", save.rect, actionRole: "AXButton")
        XCTAssertEqual(TargetPreview.resolve("Open Settings", in: [other, prefs]), .ambiguous)
        let correction = "Open Settings, actually find Preferences"
        XCTAssertEqual(TargetPreview.resolve(correction, in: [other, prefs]), .highlight(prefs))
    }

    func testDirectionalPreviewRejectsReorderingAndOverlappingButtons() {
        let left = Label("Save", save.rect, actionRole: "AXButton")
        let right = Label("Save", close.rect, actionRole: "AXButton")
        let goal = "Click the Save button on the right"
        let labels = [right, left]
        XCTAssertEqual(TargetPreview.resolve("Click Save", in: labels), .ambiguous)
        XCTAssertEqual(TargetPreview.resolve(goal, in: labels), .click(right, goal: goal))
        XCTAssertEqual(LocalGoal.resolve("Press the leftmost Save", in: labels), .found(left))
        XCTAssertEqual(LocalGoal.resolve("Press the bottommost Save", in: labels), .ambiguous)
        let overlapping = Label("Save", close.rect.offsetBy(dx: -12, dy: 100), actionRole: "AXButton")
        XCTAssertEqual(TargetPreview.resolve(goal, in: labels + [overlapping]), .ambiguous)
        let newRight = Label("Save", close.rect.offsetBy(dx: 100, dy: 0), actionRole: "AXButton")
        for updated in [labels, [right], [right, newRight]] {
            var control = Control()
            control.stage(.click(right), in: window, ticket: 0, now: 0, localGoal: goal)
            XCTAssertEqual(control.take(ticket: 0, in: window, labels: updated, now: 1),
                           updated == labels ? .click(right) : nil)
        }
    }

    func testRepeatedOpenRequiresStableCardTitles() {
        let title = Label("Sample Reader", save.rect, isStaticText: true)
        let neighbor = Label("Editor", close.rect, isStaticText: true)
        let left = Label("Open", save.rect.offsetBy(dx: 0, dy: 56), actionRole: "AXButton")
        let right = Label("Open", close.rect.offsetBy(dx: 0, dy: 56), actionRole: "AXButton")
        let labels = [right, title, neighbor, left]
        let goal = "Open Sample Reader"
        XCTAssertEqual(TargetPreview.resolve(goal, in: labels), .click(left, goal: goal))
        XCTAssertEqual(LocalGoal.resolve(goal, in: [title, left, right]), .missing)
        XCTAssertEqual(LocalGoal.resolve(goal, in: [title, left]), .missing)
        XCTAssertEqual(LocalGoal.resolve(goal, in: labels + [title]), .ambiguous)
        let swapped = [right, left, Label(title.text, neighbor.rect, isStaticText: true),
                       Label(neighbor.text, title.rect, isStaticText: true)]
        var control = Control()
        control.stage(.click(left), in: window, ticket: 0, now: 0, localGoal: goal)
        XCTAssertNil(control.take(ticket: 0, in: window, labels: swapped, now: 1))
    }
}
