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

    @MainActor
    func testStreamingChatShowsFirstTextBeforeCompletion() async throws {
        let lines = AsyncStream<String> { stream in
            stream.yield(": heartbeat")
            stream.yield(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#)
            stream.yield(#"data: {"choices":[{"delta":{"content":"Coffee"}}]}"#)
            stream.yield(#"data: {"choices":[{"delta":{"content":" near 西湖"}}]}"#)
            stream.yield(#"data: {"choices":[]}"#)
            stream.yield("data: [DONE]")
            stream.finish()
        }
        var updates: [String] = []
        let answer = try await DirectOpenAIClient.readStream(lines) { updates.append($0) }
        XCTAssertEqual(updates.first, "Coffee")
        XCTAssertEqual(answer, "Coffee near 西湖")
    }

    func testInterruptedStreamDoesNotBecomeAReply() async {
        for lastLine in ["", #"data: {"error":{"message":"failed"}}"#, "data: bad"] {
            let lines = AsyncStream<String> { stream in
                stream.yield(#"data: {"choices":[{"delta":{"content":"partial"}}]}"#)
                stream.yield(lastLine)
                stream.finish()
            }
            do {
                _ = try await DirectOpenAIClient.readStream(lines) { _ in }
                XCTFail("Expected an incomplete response to fail")
            } catch {
                XCTAssertEqual(error as? DirectAPIError, .invalidResponse)
            }
        }
    }

    func testUnknownFinishReasonCannotCompleteAResponse() {
        let body = #"{"choices":[{"message":{"content":"partial"},"finish_reason":"error"}]}"#
        XCTAssertThrowsError(try DirectOpenAIClient.extractAnswer(from: Data(body.utf8))) { error in
            XCTAssertEqual(error as? DirectAPIError, .invalidResponse)
        }
    }

    func testCutOffReplyCannotBecomeConversationHistory() async {
        let body = #"{"choices":[{"message":{"content":"cut off"},"finish_reason":"length"}]}"#
        XCTAssertThrowsError(try DirectOpenAIClient.extractAnswer(from: Data(body.utf8))) { error in
            XCTAssertEqual(error as? DirectAPIError, .incompleteResponse)
        }
        let lines = AsyncStream<String> { stream in
            stream.yield(#"data: {"choices":[{"delta":{"content":"cut off"}}]}"#)
            stream.yield(#"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#)
            stream.yield("data: [DONE]")
            stream.finish()
        }
        do {
            _ = try await DirectOpenAIClient.readStream(lines) { _ in }
            XCTFail("Truncated stream should fail")
        } catch {
            XCTAssertEqual(error as? DirectAPIError, .incompleteResponse)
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
