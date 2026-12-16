import Foundation

/// Apple sends revisions of one utterance. A trailing correction must cancel
/// the old request even if the next partial transcript rolls it back.
public struct SpokenRequest {
    public enum Update: Equatable {
        case waiting, stop, command(String)
    }

    private static let stopCommands: Set<String> = ["stop", "cancel", "stop please", "取消", "停止", "停下", "停止任务", "停止任務", "やめて", "정지", "arrête", "detente", "stopp"]
    private static let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
    private var withdrawn: Set<String> = []

    public init() {}

    public static func pause(after text: String) -> Duration {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        if let last = words.last, ["and", "or", "then", "for", "to", "in", "with", "actually"].contains(last) {
            return .milliseconds(1150)
        }
        if ["然后", "接着", "改成", "不对", "不對", "以及", "接著", "and then"].contains(where: { text.hasSuffix($0) }) {
            return .milliseconds(1250)
        }
        if LiveNavigation.parse(text) != nil { return .milliseconds(470) }
        if BrowserAgentPlanner.localPlan(for: text) != nil { return .milliseconds(390) }
        if case .maps = PhoneAction(text) { return .milliseconds(420) }
        if text.last.map({ ".!?。！？".contains($0) }) == true { return .milliseconds(620) }
        return .milliseconds(words.count < 3 ? 1050 : 850)
    }

    public mutating func receive(_ transcript: String) -> Update {
        let trim = Self.trim
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = text.trimmingCharacters(in: trim).lowercased()
        guard !key.isEmpty, !withdrawn.contains(key) else { return .waiting }
        if Self.stopCommands.contains(key) { return .stop }
        if let range = text.range(of: #"[，,]\s*(?:不对|不對|我是说|我是說|改成)[，,\s…]*"#, options: .regularExpression) {
            let previous = text[..<range.lowerBound].trimmingCharacters(in: trim)
            let update = String(text[range.upperBound...])
            if LiveNavigation.parse(previous) != nil || PhoneAction(previous) != nil || BrowserAgentPlanner.localPlan(for: previous) != nil ||
                PhonePlan.stripped(previous) != nil {
                withdrawn.insert(previous.lowercased())
                return update.isEmpty ? .waiting : receive(update)
            }
        }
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
        if LiveNavigation.parse(prior) != nil || BrowserAgentPlanner.localPlan(for: prior) != nil { return true }
        guard let action = PhoneAction(prior, spoken: true) else { return false }
        if case .maps = action { return true }

        // Searches and shortcut names have no explicit end. Keep a trailing
        // marker as literal text, and keep a verb attached to its subject or “to”.
        let key = revision.trimmingCharacters(in: trim).lowercased()
        guard !key.isEmpty,
              action.value.range(of: #"(?i)\b(i|we|you|they|he|she|it|to)$"#,
                                 options: .regularExpression) == nil else { return false }
        return stopCommands.contains(key)
            || PhoneAction(revision, spoken: true) != nil
            || BrowserAgentPlanner.localPlan(for: revision) != nil
    }
}
