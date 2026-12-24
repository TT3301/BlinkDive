import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Wire formats are independent of model names and hosting providers.
public enum ModelAPI: String, CaseIterable, Sendable {
    case chat, responses, messages, gemini, ollama, jev, laya, adapter

    public var title: String {
        switch self {
        case .chat: return "Chat Completions (OpenAI compatible)"
        case .responses: return "OpenAI Responses"
        case .messages: return "Anthropic Messages"
        case .gemini: return "Gemini generateContent"
        case .ollama: return "Ollama Chat"
        case .jev: return "TypeSafe Jev (one control)"
        case .laya: return "Laya (local decision model)"
        case .adapter: return "Custom JSON adapter"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .chat: return "http://127.0.0.1:11434/v1/chat/completions"
        case .responses: return "https://api.openai.com/v1/responses"
        case .messages: return "https://api.anthropic.com/v1/messages"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent"
        case .ollama: return "http://127.0.0.1:11434/api/chat"
        case .jev: return "https://api.typesafe.ai/v1/systemone"
        case .laya: return "http://127.0.0.1:8000/v1/systemone"
        case .adapter: return "http://127.0.0.1:8080/plan"
        }
    }

    func url(endpoint: String, model: String) throws -> URL {
        var address = endpoint
        if self == .jev && endpoint != defaultEndpoint { throw WorkflowError.endpoint }
        if self == .gemini {
            guard endpoint.hasSuffix("/{model}:generateContent"),
                  model.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$"#, options: .regularExpression) != nil
            else { throw WorkflowError.endpoint }
            address = String(endpoint.dropLast("{model}:generateContent".count)) + model + ":generateContent"
        }
        guard address.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              !address.contains("{"), !address.contains("}"),
              let parts = URLComponents(string: address), let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 443),
              parts.scheme?.lowercased() == "https" ||
                (parts.scheme?.lowercased() == "http" && ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host)),
              let url = parts.url else { throw WorkflowError.endpoint }
        return url
    }

    /// A manually saved, keyless local provider does not require access to
    /// ChatGPT/Codex credentials or any keychain entry when the app relaunches.
    public static func canRestoreKeylessLocal(model: String?, api: String?, endpoint: String,
                                              requiresKey: Bool, staleTunnelEndpoint: String?) -> Bool {
        guard !requiresKey, let model, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let api, let format = Self(rawValue: api),
              [.chat, .ollama, .laya, .adapter].contains(format),
              staleTunnelEndpoint != endpoint,
              let url = try? format.url(endpoint: endpoint, model: model),
              let host = url.host?.lowercased()
        else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    /// Slow local devices can explicitly opt into a longer inference deadline.
    /// Never extend the timeout of a remote provider or silently change the default.
    public static func requestTimeout(defaultTimeout: TimeInterval, endpoint: URL, localOverride: Double?) -> TimeInterval {
        guard let host = endpoint.host?.lowercased(), ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host),
              let localOverride, localOverride.isFinite, (5...120).contains(localOverride)
        else { return defaultTimeout }
        return max(defaultTimeout, localOverride)
    }

    func request(url: URL, model: String, apiKey: String, instruction: String,
                 input: String) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let profile = ModelRuntimeProfile.resolve(model: model, api: self)
        request.timeoutInterval = Self.requestTimeout(defaultTimeout: profile.requestTimeout, endpoint: url,
            localOverride: UserDefaults.standard.object(forKey: "PlannerLocalTimeoutSeconds") as? Double)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            switch self {
            case .messages: request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            case .gemini: request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            default: request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
            }
        }
        let user = ["role": "user", "content": input]
        var body: [String: Any]
        switch self {
        case .chat, .ollama:
            let profile = ModelRuntimeProfile.resolve(model: model, api: self)
            body = ["model": model, "stream": false,
                    "messages": [["role": "system", "content": instruction], user],
                    "max_tokens": profile.maxTokens,
                    "temperature": profile.temperature]
            if self == .ollama { body["format"] = "json" }
        case .responses:
            body = ["model": model, "instructions": instruction, "input": input, "store": false]
        case .messages:
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = ["model": model, "system": instruction, "messages": [user], "max_tokens": 1024]
        case .gemini:
            let profile = ModelRuntimeProfile.resolve(model: model, api: self)
            body = ["systemInstruction": ["parts": [["text": instruction]]],
                    "contents": [["role": "user", "parts": [["text": input]]]],
                    "generationConfig": ["responseMimeType": "application/json",
                                         "maxOutputTokens": profile.maxTokens,
                                         "temperature": profile.temperature]]
        case .jev:
            body = try JevChoice.body(model: model, input: input)
        case .laya:
            body = try LayaChoice.body(model: model, input: input)
        case .adapter:
            body = ["model": model, "instructions": instruction,
                    "observation": try JSONSerialization.jsonObject(with: Data(input.utf8))]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func reply(_ data: Data, candidates: [String] = [], goal: String = "") throws -> Data {
        typealias Object = [String: Any]
        guard let envelope = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        else { throw WorkflowError.invalid }
        let json = envelope as? Object ?? [:]
        guard json["error"] == nil else { throw WorkflowError.invalid }
        let text: String?
        switch self {
        case .chat:
            guard let choices = json["choices"] as? [Object], choices.count == 1,
                  let message = choices[0]["message"] as? Object,
                  (message["tool_calls"] as? [Object] ?? []).isEmpty,
                  message["refusal"] as? String == nil else { throw WorkflowError.invalid }
            if let end = choices[0]["finish_reason"] as? String, end != "stop" { throw WorkflowError.invalid }
            text = message["content"] as? String
        case .responses:
            guard json["status"] as? String == "completed" else { throw WorkflowError.invalid }
            let output = json["output"] as? [Object] ?? []
            let blocks = output.filter { $0["type"] as? String == "message" }
                .flatMap { $0["content"] as? [Object] ?? [] }
            guard blocks.count == 1, blocks[0]["type"] as? String == "output_text" else {
                throw WorkflowError.invalid
            }
            text = blocks[0]["text"] as? String
        case .messages:
            let blocks = json["content"] as? [Object] ?? []
            let replies = blocks.filter { $0["type"] as? String == "text" }
            guard json["stop_reason"] as? String == "end_turn", replies.count == 1 else {
                throw WorkflowError.invalid
            }
            text = replies[0]["text"] as? String
        case .gemini:
            let candidate = (json["candidates"] as? [Object])?.first
            let content = candidate?["content"] as? Object
            let parts = content?["parts"] as? [Object] ?? []
            let answers = parts.filter { $0["thought"] as? Bool != true }
            guard candidate?["finishReason"] as? String == "STOP", answers.count == 1 else {
                throw WorkflowError.invalid
            }
            text = answers[0]["text"] as? String
        case .ollama:
            guard json["done"] as? Bool == true, json["done_reason"] as? String != "length" else {
                throw WorkflowError.invalid
            }
            text = (json["message"] as? Object)?["content"] as? String
        case .jev:
            return try JevChoice.reply(data, candidates: candidates, goal: goal)
        case .laya:
            return try LayaChoice.reply(data, candidates: candidates, goal: goal)
        case .adapter:
            return data
        }
        guard var content = text?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw WorkflowError.invalid
        }
        if content.hasPrefix("```json\n"), content.hasSuffix("\n```") {
            content = String(content.dropFirst(8).dropLast(4))
        }
        return Data(content.utf8)
    }
}
