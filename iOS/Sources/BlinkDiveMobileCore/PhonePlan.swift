import Foundation

public enum PhoneIssue: Error, Equatable, LocalizedError {
    case invalid, disconnected, rejected, busy, timeout, untrusted, unavailable
    public var errorDescription: String? {
        switch self {
        case .invalid: return "Name the app, controls and final visible text."
        case .disconnected: return "Start BlinkDive Runner in Device setup."
        case .rejected: return "The phone stopped. Check the screen before continuing."
        case .busy: return "Another phone task is active."
        case .timeout: return "No final receipt. Check the phone before retrying."
        case .untrusted: return "The paired device identity changed. Review the pairing."
        case .unavailable: return "Apple Intelligence is unavailable. Try the example format."
        }
    }
}

/// A plan is inert until the owner sees the exact actions and explicitly confirms.
/// Revalidate the typed steps on both sides of the per-run local channel.
public struct PhonePlan: Equatable, Sendable, Codable {
    public struct Step: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case launch, tap, scroll_to, type, swipe, wait, tap_at }
        public let kind: Kind
        public let value: String
        public let field: String?
        /// Normalized screen coordinates, 0...1000, required only by tap_at.
        public let x: Int?
        public let y: Int?
        public init(_ kind: Kind, _ value: String, field: String? = nil, x: Int? = nil, y: Int? = nil) {
            self.kind = kind
            self.value = value
            self.field = field
            self.x = x
            self.y = y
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
            if s.kind == .swipe, !["up", "down", "left", "right"].contains(s.value) { throw PhoneIssue.invalid }
            if s.kind == .wait, (Int(s.value).map { (100...5000).contains($0) } ?? false) == false { throw PhoneIssue.invalid }
            if s.kind == .tap_at {
                guard let x = s.x, let y = s.y, (0...1000).contains(x), (0...1000).contains(y) else { throw PhoneIssue.invalid }
            } else if s.x != nil || s.y != nil { throw PhoneIssue.invalid }
        }
        guard steps[0].value.range(of: #"^[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+$"#, options: .regularExpression) != nil else {
            throw PhoneIssue.invalid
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
                let key = app.lowercased().replacingOccurrences(of: " ", with: "")
                let known = LiveNavigation.Destination.allCases.first { destination in
                    destination.names.contains { $0.lowercased().replacingOccurrences(of: " ", with: "") == key }
                }
                if let known {
                    steps.append(Step(.launch, known.identifier))
                    if phrases.count == 1 { expected = known.names[0] }
                } else {
                    let aliases = ["settings":"com.apple.Preferences", "设置":"com.apple.Preferences", "設定":"com.apple.Preferences"]
                    steps.append(Step(.launch, aliases[key] ?? app))
                    if phrases.count == 1, aliases[key] != nil { expected = "General" }
                }
            } else if let label = tail(s, ["tap ", "click ", "点击", "點擊", "轻点", "點按"]) {
                steps.append(Step(.tap, label))
            } else if let label = tail(s, ["scroll to ", "滚动到", "捲動到"]) {
                steps.append(Step(.scroll_to, label))
            } else if let direction = tail(s, ["swipe ", "滚动", "滾動"]) {
                let key = direction.lowercased()
                let directions = ["up":"up", "down":"down", "left":"left", "right":"right",
                                  "上":"up", "下":"down", "左":"left", "右":"right"]
                guard let mapped = directions[key] else { return nil }
                steps.append(Step(.swipe, mapped))
            } else if let amount = tail(s, ["wait ", "等待"]) {
                let number = amount.replacingOccurrences(of: "ms", with: "").replacingOccurrences(of: "毫秒", with: "")
                    .trimmingCharacters(in: .whitespaces)
                let milliseconds: Int?
                if number.hasSuffix("seconds") || number.hasSuffix("second") || number.hasSuffix("秒") {
                    let digits = number.filter { $0.isNumber }
                    milliseconds = Int(digits).map { $0 * 1000 }
                } else { milliseconds = Int(number) }
                guard let milliseconds, (100...5000).contains(milliseconds) else { return nil }
                steps.append(Step(.wait, String(milliseconds)))
            } else if let entry = tail(s, ["type ", "输入", "輸入"]) {
                // Keep field and text distinct in the review, including embedded spaces.
                let pair = entry.split(maxSplits: 1, omittingEmptySubsequences: false) {
                    $0 == "=" || $0 == "：" || $0 == ":"
                }
                guard pair.count == 2 else { return nil }
                let field = pair[0].trimmingCharacters(in: .whitespaces)
                steps.append(Step(.type, pair[1].trimmingCharacters(in: .whitespaces), field: field))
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


    public func encodedForPrompt() -> String {
        String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self)
    }

    public static func correctionPrompt(original: String, failed: PhonePlan, completed: Int, scene: PhoneScene) -> String {
        """
        Original request: \(original)
        Previously approved plan JSON: \(failed.encodedForPrompt())
        It stopped after completing \(completed) of \(failed.steps.count) approved steps.
        \(scene.prompt)
        Create one replacement full plan. It must launch the same app bundle first, then continue from the visible screen.
        Use exact visible control labels where possible. Do not repeat completed typing or irreversible steps.
        If the visible controls are insufficient, return {}.
        """
    }

    public static let instructions = """
    Plan the requested iPhone navigation. Only return JSON. Do not include reasoning or markdown.
    Example {"steps":[{"kind":"launch","value":"com.apple.Preferences"},{"kind":"tap","value":"General"},{"kind":"tap","value":"About"}],"expected":"iOS Version"}
    First launch one app by exact bundle id. Then tap exact control labels, scroll_to visible text,
    or type text using {"kind":"type","field":"Search","value":"requested text"}.
    Use {"kind":"swipe","value":"down"} only to reveal content in a direction, and {"kind":"wait","value":"1000"} for loading.
    When visible-control context supplies normalized coordinates, prefer accessibility labels; use {"kind":"tap_at","value":"label","x":500,"y":300} only when no hittable label control exists.
    Use the phone's UI language for labels. At most 10 steps. expected is specific text visible at the destination.
    Never plan purchases, irreversible changes, sending messages, credentials or permissions. If uncertain return {}.
    """

    private enum CodingKeys: CodingKey { case steps, expected }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(steps: values.decode([Step].self, forKey: .steps),
                      expected: values.decode(String.self, forKey: .expected))
    }

    public static let verification = try! PhonePlan(
        steps: [.init(.launch, "com.apple.Preferences"), .init(.tap, "General"), .init(.tap, "About")],
        expected: "iOS Version")

    public static func settingsTerms(_ label: String) -> [String] {
        for choices in [["General","通用","一般"],["About","关于本机","關於本機"],
                        ["iOS Version","iOS 版本","软件版本","軟體版本","Software Version"],
                        ["Model Name","型号名称","機型名稱"],["Serial Number","序列号","序列號","序號"]] where choices.contains(label) { return choices }
        return [label]
    }

    public func alternatives(_ label: String) -> [String] {
        steps.first?.value == "com.apple.Preferences" ? Self.settingsTerms(label) : [label]
    }
}
