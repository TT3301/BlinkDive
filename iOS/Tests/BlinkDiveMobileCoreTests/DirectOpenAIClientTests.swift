import XCTest
@testable import BlinkDiveMobileCore

final class DirectOpenAIClientTests: XCTestCase {
    func testRequiresHTTPSByDefault() {
        let config = DirectAPIConfig(
            endpoint: "http://api.openai.com/v1/chat/completions",
            model: "gpt-4o-mini"
        )
        XCTAssertThrowsError(try DirectOpenAIClient(config: config, apiKey: "sk-test")) { error in
            XCTAssertEqual(error as? DirectAPIError, .httpsRequired)
        }
    }

    func testRejectsWhitespaceInAPIKeyAndEmptyModel() {
        let goodConfig = DirectAPIConfig(
            endpoint: "https://api.openai.com/v1/chat/completions",
            model: "gpt-4o-mini"
        )
        XCTAssertThrowsError(try DirectOpenAIClient(config: goodConfig, apiKey: "sk-bad key")) { error in
            XCTAssertEqual(error as? DirectAPIError, .invalidAPIKey)
        }

        let badModel = DirectAPIConfig(
            endpoint: "https://api.openai.com/v1/chat/completions",
            model: "   "
        )
        XCTAssertThrowsError(try DirectOpenAIClient(config: badModel, apiKey: "sk-ok")) { error in
            XCTAssertEqual(error as? DirectAPIError, .invalidModel)
        }
    }

    func testExtractsChatCompletionsAnswer() throws {
        let sample = """
        {
          "id": "chatcmpl-123",
          "choices": [
            {
              "index": 0,
              "message": { "role": "assistant", "content": "  It is sunny today.  " },
              "finish_reason": "stop"
            }
          ]
        }
        """
        let answer = try DirectOpenAIClient.extractAnswer(from: Data(sample.utf8))
        XCTAssertEqual(answer, "It is sunny today.")
    }
}
