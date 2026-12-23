import Foundation

/// Explicit screen-selection syntax; never interpret arbitrary dictated text as
/// a request to switch displays. Display 1 is the primary, others ordered by layout.
public struct DisplayCommand: Equatable, Sendable {
    public let number: Int
    public let command: String?

    public static func parse(_ text: String) -> DisplayCommand? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = #"(?:the\s+)?(?:(?:screen|monitor|display)\s*([1-9][0-9]?)|(first|second|third|fourth)\s+(?:screen|monitor|display))"#
        let patterns = [#"(?i)^(?:switch\s+to|focus|go\s+to)\s+"# + display + #"[.!]?$"#,
                        #"(?i)^(.+?)\s+on\s+"# + display + #"[.!]?$"#]
        let ordinals = ["first": 1, "second": 2, "third": 3, "fourth": 4]
        for (index, pattern) in patterns.enumerated() {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let match = re.firstMatch(in: value, range: NSRange(value.startIndex..., in: value))
            else { continue }
            func capture(_ i: Int) -> String? {
                Range(match.range(at: i), in: value).map { String(value[$0]) }
            }
            let offset = index == 1 ? 2 : 1
            let number = capture(offset).flatMap(Int.init) ?? capture(offset + 1).flatMap { ordinals[$0.lowercased()] }
            if let n = number {
                if index == 0 { return DisplayCommand(number: n, command: nil) }
                if let command = capture(1), case .click = Intent.parse(command) {
                    return DisplayCommand(number: n, command: command)
                }
            }
        }
        let zh = #"^(?:切换到|切換到|切到|聚焦)(?:第)?([一二三四1-9])(?:个|個|号|號)?(?:屏幕|螢幕|显示器|顯示器)[。！!]?$"#
        if let re = try? NSRegularExpression(pattern: zh),
           let m = re.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
           let r = Range(m.range(at: 1), in: value) {
            let n = String(value[r]); if let i = Int(n) ?? ["一": 1, "二": 2, "三": 3, "四": 4][n] {
                return DisplayCommand(number: i, command: nil)
            }
        }
        return nil
    }
}
