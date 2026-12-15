import Foundation

/// Apple sends revisions of one utterance. A trailing correction must cancel
/// the old request even if the next partial transcript rolls it back.
public struct SpokenRequest {
    public enum Update: Equatable {
        case waiting, stop, command(String)
    }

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
        let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = text.trimmingCharacters(in: trim).lowercased()
        guard !key.isEmpty, !withdrawn.contains(key) else { return .waiting }
        if ["stop", "cancel", "stop please", "取消", "停止"].contains(key) { return .stop }
        let marker = #"(?i)(?:[,，]\s*|\s+)(?:actually|i mean)\b[,\s…]*"#
        if let range = text.range(of: marker, options: .regularExpression) {
            let prior = text[..<range.lowerBound].trimmingCharacters(in: trim)
            // Without punctuation, require a complete command with a clear end.
            // “When should I actually stop?” is still a question.
            if ![",", "，"].contains(text[range.lowerBound]) {
                guard prior.lowercased().hasSuffix(" in maps"), case .maps = PhoneAction(prior) else {
                    return .command(text)
                }
            }
            withdrawn.insert(prior.lowercased())
            let correction = String(text[range.upperBound...])
            guard !correction.trimmingCharacters(in: trim).isEmpty else { return .waiting }
            return receive(correction)
        }
        return .command(text)
    }
}
