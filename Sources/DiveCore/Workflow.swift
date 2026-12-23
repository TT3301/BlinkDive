import Foundation

public enum WorkflowError: LocalizedError, Equatable {
    case invalidButtons
    case invalid, ambiguous, missing, unchanged, expired, noPlanner, endpoint, unsupportedTarget, privateInput, server(Int)

    private func t(_ en: String, _ zhHant: String, _ zhHans: String) -> String {
        switch AppPreferencesStore().appLanguage.resolved {
        case .zhHant: return zhHant
        case .zhHans: return zhHans
        default: return en
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidButtons:
            return t("List 2–12 visible button names separated by commas.",
                     "請列出 2–12 個畫面上可見的按鈕名稱，以逗號分隔。",
                     "请列出 2–12 个屏幕上可见的按钮名称，用逗号分隔。")
        case .invalid:
            return t("Review the command. Use up to six short labels you can see on screen.",
                     "請檢查指令，最多使用六個畫面上看得見的短標籤。",
                     "请检查指令，最多使用六个屏幕上可见的短标签。")
        case .ambiguous:
            return t("I found more than one match. Use a more specific label from the screen.",
                     "找到多個相符項目，請改用畫面上更具體的標籤。",
                     "找到多个匹配项，请改用屏幕上更具体的标签。")
        case .missing:
            return t("I couldn't find that control in this window. Copy the exact label shown on screen, then try again.",
                     "在目前的視窗中找不到這個控制項。請複製畫面上顯示的完整文字，再試一次。",
                     "在当前窗口中找不到这个控件。请复制屏幕上显示的完整文字，再试一次。")
        case .unchanged:
            return t("That change is already visible in the window.",
                     "視窗中已經顯示這項變更。",
                     "窗口中已经显示这项更改。")
        case .expired:
            return t("I couldn't verify the change in time. Check the window, then try again.",
                     "未能及時確認變更，請檢查視窗後再試一次。",
                     "未能及时确认更改，请检查窗口后再试一次。")
        case .noPlanner:
            return t("Connect a model in BlinkDive → Settings first.",
                     "請先在 BlinkDive →「設定」連接模型。",
                     "请先在 BlinkDive →“设置”连接模型。")
        case .endpoint:
            return t("Check the model and endpoint. Use HTTPS or local HTTP without a query.",
                     "請檢查模型與端點，使用 HTTPS 或沒有查詢參數的本機 HTTP。",
                     "请检查模型和端点，使用 HTTPS 或没有查询参数的本地 HTTP。")
        case .unsupportedTarget:
            return t("I couldn't verify which control the model chose. Which one do you mean?",
                     "無法確認模型選擇了哪個控制項。你指的是哪一個？",
                     "无法确认模型选择了哪个控件。你指的是哪一个？")
        case .privateInput:
            return t("Please enter private information directly in the app.",
                     "請直接在應用程式內輸入私密資訊。",
                     "请直接在应用内输入私密信息。")
        case .server(let status):
            return t("The model server returned HTTP \(status).",
                     "模型伺服器回傳了 HTTP \(status)。",
                     "模型服务器返回了 HTTP \(status)。")
        }
    }
}

/// A single reviewed sequence. The next label is also evidence of a transition.
public struct Workflow: Equatable, Sendable {
    public let clicks: [String]
    public let evidence: String?

    public init(clicks: [String], evidence: String? = nil) throws {
        let fields = clicks + [evidence].compactMap { $0 }
        let keys = fields.map(normalize)
        guard (1...6).contains(clicks.count), !keys.contains(""),
              Set(keys).count == keys.count,
              fields.allSatisfy({ $0.count <= 120 && $0.rangeOfCharacter(from: .controlCharacters) == nil })
        else { throw WorkflowError.invalid }
        self.clicks = clicks
        self.evidence = evidence
    }

    public var summary: String {
        var items = clicks.map { "“\($0)”" }
        if let evidence { items.append("Check “\(evidence)”") }
        return items.joined(separator: " → ")
    }

    /// Only offer an editable remainder when parsing it preserves every label.
    public func remainingCommand(after sent: Int) -> String? {
        guard clicks.indices.contains(sent) else { return nil }
        let pending = Array(clicks.dropFirst(sent))
        var commands = pending.map { "Click \($0)" }
        if let evidence { commands.append("verify \(evidence)") }
        let command = commands.joined(separator: " then ")
        guard let parsed = try? Workflow.parse(command),
              parsed.clicks == pending, parsed.evidence == evidence else { return nil }
        return command
    }

