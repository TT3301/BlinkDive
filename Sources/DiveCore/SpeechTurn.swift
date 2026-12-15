import Foundation

/// Each recognition update replaces the entire transcript. A pause after
/// "actually" revokes the first target even if recognition rolls back a word.
public struct SpeechTurn {
    public enum Update: Equatable {
        case waiting, stop, command(String)
    }

    // The same target can be requested again with a later correction.
    // Punctuation and equivalent verbs can change during recognition.
    private var supersededAt: [String: Int] = [:]
    public private(set) var asking = false

    private static func targetKey(_ text: String) -> String {
        switch Intent.parse(text) {
        case .click(let name), .point(let name): return normalize(name)
        default: return normalize(text)
        }
    }

    public init() {}

    public mutating func receive(_ transcript: String) -> Update {
        let text = Intent.requestText(transcript)
        let intent = Intent.parse(transcript)
        if intent == .stop { return .stop }
        // Recognition may shorten "Ask how to click Print" to "Click Print".
        // Keep the rest of this turn in question mode even during a rollback.
        if case .ask = intent { asking = true }
        else if asking { return .waiting }
        if case .type = intent { return .command(transcript) }
        let key = normalize(text)
        guard !key.isEmpty else { return .waiting }
        if text.range(of: #"(?i)\b(?:stop|cancel)(?:\s+please)?[.!?]*$"#, options: .regularExpression) != nil {
            switch intent {
            case .click(let name), .point(let name):
                if ["stop", "cancel"].contains(normalize(name)) {
                    return supersededAt[normalize(name)] != nil ? .waiting : .command(transcript)
                }
            default: break
            }
            return .stop
        }
        if case .ask(let question, _) = intent {
            return question.isEmpty ? .waiting : .command(transcript)
        }
        let changes = Intent.corrections(in: text)
        guard let change = changes.last else {
            guard supersededAt[Self.targetKey(text)] == nil else { return .waiting }
            if ["click", "clickon", "pointto", "find", "type", "task", "follow"].contains(key) {
                return .waiting
            }
            return .command(transcript)
        }
        let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let original = text[..<change.lowerBound].trimmingCharacters(in: separators)
        // A recognition update can deliver multiple corrections at once and
        // later shorten the transcript to just a previously revoked target.
        var start = text.startIndex
        for (index, marker) in changes.enumerated() {
            let discarded = text[start..<marker.lowerBound].trimmingCharacters(in: separators)
            let target = Self.targetKey(discarded)
            supersededAt[target] = max(index, supersededAt[target] ?? 0)
            start = marker.upperBound
        }
        let replacement = Intent.requestText(String(text[change.upperBound...]))
        guard !normalize(replacement).isEmpty,
              !Intent.prefixes.contains(where: { normalize($0.0) == normalize(replacement) })
        else { return .waiting }
        let revised = Intent.parse(replacement)
        if revised == .stop { return .stop }
        if let index = supersededAt[Self.targetKey(replacement)], index >= changes.count {
            return .waiting
        }
        // Workflow corrections belong to the individual step.
        if case .sequence = intent { return .command(transcript) }
        if case .task = intent { return .command(transcript) }
        guard let (prefix, _) = Intent.prefixes.first(where: { original.lowercased().hasPrefix($0.0) }) else {
            return .command(replacement)
        }
        if case .point(let query) = revised, query == replacement {
            return .command(prefix + replacement)
        }
        return .command(replacement)
    }
}
