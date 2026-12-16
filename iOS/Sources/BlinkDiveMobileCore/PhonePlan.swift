import Foundation

public enum PhoneIssue: Error, Equatable, LocalizedError {
    case invalid, disconnected, rejected, busy, timeout, untrusted, unavailable
    public var errorDescription: String? {
        switch self {
        case .invalid: return "Name the app, controls and final visible text."
        case .disconnected: return "Check the authorized Poki connection."
        case .rejected: return "The phone stopped. Check the screen before continuing."
        case .busy: return "Another phone task is active."
        case .timeout: return "No final receipt. Check the phone before retrying."
        case .untrusted: return "The paired device identity changed. Review the pairing."
        case .unavailable: return "Apple Intelligence is unavailable. Try the example format."
        }
    }
}

/// A plan is inert until the owner sees the exact actions and explicitly confirms.
/// No model-generated JSON, coordinates, shell commands or previous node IDs reach MCP.
public struct PhonePlan: Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case launch, tap, scroll_to, type }
        public let kind: Kind
        public let value: String
        public let field: String?
        public init(_ kind: Kind, _ value: String, field: String? = nil) {
            self.kind = kind
            self.value = value
            self.field = field
        }
    }
    public let steps: [Step]
    public let expected: String

    public init(steps: [Step], expected: String) throws {
        func valid(_ s: String, _ n: Int) -> Bool {
            !s.isEmpty && s.utf16.count <= n && s.trimmingCharacters(in: .whitespacesAndNewlines) == s &&
                s.rangeOfCharacter(from: .controlCharacters.union(.illegalCharacters)) == nil &&
                s.range(of: #"[\u202a-\u202e\u2066-\u2069]"#, options: .regularExpression) == nil
        }
        guard (1...10).contains(steps.count), valid(expected, 96) else { throw PhoneIssue.invalid }
        for (i, s) in steps.enumerated() {
            guard valid(s.value, s.kind == .type ? 256 : 96),
                  (s.kind == .launch) == (i == 0),
                  (s.kind == .type ? valid(s.field ?? "", 96) : s.field == nil)
            else { throw PhoneIssue.invalid }
        }
        self.steps = steps
        self.expected = expected
    }

    public static func stripped(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["phone:", "iphone:", "phone task ", "手机任务", "手機任務", "操作手机", "操作手機"] {
            if t.lowercased().hasPrefix(prefix) {
                let goal = t.dropFirst(prefix.count).trimmingCharacters(in: CharacterSet(charactersIn: "，,：: "))
                return goal.isEmpty ? nil : goal
            }
        }
        return nil
    }

    public static func local(_ input: String) -> PhonePlan? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".。!！"))
        let version: [String: [String]] = [
            "查看系统版本": ["通用", "关于本机", "iOS 版本"],
            "查看系統版本": ["一般", "關於本機", "iOS 版本"],
            "check ios version": ["General", "About", "iOS Version"]
        ]
        if let labels = version[text.lowercased()] {
            return try? PhonePlan(steps: [Step(.launch, "com.apple.Preferences"), Step(.tap, labels[0]),
                                          Step(.tap, labels[1])], expected: labels[2])
        }
        var steps = [Step]()
        var expected = ""
        let phrases = text.components(separatedBy: CharacterSet(charactersIn: ",，;；\n"))
        func tail(_ s: String, _ prefixes: [String]) -> String? {
            guard let key = prefixes.first(where: { s.lowercased().hasPrefix($0) }) else { return nil }
            return s.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
        }
        for raw in phrases {
            let s = raw.trimmingCharacters(in: .whitespaces)
            guard expected.isEmpty else { return nil }
            if let app = tail(s, ["open ", "打开", "打開"]) {
                let aliases = ["settings":"com.apple.Preferences", "设置":"com.apple.Preferences", "設定":"com.apple.Preferences",
                               "notes":"com.apple.mobilenotes", "备忘录":"com.apple.mobilenotes", "備忘錄":"com.apple.mobilenotes",
                               "calculator":"com.apple.calculator", "计算器":"com.apple.calculator", "計算機":"com.apple.calculator"]
                steps.append(Step(.launch, aliases[app.lowercased()] ?? app))
            } else if let label = tail(s, ["tap ", "click ", "点击", "點擊", "轻点", "點按"]) {
                steps.append(Step(.tap, label))
            } else if let label = tail(s, ["scroll to ", "滚动到", "捲動到"]) {
                steps.append(Step(.scroll_to, label))
            } else if let label = tail(s, ["verify ", "确认", "確認", "验证", "驗證"]) {
                expected = label
            } else { return nil }
        }
        return try? PhonePlan(steps: steps, expected: expected)
    }

    public static func decode(_ reply: String) throws -> PhonePlan {
        struct Draft: Decodable { let steps: [Step]; let expected: String }
        guard reply.utf8.count < 8192, let draft = try? JSONDecoder().decode(Draft.self, from: Data(reply.utf8)) else {
            throw PhoneIssue.invalid
        }
        return try PhonePlan(steps: draft.steps, expected: draft.expected)
    }

    public static let instructions = """
    Plan the requested iPhone navigation. Only return JSON. Do not include reasoning or markdown.
    Example {"steps":[{"kind":"launch","value":"com.apple.Preferences"},{"kind":"tap","value":"General"},{"kind":"tap","value":"About"}],"expected":"iOS Version"}
    First launch one app by bundle id or its name. Then tap exact control labels, scroll_to visible text,
    or type text using {"kind":"type","field":"Search","value":"requested text"}.
    Use the phone's UI language for labels. At most 10 steps. expected is specific text visible at the destination.
    Never plan purchases, irreversible changes, sending messages, credentials or permissions. If uncertain return {}.
    """

    var actionArguments: [String: Any] {
        let actions: [[String: String]] = steps.map {
            var action = [$0.kind.rawValue: $0.value]
            if let field = $0.field { action["into"] = field }
            return action
        }
        let goal = "BlinkDive · " + steps[0].value + " → " + expected
        let path: [String: Any] = ["goal": goal, "steps": actions, "expect": [expected]]
        return ["actions": [["path": path]], "full": true, "picture": false, "intent": goal]
    }
}