    public static func parse(_ input: String) throws -> Workflow {
        let separator = try NSRegularExpression(pattern: #"(?i)\s*,?\s+(?:and\s+)?then\s+"#)
        let text = separator.stringByReplacingMatches(in: input, range: NSRange(input.startIndex..., in: input),
                                                     withTemplate: "\n")
        var commands = text.components(separatedBy: "\n")
        var expected: String?
        if let last = commands.last, last.lowercased().hasPrefix("verify ") {
            expected = String(last.dropFirst(7))
            commands.removeLast()
        }
        let names = try commands.map { command -> String in
            guard case .click(let target) = Intent.parse(command) else { throw WorkflowError.invalid }
            return target
        }
        return try Workflow(clicks: names, evidence: expected)
    }

    public func resolve(in labels: [Label]) throws -> Label {
        let index = LabelIndex(labels)
        switch index.match(clicks[0], allowSubstring: false) {
        case .found(let label):
            guard !label.hasCompetingControl(in: labels) else { throw WorkflowError.ambiguous }
            // A later step or the final result can appear while the user reviews the plan.
            if let evidence, index.match(evidence, allowSubstring: false) != .missing {
                throw WorkflowError.unchanged
            }
            guard clicks.dropFirst().allSatisfy({ index.match($0, allowSubstring: false) == .missing })
            else { throw WorkflowError.unchanged }
            return label
        case .missing: throw WorkflowError.missing
        case .ambiguous: throw WorkflowError.ambiguous
        }
    }

    /// The caller has already revalidated the reviewed first target. Each later click
    /// depends on a new, stable label and a fresh check in the original window.
    @MainActor
    public func run(first: Label, initial: [Label],
                    observe: () async throws -> [Label],
                    click: (Label) async throws -> Void,
                    progress: (String) -> Void,
                    transitionTimeout: Duration = .seconds(4)) async throws -> String {
        guard try resolve(in: initial) == first else { throw WorkflowError.missing }
        var screen = initial
        var target = first
        for i in clicks.indices {
            try Task.checkCancellation()
            let next = i + 1 < clicks.count ? clicks[i + 1] : evidence
            if let next, LabelIndex(screen).match(next, allowSubstring: false) != .missing {
                throw WorkflowError.unchanged
            }
            progress("Step \(i + 1) of \(clicks.count) · \(target.text)")
            try await click(target)
            try Task.checkCancellation()
            guard let next else {
                return "Sent \(i + 1) \(i == 0 ? "click" : "clicks"). Check the result."
            }
            progress("Checking for “\(next)”…")
            let deadline = ContinuousClock.now.advanced(by: transitionTimeout)
            var candidate: Label?
            var stable: Label?
            // A transition can briefly pair new text with an old control.
            // Only the final, read-only check can retry a conflicting frame.
            var canRetryConflict = i == clicks.count - 1
            var backoff = 20
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                let started = ContinuousClock.now
                screen = try await observe()
                try Task.checkCancellation()
                guard ContinuousClock.now <= deadline else { break }
                switch LabelIndex(screen).match(next, allowSubstring: false) {
                case .missing:
                    candidate = nil
                case .found(let fresh) where !fresh.hasCompetingControl(in: screen):
                    if let candidate, candidate.sameLocation(as: fresh) { stable = fresh }
                    candidate = fresh
                case .ambiguous, .found:
                    guard canRetryConflict else { throw WorkflowError.ambiguous }
                    canRetryConflict = false
                    candidate = nil
                }
                if stable != nil { break }
                // Count observation time towards the interval between independent reads.
                let interval = candidate == nil ? backoff : 50
                backoff = candidate == nil ? min(backoff * 2, 120) : 20
                let nextSample = started.advanced(by: .milliseconds(interval))
                try await Task.sleep(until: min(nextSample, deadline), clock: .continuous)
            }
            guard let stable else { throw WorkflowError.expired }
            target = stable
        }
        return "Found “\(target.text)” after \(clicks.count) \(clicks.count == 1 ? "step" : "steps")."
    }
}
