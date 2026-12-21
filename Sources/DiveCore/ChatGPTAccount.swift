import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ChatGPTSession: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String
    public let expiresAtUnix: Int64
    public let accountId: String?
    public let email: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresAtUnix = "expires_at"
        case accountId = "account_id"
        case email
    }

    public init(accessToken: String, refreshToken: String, expiresAtUnix: Int64, accountId: String?, email: String?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAtUnix = expiresAtUnix
        self.accountId = accountId
        self.email = email
    }
}

/// Standalone direct ChatGPT OAuth 2.0 (PKCE S256) authentication and direct HTTPS Responses client.
/// Uses the public OpenAI browser OAuth flow with loopback callback on 127.0.0.1:1455 — zero Codex CLI required.
public actor ChatGPTClient {
    public static let clientId = "app_EMoamEEZ73f0CkXaXp7hrann"
    public static let authorizeEndpoint = "https://auth.openai.com/oauth/authorize"
    public static let tokenEndpoint = "https://auth.openai.com/oauth/token"
    public static let redirectUri = "http://localhost:1455/auth/callback"
    public static let responsesEndpoint = "https://chatgpt.com/backend-api/codex/responses"
    public static let modelsEndpoint = "https://chatgpt.com/backend-api/codex/models?client_version=1.0.0"
    public static let callbackPort: UInt16 = 1455
    public static let defaultModels = [
        "gpt-6.3-astra",
        "gpt-6.2-sol",
        "gpt-6.2-astra",
        "gpt-6.1-terra",
        "gpt-6.1-sol",
        "gpt-6-luna",
        "gpt-6-sol",
        "gpt-6-astra"
    ]

    public enum Failure: LocalizedError {
        case unsupportedPlatform
        case portBusy
        case cancelled
        case oauthError(String)
        case tokenExchange(Int)
        case sessionExpired
        case serverError(Int, String)
        case emptyResponse

        public var errorDescription: String? {
            switch self {
            case .unsupportedPlatform: return "ChatGPT browser sign-in is only available on macOS."
            case .portBusy: return "Port 1455 is busy. Close any other ChatGPT/Codex login window and try again."
            case .cancelled: return "ChatGPT sign-in was cancelled."
            case .oauthError(let msg): return "ChatGPT sign-in failed: \(msg)"
            case .tokenExchange(let code): return "ChatGPT token exchange failed (HTTP \(code))."
            case .sessionExpired: return "ChatGPT session expired. Please sign in with ChatGPT again in Settings."
            case .serverError(let code, let detail):
                return detail.isEmpty ? "ChatGPT request failed (HTTP \(code))." : "ChatGPT request failed (HTTP \(code)): \(detail)"
            case .emptyResponse: return "ChatGPT returned an empty response."
            }
        }
    }

    private var session: ChatGPTSession
    private let onSessionUpdated: (@Sendable (ChatGPTSession) -> Void)?
    private let urlSession: URLSession

    public var currentEmail: String? { session.email }

    public init(session: ChatGPTSession, onSessionUpdated: (@Sendable (ChatGPTSession) -> Void)? = nil) {
        self.session = session
        self.onSessionUpdated = onSessionUpdated
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 120
        self.urlSession = URLSession(configuration: cfg)
    }

    public static func buildAuthorizeURL(codeChallenge: String, state: String) -> URL {
        var comps = URLComponents(string: authorizeEndpoint)!
        comps.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectUri),
            URLQueryItem(name: "scope", value: "openid profile email offline_access"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "id_token_add_organizations", value: "true"),
            URLQueryItem(name: "codex_cli_simplified_flow", value: "true"),
            URLQueryItem(name: "originator", value: "codex_cli_rs"),
            URLQueryItem(name: "state", value: state)
        ]
        return comps.url!
    }

    public static let transcribeEndpoint = "https://chatgpt.com/backend-api/transcribe"

    /// Reads ~/.codex/auth.json only after the user accepted the privacy statement.
    /// Tokens stay in process memory / Keychain and are never uploaded to BlinkDive.
    public static func importCodexAuthIfPresent(consented: Bool = CodexPrivacy.hasCredentialConsent()) -> ChatGPTSession? {
        guard consented else { return nil }
        let authURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/auth.json")
        guard let data = try? Data(contentsOf: authURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String, !access.isEmpty,
              let refresh = tokens["refresh_token"] as? String, !refresh.isEmpty else {
            return nil
        }
        let idToken = tokens["id_token"] as? String
        let explicitAccount = tokens["account_id"] as? String
        let meta = parseJWTMetadata(idToken ?? access)
        let accessMeta = parseJWTMetadata(access)
        let exp = meta.exp > 0 ? meta.exp : (accessMeta.exp > 0 ? accessMeta.exp : Int64(Date().timeIntervalSince1970) + 300)
        return ChatGPTSession(
            accessToken: access,
            refreshToken: refresh,
            expiresAtUnix: exp,
            accountId: explicitAccount ?? meta.accountId ?? accessMeta.accountId,
            email: meta.email ?? accessMeta.email
        )
    }

    /// Runs standalone OAuth 2.0 + PKCE (S256) sign-in in the user's browser with a local loopback server on 127.0.0.1:1455.
    public static func signInWithBrowser(
        openBrowser: @Sendable (URL) -> Void
    ) async throws -> ChatGPTSession {
        #if canImport(CryptoKit) && canImport(Darwin)
        let verifier = base64URL(randomBytes(count: 32))
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = base64URL(randomBytes(count: 16))
        let authURL = buildAuthorizeURL(codeChallenge: challenge, state: state)

        let listenFD = try bindLoopbackSocket(port: callbackPort)
        defer { close(listenFD) }

        openBrowser(authURL)

        let code = try await waitForCallback(listenFD: listenFD, expectedState: state, timeoutSeconds: 180)
        return try await exchangeCodeForSession(code: code, verifier: verifier)
        #else
        throw Failure.unsupportedPlatform
        #endif
    }

    public func complete(model: String, instruction: String, input: String) async throws -> Data {
        let active = try await ensureValidSession(forceRefresh: false)
        do {
            return try await sendResponsesRequest(session: active, model: model, instruction: instruction, input: input)
        } catch Failure.sessionExpired {
            let refreshed = try await ensureValidSession(forceRefresh: true)
            return try await sendResponsesRequest(session: refreshed, model: model, instruction: instruction, input: input)
        }
    }

    /// Transcribe a 16-bit WAV with the signed-in ChatGPT session.
    /// The access token is sent only to ChatGPT as an Authorization header.
    public func transcribeWav(_ wav: Data) async throws -> String {
        let active = try await ensureValidSession(forceRefresh: false)
        do {
            return try await sendTranscribe(session: active, wav: wav)
        } catch Failure.sessionExpired {
            let refreshed = try await ensureValidSession(forceRefresh: true)
            return try await sendTranscribe(session: refreshed, wav: wav)
        }
    }

    private func sendTranscribe(session active: ChatGPTSession, wav: Data) async throws -> String {
        let boundary = "BlinkDive\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: URL(string: Self.transcribeEndpoint)!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(active.accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        if let accountId = active.accountId, !accountId.isEmpty {
            req.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-ID")
        }
        req.httpBody = body
        let (data, resp) = try await urlSession.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw Failure.sessionExpired }
        guard (200..<300).contains(status) else {
            throw Failure.serverError(status, Self.extractErrorMessage(from: data))
        }
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = root["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    public func fetchAvailableModels() async -> [String] {
        do {
            let active = try await ensureValidSession(forceRefresh: false)
            let models = try await fetchModelsWithSession(active)
            if !models.isEmpty { return models }
        } catch Failure.sessionExpired {
            if let refreshed = try? await ensureValidSession(forceRefresh: true),
               let models = try? await fetchModelsWithSession(refreshed),
               !models.isEmpty {
                return models
            }
        } catch { }
        return Self.defaultModels
    }

    private func fetchModelsWithSession(_ active: ChatGPTSession) async throws -> [String] {
        var req = URLRequest(url: URL(string: Self.modelsEndpoint)!)
        req.httpMethod = "GET"
        req.setValue("Bearer \(active.accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        req.setValue("responses=experimental", forHTTPHeaderField: "OpenAI-Beta")
        if let accountId = active.accountId, !accountId.isEmpty {
            req.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-ID")
        }
        let (data, resp) = try await urlSession.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw Failure.sessionExpired }
        guard (200..<300).contains(status) else { return [] }
        return Self.parseAvailableModelsJSON(data)
    }

    public static func parseAvailableModelsJSON(_ data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["models"] as? [[String: Any]] else { return [] }
        var entries: [(slug: String, priority: Int, order: Int)] = []
        for (idx, item) in arr.enumerated() {
            let slug = ((item["slug"] as? String) ?? (item["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !slug.isEmpty else { continue }
            let visibility = ((item["visibility"] as? String) ?? "list").lowercased()
            if ["hide", "hidden", "none"].contains(visibility) { continue }
            let priority = (item["priority"] as? NSNumber)?.intValue ?? (1000 + idx)
            entries.append((slug, priority, idx))
        }
        var seen = Set<String>()
        return entries
            .sorted { $0.priority == $1.priority ? $0.order < $1.order : $0.priority < $1.priority }
            .map(\.slug)
            .filter { seen.insert($0.lowercased()).inserted }
    }

    private var refreshTask: Task<ChatGPTSession, Error>?

    private func ensureValidSession(forceRefresh: Bool) async throws -> ChatGPTSession {
        let now = Int64(Date().timeIntervalSince1970)
        if !forceRefresh, !session.accessToken.isEmpty, session.expiresAtUnix > now + 90 {
            return session
        }
        if let existing = refreshTask {
            return try await existing.value
        }
        guard !session.refreshToken.isEmpty else { throw Failure.sessionExpired }
        let currentSession = session
        let http = urlSession
        let task = Task<ChatGPTSession, Error> {
            var req = URLRequest(url: URL(string: Self.tokenEndpoint)!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let body = Self.formEncoded([
                ("grant_type", "refresh_token"),
                ("refresh_token", currentSession.refreshToken),
                ("client_id", Self.clientId)
            ])
            req.httpBody = Data(body.utf8)
            let (data, resp) = try await http.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 400 || status == 401 || status == 403 {
                throw Failure.sessionExpired
            }
            guard (200..<300).contains(status) else {
                throw Failure.tokenExchange(status)
            }
            return try Self.parseTokenResponse(data, previous: currentSession)
        }
        refreshTask = task
        defer { refreshTask = nil }
        let updated = try await task.value
        session = updated
        onSessionUpdated?(updated)
        return updated
    }

    private func sendResponsesRequest(session active: ChatGPTSession, model: String, instruction: String, input: String) async throws -> Data {
        var req = URLRequest(url: URL(string: Self.responsesEndpoint)!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(active.accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        if let accountId = active.accountId, !accountId.isEmpty {
            req.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-ID")
        }

        let payload: [String: Any] = [
            "model": model.isEmpty ? Self.defaultModels[0] : model,
            "instructions": instruction.isEmpty ? "You are BlinkDive, a helpful macOS desktop assistant." : instruction,
            "input": [[
                "role": "user",
                "content": [[
                    "type": "input_text",
                    "text": input
                ]]
            ]],
            "store": false,
            "stream": true
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await urlSession.data(for: req)
        try Task.checkCancellation()
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw Failure.sessionExpired }
        guard (200..<300).contains(status) else {
            let detail = Self.extractErrorMessage(from: data)
            throw Failure.serverError(status, detail)
        }

        let contentType = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
        let parsed: (text: String, usage: [String: Any]?)
        if contentType.lowercased().contains("application/json") {
            parsed = try Self.parseJSONResponse(data)
        } else {
            parsed = try Self.parseSSEResponse(data)
        }

        // Wrap into OpenAI Responses-compatible JSON envelope so ModelAPI.responses.reply(_:) decodes cleanly.
        var envelope: [String: Any] = [
            "status": "completed",
            "output": [[
                "type": "message",
                "role": "assistant",
                "content": [[
                    "type": "output_text",
                    "text": parsed.text
                ]]
            ]]
        ]
        if let usage = parsed.usage { envelope["usage"] = usage }
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    public static func parseSSEResponse(_ data: Data) throws -> (text: String, usage: [String: Any]?) {
        let raw = String(decoding: data, as: UTF8.self)
        var deltaText = ""
        var doneText: String?
        var usage: [String: Any]?
        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let jsonText = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if jsonText.isEmpty || jsonText == "[DONE]" { continue }
            guard let lineData = jsonText.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            switch type {
            case "response.output_text.delta":
                if let delta = obj["delta"] as? String { deltaText += delta }
            case "response.output_text.done":
                if let text = obj["text"] as? String { doneText = text }
            case "response.completed":
                if let response = obj["response"] as? [String: Any] {
                    usage = response["usage"] as? [String: Any]
                    if deltaText.isEmpty && (doneText ?? "").isEmpty {
                        doneText = extractOutputText(from: response)
                    }
                }
            case "response.failed", "error":
                let msg = extractErrorMessage(from: lineData)
                throw Failure.serverError(500, msg)
            default:
                break
            }
        }
        let final = !deltaText.isEmpty ? deltaText : (doneText ?? "")
        let trimmed = final.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.emptyResponse }
        return (trimmed, usage)
    }

    private static func parseJSONResponse(_ data: Data) throws -> (text: String, usage: [String: Any]?) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.emptyResponse
        }
        let text = extractOutputText(from: obj).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.emptyResponse }
        return (text, obj["usage"] as? [String: Any])
    }

    private static func extractOutputText(from response: [String: Any]) -> String {
        if let direct = response["output_text"] as? String, !direct.isEmpty { return direct }
        var result = ""
        if let outputs = response["output"] as? [[String: Any]] {
            for item in outputs {
                if let content = item["content"] as? [[String: Any]] {
                    for block in content {
                        if let t = block["text"] as? String { result += t }
                    }
                }
            }
        }
        return result
    }

    private static func extractErrorMessage(from data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        if let err = obj["error"] as? String { return err }
        if let err = obj["error"] as? [String: Any], let m = err["message"] as? String { return m }
        if let detail = obj["detail"] as? String { return detail }
        if let m = obj["message"] as? String { return m }
        return ""
    }

    private static func exchangeCodeForSession(code: String, verifier: String) async throws -> ChatGPTSession {
        var req = URLRequest(url: URL(string: tokenEndpoint)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = Self.formEncoded([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectUri),
            ("client_id", clientId),
            ("code_verifier", verifier)
        ])
        req.httpBody = Data(body.utf8)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        let ephemeral = URLSession(configuration: config)
        defer { ephemeral.finishTasksAndInvalidate() }
        let (data, resp) = try await ephemeral.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.tokenExchange(status) }
        return try parseTokenResponse(data, previous: nil)
    }

    public static func parseTokenResponse(_ data: Data, previous: ChatGPTSession?) throws -> ChatGPTSession {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String, !access.isEmpty else {
            throw Failure.tokenExchange(0)
        }
        let refresh = (obj["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (previous?.refreshToken ?? "")
        let idToken = obj["id_token"] as? String
        let expiresIn = (obj["expires_in"] as? NSNumber)?.int64Value ?? 3600
        let idMeta = parseJWTMetadata(idToken ?? access)
        let accessMeta = parseJWTMetadata(access)
        let exp = idMeta.exp > 0 ? idMeta.exp : (accessMeta.exp > 0 ? accessMeta.exp : Int64(Date().timeIntervalSince1970) + expiresIn)
        return ChatGPTSession(
            accessToken: access,
            refreshToken: refresh,
            expiresAtUnix: exp,
            accountId: idMeta.accountId ?? accessMeta.accountId ?? previous?.accountId,
            email: idMeta.email ?? accessMeta.email ?? previous?.email
        )
    }

    public static func parseJWTMetadata(_ jwt: String?) -> (email: String?, accountId: String?, exp: Int64) {
        guard let jwt, !jwt.isEmpty else { return (nil, nil, 0) }
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return (nil, nil, 0) }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let payloadData = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return (nil, nil, 0)
        }
        let email = obj["email"] as? String
        let exp = (obj["exp"] as? NSNumber)?.int64Value ?? 0
        let authClaim = obj["https://api.openai.com/auth"] as? [String: Any]
        let accountId = authClaim?["chatgpt_account_id"] as? String
        return (email, accountId, exp)
    }

    private static func formEncoded(_ pairs: [(String, String)]) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return pairs.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count { bytes[i] = UInt8.random(in: 0...255) }
        return Data(bytes)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    #if canImport(Darwin)
    private static func bindLoopbackSocket(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.portBusy }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            close(fd)
            throw Failure.portBusy
        }
        return fd
    }

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func cancel() { lock.lock(); value = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    private static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func waitForCallback(listenFD: Int32, expectedState: String, timeoutSeconds: Int) async throws -> String {
        let cancelFlag = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
                    var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                    while Date() < deadline {
                        if cancelFlag.isCancelled {
                            continuation.resume(throwing: Failure.cancelled)
                            return
                        }
                        let ready = poll(&pfd, 1, 200)
                        if ready <= 0 { continue }
                        if cancelFlag.isCancelled {
                            continuation.resume(throwing: Failure.cancelled)
                            return
                        }
                        var clientAddr = sockaddr_in()
                        var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                        let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                accept(listenFD, $0, &clientLen)
                            }
                        }
                        if clientFD < 0 { continue }
                        var buf = [UInt8](repeating: 0, count: 8192)
                        let n = recv(clientFD, &buf, buf.count, 0)
                        if n <= 0 { close(clientFD); continue }
                        let req = String(decoding: buf[0..<n], as: UTF8.self)
                        let firstLine = req.components(separatedBy: "\n").first ?? ""
                        let parts = firstLine.split(separator: " ")
                        guard parts.count >= 2 else { close(clientFD); continue }
                        let pathAndQuery = String(parts[1])
                        guard pathAndQuery.hasPrefix("/auth/callback"),
                              let comps = URLComponents(string: "http://localhost" + pathAndQuery) else {
                            sendHTTP(fd: clientFD, status: "404 Not Found", html: "<html><body>Not found</body></html>")
                            close(clientFD)
                            continue
                        }
                        let items = comps.queryItems ?? []
                        guard items.first(where: { $0.name == "state" })?.value == expectedState else {
                            sendHTTP(fd: clientFD, status: "400 Bad Request",
                                     html: "<html><body style='font-family:-apple-system,sans-serif;background:#111;color:#fff;padding:40px'><h2>Invalid state</h2></body></html>")
                            close(clientFD)
                            continue
                        }
                        if let err = items.first(where: { $0.name == "error" })?.value, !err.isEmpty {
                            let desc = items.first(where: { $0.name == "error_description" })?.value ?? err
                            let safeDesc = htmlEscape(desc)
                            sendHTTP(fd: clientFD, status: "400 Bad Request",
                                     html: "<html><body style='font-family:-apple-system,sans-serif;background:#111;color:#fff;padding:40px'><h2>Sign-in failed</h2><p>\(safeDesc)</p></body></html>")
                            close(clientFD)
                            continuation.resume(throwing: Failure.oauthError(desc))
                            return
                        }
                        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
                            sendHTTP(fd: clientFD, status: "400 Bad Request",
                                     html: "<html><body style='font-family:-apple-system,sans-serif;background:#111;color:#fff;padding:40px'><h2>Missing code</h2></body></html>")
                            close(clientFD)
                            continue
                        }
                        sendHTTP(fd: clientFD, status: "200 OK", html: """
                        <!doctype html><html><head><meta charset="utf-8"><title>BlinkDive</title></head>
                        <body style="font-family:-apple-system,BlinkMacSystemFont,sans-serif;background:#111;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh;margin:0">
                        <div style="background:#1c1c1c;border:1px solid #2e2e2e;border-radius:14px;padding:32px 40px;text-align:center;max-width:380px">
                        <div style="font-size:20px;font-weight:600;margin-bottom:8px">Signed in to BlinkDive</div>
                        <div style="font-size:13.5px;color:#a3a3a3">Your ChatGPT account is connected. You can close this tab and return to BlinkDive.</div>
                        </div></body></html>
                        """)
                        close(clientFD)
                        continuation.resume(returning: code)
                        return
                    }
                    continuation.resume(throwing: Failure.cancelled)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    private static func sendHTTP(fd: Int32, status: String, html: String) {
        let body = Data(html.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        let full = Data(header.utf8) + body
        _ = full.withUnsafeBytes { ptr in
            send(fd, ptr.baseAddress, full.count, 0)
        }
    }
    #endif
}
