import Foundation

/// Detects a spoken request to cancel and undo the previous step.
/// A rollback phrase must be the whole utterance. "不对，点打印" is a correction,
/// not a rollback.
public enum RollbackPhrase {
    public static func matches(_ raw: String) -> Bool {
        let compact = compactForm(raw)
        guard !compact.isEmpty else { return false }
        if exact.contains(compact) { return true }
        for prefix in ["不要点", "不要點", "别点", "別點"] where compact.hasPrefix(prefix) {
            let rest = String(compact.dropFirst(prefix.count))
            return rest.isEmpty || ["了", "啦", "啊", "呀"].contains(rest)
        }
        return false
    }

    public static func compactForm(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: #"[\s，,。\.!！?？、~～'’`]+"#, with: "", options: .regularExpression)
    }

    private static let exact: Set<String> = [
        "错了", "错了错了", "錯了", "錯了錯了",
        "算了", "算了算了",
        "不要点", "不要點", "不要点击", "不要點擊", "别点", "別點", "别点击", "別點擊",
        "撤回", "回退", "撤销", "撤銷", "取消上一步", "撤回上一步", "回退上一步",
        "undo", "undothat", "undothelaststep", "revert", "nevermind",
        "dontclick", "donotclick", "wrong", "wrongwrong", "cancelthat", "goback"
    ]
}

public struct ActionJournal: Sendable {
    public enum Entry: Equatable, Sendable {
        case click(String)
        case type(String)
        case scroll(up: Bool, lines: Int, paced: Bool = false)
        case shortcut(String)
        case open(String)
        case other(String)
    }

    public private(set) var entries: [Entry] = []

    public init() {}

    public mutating func record(_ entry: Entry) {
        entries.append(entry)
        if entries.count > 40 { entries.removeFirst(entries.count - 40) }
    }

    public mutating func pop() -> Entry? {
        entries.popLast()
    }

    public var last: Entry? { entries.last }
}
