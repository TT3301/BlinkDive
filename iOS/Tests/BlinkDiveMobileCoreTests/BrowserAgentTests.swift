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
            .fill(elementID: "e1", label: "Search", text: "BlinkDive"),
            .tap(elementID: "e2", label: "Go")
        ])
        XCTAssertFalse(plan.requiresExtraApproval)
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
    }
}