public enum PhoneStage: String, Sendable {
    case connecting, executing, checking, returning
}
public struct PhoneReceipt: Sendable, Equatable {
    public let evidence: String?
    public let elapsedMilliseconds: Int
    public let extraReads: Int
    public let returned: Bool
    public var verified: Bool { evidence != nil }
}

/// Independent, streamable-HTTP-compatible request/response transport. No POST is retried.
public struct PhonePacket: Sendable {
    public var method: String
    public var session: String?
    public var body: Data
    public init(method: String = "POST", session: String? = nil, body: Data) {
        self.method = method
        self.session = session
        self.body = body
    }
}

public protocol PhoneTransport: Sendable {
    func exchange(_ packet: PhonePacket) async throws -> PhonePacket
    func close()
}

public actor PhoneSession {
    private var sequence = 0
    private var session: String?
    private var busy = false
    private let transport: any PhoneTransport

    public init(transport: any PhoneTransport) { self.transport = transport }

    private func rpc(_ method: String, _ params: [String: Any], notify: Bool = false) async throws -> [String: Any] {
        try Task.checkCancellation()
        sequence += 1
        let id = sequence
        var json: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if !notify { json["id"] = id }
        let body = try JSONSerialization.data(withJSONObject: json)
        let response = try await transport.exchange(PhonePacket(session: session, body: body))
        try Task.checkCancellation()
        guard response.body.count <= 4_194_304 else { throw PhoneIssue.rejected }
        if let newID = response.session {
            guard !newID.isEmpty, newID.count <= 128,
                  newID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }),
                  session == nil || session == newID else { throw PhoneIssue.rejected }
            session = newID
        }
        if notify { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              obj["jsonrpc"] as? String == "2.0", obj["id"] as? Int == id, obj["error"] == nil,
              let result = obj["result"] as? [String: Any] else { throw PhoneIssue.rejected }
        return result
    }

    private func connect() async throws {
        let info = try await rpc("initialize", ["protocolVersion":"2025-06-18", "capabilities": [String:String](),
                                               "clientInfo":["name":"BlinkDive iPhone","version":"0.2"]])
        guard session != nil, info["protocolVersion"] as? String == "2025-06-18",
              let server = info["serverInfo"] as? [String: Any], server["name"] as? String == "poki"
        else { throw PhoneIssue.rejected }
        _ = try await rpc("notifications/initialized", [:], notify: true)
    }

    private func tool(_ name: String, _ arguments: [String: Any]) async throws -> String {
        let result = try await rpc("tools/call", ["name": name, "arguments": arguments])
        guard result["isError"] as? Bool != true, let blocks = result["content"] as? [[String: Any]],
              let block = blocks.first(where: { $0["type"] as? String == "text" }),
              let text = block["text"] as? String else { throw PhoneIssue.rejected }
        return text
    }

    /// Match only actual element rows. The requested label is often echoed in "did:" or in errors.
    static func evidence(_ response: String, expected: String) -> String? {
        let lines = response.components(separatedBy: .newlines)
        guard lines.first?.hasPrefix("app: ") == true,
              !lines.contains(where: { $0.hasPrefix("error:") || $0.hasPrefix("handoff:") ||
                  $0.contains("the elements of the read before") || $0.contains("end check did not pass") })
        else { return nil }
        for line in lines {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.range(of: #"^[+~]?[0-9]+ [a-zA-Z0-9_]+ ".+" \[-?[0-9]+,-?[0-9]+,[0-9]+,[0-9]+\]"#,
                             options: .regularExpression) != nil,
                  let start = text.firstIndex(of: "\""), let end = text.lastIndex(of: "\""), start < end else { continue }
            let label = String(text[text.index(after: start)..<end])
            if label.compare(expected, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame ||
                label.lowercased().hasPrefix(expected.lowercased() + " = ") {
                return String(label.prefix(180))
            }
        }
        return nil
    }

    // A successful RPC can also report that the phone stayed in another app.
    static func returnedToBlinkDive(_ response: String) -> Bool {
        response.components(separatedBy: .newlines).contains { line in
            let text = line.lowercased()
            guard text.hasPrefix("finish: "), text.contains("blinkdive") else { return false }
            return (text.hasPrefix("finish: back in ") && text.hasSuffix(", where the task began")) ||
                text.hasSuffix(", where the task began, is in front")
        }
    }

    private func end() async {
        if let session, !Task.isCancelled {
            _ = try? await transport.exchange(PhonePacket(method: "DELETE", session: session, body: Data()))
        }
        session = nil
        transport.close()
        busy = false
    }

    public func run(_ plan: PhonePlan?, progress: @Sendable (PhoneStage) async -> Void = { _ in }) async throws -> PhoneReceipt {
        guard !busy else { throw PhoneIssue.busy }
        busy = true
        let start = ProcessInfo.processInfo.systemUptime
        do {
            await progress(.connecting)
            try await connect()
            var proof: String?
            var reads = 0
            var returned = false
            if let plan {
                await progress(.executing)
                let result = try await tool("do", plan.actionArguments)
                await progress(.checking)
                // Only a complete path may be verified. Stopping part way can still produce a screen.
                let marker = "path: \(plan.steps.count) steps"
                let completed = result.components(separatedBy: .newlines).contains {
                    $0.hasPrefix("did: " + marker + " in ") && $0.contains(", end check passed")
                }
                if completed {
                    proof = Self.evidence(result, expected: plan.expected)
                    if proof == nil {
                        reads = 1
                        let fresh = try await tool("look", ["picture": false, "full": true])
                        proof = Self.evidence(fresh, expected: plan.expected)
                    }
                }
                if proof != nil {
                    await progress(.returning)
                    if let result = try? await tool("do", ["actions": [], "finish": true, "picture": false]) {
                        returned = Self.returnedToBlinkDive(result)
                    }
                }
            } else {
                _ = try await tool("status", [:])
            }
            try Task.checkCancellation()
            let receipt = PhoneReceipt(evidence: proof, elapsedMilliseconds: Int((ProcessInfo.processInfo.systemUptime - start)*1000),
                                       extraReads: reads, returned: returned)
            await end()
            return receipt
        } catch {
            await end()
            throw error
        }
    }
}
