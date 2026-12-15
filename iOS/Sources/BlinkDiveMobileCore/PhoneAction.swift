import Foundation

/// Only explicit requests with a known destination can bypass the assistant.
public enum PhoneAction: Equatable, Sendable {
    case maps(String)
    case search(String)
    case shortcut(String)

    public init?(_ request: String, spoken: Bool = false) {
        let input = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let isShortcut = input.lowercased().hasPrefix("run shortcut ") || input.hasPrefix("运行快捷指令") || input.hasPrefix("執行捷徑")
        let text = isShortcut && !spoken ? input : input.trimmingCharacters(in: CharacterSet(charactersIn: ".。!?！？"))
        let lower = text.lowercased()
        func argument(after prefix: String, before suffix: String = "") -> String? {
            guard lower.hasPrefix(prefix), lower.hasSuffix(suffix) else { return nil }
            let content = text.dropFirst(prefix.count).dropLast(suffix.count)
            let value = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }

        if let place = argument(after: "find ", before: " in maps") ?? argument(after: "地图搜索") ?? argument(after: "地圖搜尋") {
            self = .maps(place)
        } else if let query = argument(after: "search for ") ?? argument(after: "搜索") ?? argument(after: "搜尋") {
            self = .search(query)
        } else if let name = argument(after: "run shortcut ") ?? argument(after: "运行快捷指令") ?? argument(after: "執行捷徑") {
            self = .shortcut(name)
        } else {
            return nil
        }
    }

    public var value: String {
        switch self {
        case .maps(let value), .search(let value), .shortcut(let value): return value
        }
    }

    public var title: String {
        switch self {
        case .maps: return "Open in Maps"
        case .search: return "Search the web"
        case .shortcut: return "Run Shortcut"
        }
    }

    public var url: URL? {
        let base: String
        let key: String
        switch self {
        case .maps: (base, key) = ("https://maps.apple.com/", "q")
        case .search: (base, key) = ("https://duckduckgo.com/", "q")
        case .shortcut: (base, key) = ("shortcuts://run-shortcut", "name")
        }
        var parts = URLComponents(string: base)
        parts?.queryItems = [URLQueryItem(name: key, value: value)]
        let encoded = parts?.percentEncodedQuery
        parts?.percentEncodedQuery = encoded?.replacingOccurrences(of: "+", with: "%2B")
        return parts?.url
    }
}
