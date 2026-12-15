import XCTest
@testable import BlinkDiveMobileCore

final class BrowserAgentTests: XCTestCase {
    private let sampleElements: [WebElement] = [
        WebElement(id: "e1", tag: "input", role: "searchbox", label: "Search", inputType: "search"),
        WebElement(id: "e2", tag: "button", role: "button", label: "Go"),
        WebElement(id: "e3", tag: "button", role: "button", label: "Confirm Payment $24.00")
    ]

    func testPromptStaysWithinPairingUTF16Budget() throws {
        let manyElements = (1...60).map { i in
            WebElement(
                id: "e\(i)",
                tag: "button",
                role: "button",
                label: "Interactive Button Label Number \(i) with Extra Text"
            )
        }
        let prompt = try BrowserAgentPlanner.buildPlanningPrompt(
            goal: "Search for SwiftUI Live Activities and open the documentation",
            pageTitle: "Apple Developer Documentation",
            pageURL: "https://developer.apple.com/documentation/activitykit",
            elements: manyElements
        )
        XCTAssertLessThanOrEqual(prompt.utf16.count, PairingPayload.maxAskQuestionUTF16)
        XCTAssertTrue(prompt.contains("e1[button]"))
    }

    func testGoalKeepsFinalInstructionOrFailsBeforePlanning() throws {
        let goal = String(repeating: "abc ", count: 90) + "Only read the page"
        let prompt = try BrowserAgentPlanner.buildPlanningPrompt(goal: goal, pageTitle: "", pageURL: "", elements: [])
        XCTAssertTrue(prompt.contains(goal))
        XCTAssertThrowsError(try BrowserAgentPlanner.buildPlanningPrompt(
            goal: String(repeating: goal, count: 3), pageTitle: "", pageURL: "", elements: []
        )) { XCTAssertEqual($0 as? BrowserPlanError, .goalTooLong) }
    }

    func testParsesFencedJSONAndValidatesSteps() throws {
        let raw = """
        ```json
        {
          "summary": "Search for BlinkDive",
          "steps": [
            {"type": "fill", "id": "e1", "text": "BlinkDive"},
            {"type": "tap", "id": "e2"}
          ]
        }
        ```
        """
        let plan = try BrowserAgentPlanner.parseAndValidate(rawResponse: raw, elements: sampleElements)
        XCTAssertEqual(plan.summary, "Search for BlinkDive")
        XCTAssertEqual(plan.steps, [
            .fill(elementID: "e1", label: "Search", text: "BlinkDive", snapshot: VerifiedElementSnapshot(element: sampleElements[0])),
            .tap(elementID: "e2", label: "Go", snapshot: VerifiedElementSnapshot(element: sampleElements[1]))
        ])
        XCTAssertFalse(plan.requiresExtraApproval)
    }

