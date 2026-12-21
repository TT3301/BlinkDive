import Foundation

/// Speak-while-acting clause splitter. A completed clause can start as soon as
/// the next clause begins, without waiting for the speaker to finish.
public enum StreamingClauses {
    private static let openEndings: Set<String> = [
        "and", "then", "to", "in", "on", "the", "a", "an", "for", "with",
        "at", "of", "into", "onto", "by", "from", "or", "but", "so",
        "please", "click", "open", "find", "press", "type", "launch",
        "select", "choose", "scroll", "follow", "ask", "go", "switch"
    ]

    private static let chineseOpenEndings = [
        "然后", "然後", "接着", "接著", "并且", "並且", "并", "並", "再",
        "打开", "打開", "点击", "點擊", "输入", "輸入", "查找", "启动", "啟動"
    ]

    private static let bareVerbs: Set<String> = [
        "click", "open", "find", "press", "type", "launch", "select", "choose",
        "scroll", "follow", "ask", "please", "go", "switch", "start", "run"
    ]

    public static func split(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.range(of: #"(?i)^(?:please[,\s]+)?(?:type|enter|write|input|输入|輸入|打字)\s+"#,
                         options: .regularExpression) != nil {
            return [trimmed]
        }
        if case .type = Intent.parse(trimmed) {
            return [trimmed]
        }
        switch Intent.parse(trimmed) {
        case .ask, .follow:
            return [trimmed]
        default:
            break
        }
        let pattern = #"(?:[，,；;。!！?？]+|\s+(?:and\s+then|then|and|also)(?:\s+|$)|(?:然后|然後|接着|接著|并且|並且)|再(?=(?:打开|打開|点击|點擊|搜索|搜尋|查找|输入|輸入|关闭|關閉|刷新|新建|切换|切換|滚动|滾動|按)))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return [trimmed]
        }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        var parts = [String]()
        var cursor = trimmed.startIndex
        for match in regex.matches(in: trimmed, range: range) {
            guard let matchRange = Range(match.range, in: trimmed) else { continue }
            parts.append(stripFiller(String(trimmed[cursor..<matchRange.lowerBound])))
            cursor = matchRange.upperBound
        }
        parts.append(stripFiller(String(trimmed[cursor...])))
        var result = [String]()
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            if isLast {
                result.append(part)
            } else if part.count >= 2 {
                result.append(part)
            }
        }
        return result
    }

    public static func endsOpen(_ text: String) -> Bool {
        let outer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if outer.isEmpty { return true }
        if outer.hasSuffix(",") || outer.hasSuffix("，") || outer.hasSuffix(";") || outer.hasSuffix("、") {
            return true
        }
        let compact = outer.replacingOccurrences(of: " ", with: "")
        if chineseOpenEndings.contains(where: { compact.hasSuffix($0) }) { return true }
        let words = outer.split(whereSeparator: \.isWhitespace)
        guard let last = words.last else { return true }
        let cleaned = last.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?"))
        return openEndings.contains(cleaned.lowercased())
    }

    public static func isBareVerb(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(?i)^(?:please[,\s]+)"#, with: "", options: .regularExpression)
        if bareVerbs.contains(trimmed.lowercased()) { return true }
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        return ["打开", "打開", "点击", "點擊", "输入", "輸入", "查找", "启动", "啟動",
                "按下", "选择", "選擇", "打", "开", "開", "点", "點"].contains(compact)
    }

    public static func isActionable(_ clause: String) -> Bool {
        let cleaned = stripFiller(clause)
        guard !cleaned.isEmpty, !endsOpen(cleaned), !isBareVerb(cleaned) else { return false }
        if cleaned.count < 2 { return false }
        switch Intent.parse(cleaned) {
        case .ask, .task, .follow, .stop:
            return Intent.parse(cleaned) == .stop
        default:
            return true
        }
    }

    public static func coreKey(_ clause: String) -> String {
        stripFiller(clause)
            .lowercased()
            .replacingOccurrences(of: #"[\s，,。\.!！?？;；、"'“”‘’]+"#, with: "", options: .regularExpression)
    }

    public static func alreadyDispatched(_ clause: String, in dispatched: [String]) -> Bool {
        alreadyDispatched(clause, at: max(0, dispatched.count - 1), in: dispatched)
            && !dispatched.isEmpty
            && dispatched.last == coreKey(clause)
    }

    /// Match by clause position so “scroll down then scroll down” can run twice,
    /// while a growing revision of the same clause is not dispatched again.
    public static func alreadyDispatched(_ clause: String, at index: Int, in dispatched: [String]) -> Bool {
        let key = coreKey(clause)
        if key.isEmpty { return true }
        guard index >= 0, index < dispatched.count else { return false }
        let existing = dispatched[index]
        if existing == key { return true }
        if existing.count >= 4, key.count >= 4,
           key.hasPrefix(existing) || existing.hasPrefix(key) {
            return true
        }
        return false
    }

    /// Ready clauses in speaking order. While the speaker is still talking,
    /// every clause except the unfinished tail can start immediately.
    public static func extractReady(
        _ transcript: String,
        isFinal: Bool,
        dispatchedCores: [String]
    ) -> (ready: [String], pendingTail: String?) {
        let clauses = split(transcript)
        guard !clauses.isEmpty else { return ([], nil) }
        var ready = [String]()
        let committed = isFinal ? clauses.count : max(0, clauses.count - 1)
        if committed > 0 {
            for index in 0..<committed {
                let clause = clauses[index]
                if isActionable(clause), !alreadyDispatched(clause, at: index, in: dispatchedCores) {
                    ready.append(clause)
                }
            }
        }
        let tail = isFinal ? nil : clauses.last
        return (ready, tail)
    }

    /// A single finished clause can start before the speaker stops, once the
    /// words already name a complete action.
    public static func readyTail(_ transcript: String) -> String? {
        let clauses = split(transcript)
        guard clauses.count == 1, isActionable(clauses[0]) else { return nil }
        return clauses[0]
    }

    public static func stripFiller(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "，,、;；。 "))
        let pattern = #"^(?:(?:然后|然後|接着|接著|并且|並且|再|那|那个|那個|帮我|幫我|请|請)[，,、\s]*|(?:and\s+then|then|and|so|um|uh|well|ok|okay|please)\s+)"#
        for _ in 0..<4 {
            let next = value.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if next == value { break }
            value = next
        }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "。.!！?？，,、 "))
    }
}
