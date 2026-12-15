import Foundation

/// User-supplied OpenAI-compatible HTTPS API configuration.
/// API keys are passed in memory and stored only in iOS Keychain by the app layer.
public struct DirectAPIConfig: Codable, Equatable, Sendable {
    public var endpoint: String
    public var model: String
    public var systemPrompt: String

    public static let defaultEndpoint = "https://api.openai.com/v1/chat/completions"
    public static let defaultModel = "gpt-4o-mini"
    public static let defaultSystemPrompt = """
    You are BlinkDive, a fast, concise voice and screen assistant on iPhone. \
    Answer clearly in 1-3 short sentences suited for speech unless the user asks for detail or structured JSON.
    """

    public init(
        endpoint: String = DirectAPIConfig.defaultEndpoint,
        model: String = DirectAPIConfig.defaultModel,
        systemPrompt: String = DirectAPIConfig.defaultSystemPrompt
    ) {
        self.endpoint = endpoint
        self.model = model
        self.systemPrompt = systemPrompt
    }

    public func validatedURL(allowLoopbackHTTPForTesting: Bool = false) throws -> URL {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              (1...65535).contains(components.port ?? (scheme == "https" ? 443 : 80)),
              let url = components.url else {
            throw DirectAPIError.invalidEndpoint
        }
        if scheme == "https" {
            return url
        }
        if allowLoopbackHTTPForTesting && scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host) {
            return url
        }
        throw DirectAPIError.httpsRequired
    }

    public func validatedModel() throws -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DirectAPIError.invalidModel
        }
        return trimmed
    }
}

public enum DirectAPIError: LocalizedError, Equatable, Sendable {
    case invalidEndpoint
    case httpsRequired
    case invalidModel
    case invalidAPIKey
    case emptyInput
    case redirectBlocked(Int)
    case serverError(statusCode: Int, message: String)
    case invalidResponse
    case incompleteResponse
    case transportError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Enter a valid OpenAI-compatible endpoint URL."
        case .httpsRequired:
            return "Direct API endpoints must use HTTPS."
        case .invalidModel:
            return "Enter a valid model ID."
        case .invalidAPIKey:
            return "API key cannot contain whitespace or control characters."
        case .emptyInput:
            return "Message cannot be empty."
        case .redirectBlocked(let status):
            return "Unexpected redirect (HTTP \(status)) was blocked."
        case .serverError(let status, let message):
            return "API returned HTTP \(status): \(message)"
        case .incompleteResponse:
            return "The reply was cut off. Try a shorter request."
        case .invalidResponse:
            return "Could not read the model's response."
        case .transportError(let detail):
            return "Network error: \(detail)"
        }
    }
}

/// Direct OpenAI-compatible Chat Completions HTTPS client.
/// Uses an ephemeral URLSession and disables redirects so Authorization headers never leak.
public final class DirectOpenAIClient: @unchecked Sendable {
    private let config: DirectAPIConfig
    private let apiKey: String
    private let url: URL
    private let model: String
    private let session: URLSession

    public init(
        config: DirectAPIConfig,
        apiKey: String,
        timeoutInterval: TimeInterval = 45,
        allowLoopbackHTTPForTesting: Bool = false
    ) throws {
        self.config = config
        self.url = try config.validatedURL(allowLoopbackHTTPForTesting: allowLoopbackHTTPForTesting)
        self.model = try config.validatedModel()
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedKey.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw DirectAPIError.invalidAPIKey
        }
        self.apiKey = trimmedKey

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.urlCache = nil
        sessionConfig.httpCookieStorage = nil
        sessionConfig.urlCredentialStorage = nil
        sessionConfig.timeoutIntervalForRequest = timeoutInterval
        sessionConfig.timeoutIntervalForResource = timeoutInterval + 15
        self.session = URLSession(configuration: sessionConfig, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func ask(
        question: String,
        previous: PairingExchange? = nil,
        systemOverride: String? = nil,
        onPartial: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DirectAPIError.emptyInput }
        try Task.checkCancellation()

        var messages: [[String: String]] = [
            ["role": "system", "content": systemOverride ?? config.systemPrompt]
        ]
        if let prev = previous {
            messages.append(["role": "user", "content": prev.question])
            messages.append(["role": "assistant", "content": prev.answer])
        }
        messages.append(["role": "user", "content": trimmed])

        let payload: [String: Any] = [
            "model": model,
            "stream": onPartial != nil,
            "messages": messages
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let response: URLResponse
        do {
            if let onPartial {
                let (bytes, headers) = try await session.bytes(for: request)
                if let http = headers as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   http.mimeType == "text/event-stream" {
                    return try await Self.readStream(bytes.lines, onPartial: onPartial)
                }
                // Some compatible endpoints always return a single JSON object.
                response = headers
                var body = Data()
                for try await byte in bytes { body.append(byte) }
                data = body
            } else {
                (data, response) = try await session.data(for: request)
            }
        } catch let error as DirectAPIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        } catch {
            throw DirectAPIError.transportError(error.localizedDescription)
        }

        try Task.checkCancellation()

        guard let http = response as? HTTPURLResponse else {
            throw DirectAPIError.invalidResponse
        }
        if (300..<400).contains(http.statusCode) {
            throw DirectAPIError.redirectBlocked(http.statusCode)
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = Self.extractErrorMessage(from: data) ??
                HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw DirectAPIError.serverError(statusCode: http.statusCode, message: message)
        }
        return try Self.extractAnswer(from: data)
    }

    static func readStream<Lines: AsyncSequence>(
        _ lines: Lines,
        onPartial: @MainActor @Sendable (String) -> Void
    ) async throws -> String where Lines.Element == String {
        var answer = ""
        var nextUpdate = ContinuousClock.now
        var finished = false
        for try await line in lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" {
                finished = true
                break
            }
            guard let chunk = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                  chunk["error"] == nil, let choices = chunk["choices"] as? [[String: Any]] else {
                throw DirectAPIError.invalidResponse
            }
            // Usage-only chunks have no choices. Role and finish chunks can omit content.
            guard let choice = choices.first else { continue }
            if let reason = choice["finish_reason"] as? String {
                try checkFinishReason(reason)
                finished = true
            }
            guard let delta = choice["delta"] as? [String: Any],
                  let text = delta["content"] as? String, !text.isEmpty else { continue }
            answer += text
            if ContinuousClock.now >= nextUpdate {
                await onPartial(answer)
                nextUpdate = .now + .milliseconds(50)
            }
        }
        try Task.checkCancellation()
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard finished, !trimmed.isEmpty else { throw DirectAPIError.invalidResponse }
        return trimmed
    }

    private static func checkFinishReason(_ reason: String) throws {
        switch reason {
        case "length": throw DirectAPIError.incompleteResponse
        case "stop": break
        default: throw DirectAPIError.invalidResponse
        }
    }

    public static func extractAnswer(from data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["error"] == nil,
              let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw DirectAPIError.invalidResponse
        }
        if let reason = first["finish_reason"] as? String { try checkFinishReason(reason) }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DirectAPIError.invalidResponse }
        return trimmed
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let err = root["error"] as? [String: Any], let msg = err["message"] as? String {
            return msg
        }
        if let err = root["error"] as? String {
            return err
        }
        return nil
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
