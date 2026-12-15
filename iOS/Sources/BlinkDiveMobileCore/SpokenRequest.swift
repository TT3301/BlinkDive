import Foundation

/// Apple sends revisions of one utterance. A trailing correction must cancel
/// the old request even if the next partial transcript rolls it back.
public struct SpokenRequest {
    public enum Update: Equatable {
        case waiting, stop, command(String)
    }

    private static let stopCommands: Set<String> = ["stop", "cancel", "stop please", "取消", "停止"]
    private static let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
    private var withdrawn: Set<String> = []

    public init() {}

    public static func pause(after text: String) -> Duration {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        if let last = words.last, ["and", "or", "then", "for", "to", "in", "with"].contains(last) {
            return .milliseconds(1150)
        }
        if case .maps = PhoneAction(text) { return .milliseconds(560) }
        if text.last.map({ ".!?。！？".contains($0) }) == true { return .milliseconds(620) }
        return .milliseconds(words.count < 3 ? 1050 : 850)
    }

    public mutating func receive(_ transcript: String) -> Update {
        let trim = Self.trim
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = text.trimmingCharacters(in: trim).lowercased()
        guard !key.isEmpty, !withdrawn.contains(key) else { return .waiting }
        if Self.stopCommands.contains(key) { return .stop }
        let marker = #"(?i)(?:[,，]\s*|\s+)(?:actually|i mean)\b[,\s…]*"#
        if let range = text.range(of: marker, options: .regularExpression) {
            let prior = text[..<range.lowerBound].trimmingCharacters(in: trim)
            let correction = String(text[range.upperBound...])
            if ![",", "，"].contains(text[range.lowerBound]),
               !Self.isCorrection(after: prior, revision: correction) {
                return .command(text)
            }
            withdrawn.insert(prior.lowercased())
            guard !correction.trimmingCharacters(in: trim).isEmpty else { return .waiting }
            return receive(correction)
        }
        return .command(text)
    }

    private static func isCorrection(after prior: String, revision: String) -> Bool {
        // A complete browser command or “in Maps” has an unambiguous end.
        if BrowserAgentPlanner.localPlan(for: prior) != nil { return true }
        guard let action = PhoneAction(prior, spoken: true) else { return false }
        if case .maps = action { return true }

        // Searches and shortcut names can contain “actually” as ordinary text.
        if PhoneAction(revision, spoken: true) != nil || BrowserAgentPlanner.localPlan(for: revision) != nil {
            return true
        }
        let key = revision.trimmingCharacters(in: trim).lowercased()
        guard key.isEmpty || stopCommands.contains(key) else { return false }
        if case .search(let query) = action,
           query.range(of: #"(?i)\b(i|we|you|they|he|she|it)$"#, options: .regularExpression) != nil {
            // Keep the subject of “when should I actually stop?” with its verb.
            return false
        }
        return true
    }
}
