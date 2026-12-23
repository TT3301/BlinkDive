import Foundation

/// Single-press key used to immediately pause active AI control and return the user's cursor.
/// Exit is always Esc. Single-key pause avoids requiring simultaneous multi-key holds.
public enum PauseKeyOption: String, CaseIterable, Codable, Sendable, Identifiable {
    case space
    case f8
    case f9
    case f6
    case pause

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .space: return "Space"
        case .f8: return "F8"
        case .f9: return "F9"
        case .f6: return "F6"
        case .pause: return "Pause / F15"
        }
    }

    public var carbonKeyCode: UInt16 {
        switch self {
        case .space: return 49
        case .f8: return 100
        case .f9: return 101
        case .f6: return 97
        case .pause: return 113 // F15 on Apple keyboards
        }
    }

    public func controllingHint(language: AppUILanguage) -> String {
        let key = displayLabel
        switch language.resolved {
        case .zhHant: return "AI 正在控制中 · 按 \(key) 暫停接管，或按 Esc 退出"
        case .zhHans: return "AI 正在控制中 · 按 \(key) 暂停接管，或按 Esc 退出"
        default: return "AI is in control · Press \(key) to pause or Esc to exit"
        }
    }

    public static func pausedHint(language: AppUILanguage) -> String {
        switch language.resolved {
        case .zhHant: return "已暫停 — 由你接管操作，背景持續辨識畫面以便無縫銜接。"
        case .zhHans: return "已暂停 — 由你接管操作，后台持续识别屏幕以便无缝衔接。"
        default: return "Paused — you're in control. Watching screen locally to resume seamlessly."
        }
    }

    public static func resumedStatus(language: AppUILanguage, observedCount: Int) -> String {
        if observedCount > 0 {
            switch language.resolved {
            case .zhHant: return "已銜接你在暫停期間的 \(observedCount) 項畫面變化，繼續執行…"
            case .zhHans: return "已衔接你在暂停期间的 \(observedCount) 项屏幕变化，继续执行…"
            default: return "Resuming with \(observedCount) observed update(s)…"
            }
        }
        switch language.resolved {
        case .zhHant: return "繼續執行…"
        case .zhHans: return "继续执行…"
        default: return "Resuming…"
        }
    }
}

public enum ControlSessionState: String, Sendable {
    case idle
    case active
    case paused

    public func locksInput(guideMode: Bool) -> Bool {
        self == .active && !guideMode
    }
}

/// Rolling summary of what the user did on screen while AI control was paused.
/// Strict privacy: never captures passwords or typed keystrokes; only app/window
/// transitions and non-sensitive visible label deltas.
public final class PauseActivityLog: @unchecked Sendable {
    private let lock = NSLock()
    private let maxEntries = 12
    private var entries = [String]()
    private var lastWindowKey: String?
    private var lastVisibleTokens = Set<String>()

    public init() {}

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        lastWindowKey = nil
        lastVisibleTokens.removeAll()
    }

    public func seedInitialWindow(app: String, title: String, windowID: UInt32? = nil, visibleTokens: [String] = []) {
        lock.lock()
        defer { lock.unlock() }
        lastWindowKey = Self.windowKey(app: Self.sanitize(app, maxLen: 40), title: Self.sanitize(title, maxLen: 80), id: windowID)
        lastVisibleTokens = Self.tokenSet(visibleTokens)
    }

    @discardableResult
    public func recordWindowAndScreen(app: String, title: String, windowID: UInt32? = nil, visibleTokens: [String]? = nil) -> Bool {
        let safeApp = Self.sanitize(app, maxLen: 40)
        let safeTitle = Self.sanitize(title, maxLen: 80)
        guard !safeApp.isEmpty || !safeTitle.isEmpty else { return false }

        let key = Self.windowKey(app: safeApp, title: safeTitle, id: windowID)
        let currentSet = Self.tokenSet(visibleTokens ?? [])

        lock.lock()
        defer { lock.unlock() }

        let windowChanged = lastWindowKey != nil && lastWindowKey != key
        let newTokens = currentSet.subtracting(lastVisibleTokens).sorted().prefix(6)
        var added = false

        if windowChanged {
            var line = safeTitle.isEmpty
                ? "Switched to \(safeApp)"
                : "Switched to \(safeApp) — \"\(safeTitle)\""
            if !newTokens.isEmpty {
                line += " (visible: \(newTokens.joined(separator: ", ")))"
            }
            addLocked(line)
            added = true
        } else if !newTokens.isEmpty {
            let prefix = safeTitle.isEmpty ? "In \(safeApp)" : "In \(safeApp) (\"\(safeTitle)\")"
            addLocked("\(prefix): screen updated; new visible text: \(newTokens.joined(separator: ", "))")
            added = true
        }

        lastWindowKey = key
        if windowChanged || visibleTokens != nil {
            lastVisibleTokens = currentSet
        }
        return added
    }

    public func consumeAll() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard !entries.isEmpty else { return [] }
        let out = entries
        entries.removeAll()
        return out
    }

    public static func formatForPlannerPrompt(_ observed: [String]) -> String {
        guard !observed.isEmpty else { return "" }
        var lines = [
            "[SYSTEM · User paused AI control, operated the computer themselves, and resumed. Do NOT ask the user what they did — use these observed changes and the live screen to continue seamlessly:]"
        ]
        for item in observed {
            lines.append("- \(item)")
        }
        return lines.joined(separator: "\n")
    }

    public func consumeForPlannerPrompt() -> (summary: String, count: Int) {
        let items = consumeAll()
        return (Self.formatForPlannerPrompt(items), items.count)
    }

    private func addLocked(_ line: String) {
        if entries.last == line { return }
        entries.append(line)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    private static func windowKey(app: String, title: String, id: UInt32?) -> String {
        "\(app)\n\(title)\n\(id ?? 0)"
    }

    private static func tokenSet(_ raw: [String]) -> Set<String> {
        var set = Set<String>()
        for item in raw {
            let clean = sanitize(item, maxLen: 36).lowercased()
            if clean.count >= 2 {
                set.insert(clean)
                if set.count >= 60 { break }
            }
        }
        return set
    }

    private static func sanitize(_ raw: String, maxLen: Int) -> String {
        // Apply to titles as well as labels, before truncation can hide a sensitive suffix.
        guard !TargetEvidence.requiresPrivateInput(raw),
              raw.range(of: #"(?i)密碼|密码|驗證碼|验证码|金鑰|密钥|私鑰|私钥|secret|token|api[ _-]?key|\b(?:otp|pin|cvv|cvc|ssn)\b|@|://|[•●*]{3,}|\d{4,}|[A-Za-z0-9_-]{24,}"#,
                        options: .regularExpression) == nil else { return "" }
        let single = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if single.count <= maxLen { return single }
        return String(single.prefix(maxLen - 1)) + "…"
    }
}