    func testExcludesAndBlocksSensitiveEditableControls() throws {
        let sensitiveElements: [WebElement] = [
            WebElement(id: "e1", tag: "input", role: "textbox", label: "Search", inputType: "search"),
            WebElement(id: "e2", tag: "input", role: "textbox", label: "Account Password", inputType: "password"),
            WebElement(id: "e3", tag: "input", role: "textbox", label: "6-digit code", inputType: "text", autocomplete: "one-time-code"),
            WebElement(id: "e4", tag: "input", role: "textbox", label: "Card Number", inputType: "text", autocomplete: "cc-number")
        ]

        let prompt = try BrowserAgentPlanner.buildPlanningPrompt(
            goal: "Search docs",
            pageTitle: "Checkout",
            pageURL: "https://example.com/checkout",
            elements: sensitiveElements
        )
        XCTAssertTrue(prompt.contains("e1[input:search]"))
        XCTAssertFalse(prompt.contains("e2["))
        XCTAssertFalse(prompt.contains("e3["))
        XCTAssertFalse(prompt.contains("e4["))

        for blockedID in ["e2", "e3", "e4"] {
            let planJSON = """
            {"summary":"Fill secret","steps":[{"type":"fill","id":"\(blockedID)","text":"123456"}]}
            """
            XCTAssertThrowsError(try BrowserAgentPlanner.parseAndValidate(rawResponse: planJSON, elements: sensitiveElements)) { error in
                guard case .sensitiveControlBlocked = error as? BrowserPlanError else {
                    XCTFail("Expected sensitiveControlBlocked, got \(error)")
                    return
                }
            }
        }

        // "Shipping address" contains "pin" as a substring and must NOT be falsely blocked,
        // while whole-word and compound OTP/PIN identifiers must be blocked.
        let shippingField = WebElement(id: "e5", tag: "input", role: "textbox", label: "Shipping address", inputType: "text")
        let pinField = WebElement(id: "e6", tag: "input", role: "textbox", label: "Account PIN", inputType: "text")
        let compoundOTP = WebElement(id: "e8", tag: "input", role: "textbox", label: "otp_code", inputType: "text")
        let camelOTP = WebElement(id: "e9", tag: "input", role: "textbox", label: "userOtp", inputType: "text")
        let camelPasscode = WebElement(id: "e10", tag: "input", role: "textbox", label: "passCode", inputType: "text")
        XCTAssertFalse(BrowserAgentPlanner.isSensitiveEditableControl(shippingField))
        XCTAssertTrue(BrowserAgentPlanner.isSensitiveEditableControl(pinField))
        XCTAssertTrue(BrowserAgentPlanner.isSensitiveEditableControl(compoundOTP))
        XCTAssertTrue(BrowserAgentPlanner.isSensitiveEditableControl(camelOTP))
        XCTAssertTrue(BrowserAgentPlanner.isSensitiveEditableControl(camelPasscode))

        // Submit inputs are buttons, not editable fields, and destructive captions still require extra approval.
        let deleteSubmit = WebElement(id: "e7", tag: "input", role: "button", label: "Delete account", inputType: "submit")
        XCTAssertFalse(BrowserAgentPlanner.isSensitiveEditableControl(deleteSubmit))
        let deletePlan = try BrowserAgentPlanner.parseAndValidate(
            rawResponse: #"{"summary":"Delete","steps":[{"type":"tap","id":"e7"}]}"#,
            elements: [deleteSubmit]
        )
        XCTAssertTrue(deletePlan.requiresExtraApproval)
    }

    func testRejectsControlActionsAfterNavigationInSamePlan() {
        let raw = """
        {"summary":"Reload then tap","steps":[{"type":"navigate","url":"https://example.com"},{"type":"tap","id":"e2"}]}
        """
        XCTAssertThrowsError(try BrowserAgentPlanner.parseAndValidate(rawResponse: raw, elements: sampleElements)) { error in
            guard case .targetChanged = error as? BrowserPlanError else {
                XCTFail("Expected targetChanged, got \(error)")
                return
            }
        }
    }

    func testFlagsSensitivePaymentActionForExtraApproval() throws {
        let raw = """
        {"summary":"Pay order","steps":[{"type":"tap","id":"e3"}]}
        """
        let plan = try BrowserAgentPlanner.parseAndValidate(rawResponse: raw, elements: sampleElements)
        XCTAssertTrue(plan.requiresExtraApproval)
        XCTAssertNotNil(plan.riskReason)
    }

    func testBlocksUnsafeURLsAndUnknownElements() {
        let badURL = """
        {"summary":"Run script","steps":[{"type":"navigate","url":"javascript:alert(1)"}]}
        """
        XCTAssertThrowsError(try BrowserAgentPlanner.parseAndValidate(rawResponse: badURL, elements: sampleElements)) { error in
            XCTAssertEqual(error as? BrowserPlanError, .unsafeURL("javascript:alert(1)"))
        }

        let unknownEl = """
        {"summary":"Tap ghost","steps":[{"type":"tap","id":"e99"}]}
        """
        XCTAssertThrowsError(try BrowserAgentPlanner.parseAndValidate(rawResponse: unknownEl, elements: sampleElements)) { error in
            XCTAssertEqual(error as? BrowserPlanError, .unknownElement("e99"))
        }

        // Reversed braces must not crash stripCodeFences; should throw invalidJSON.
        XCTAssertThrowsError(try BrowserAgentPlanner.parseAndValidate(rawResponse: "oops } then {", elements: sampleElements)) { error in
            XCTAssertEqual(error as? BrowserPlanError, .invalidJSON)
        }
    }
}
