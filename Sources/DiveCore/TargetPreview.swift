import Foundation

/// The same local decision drives live speech, submission and the offline replay.
public enum TargetPreview: Equatable {
    case highlight(Label)
    case click(Label, goal: String?)
    case unmatched(String, explicitTask: Bool)
    case missing, ambiguous, alreadySet, unknownState

    public static func resolve(_ input: String, in labels: [Label]) -> TargetPreview {
        var goal: String
        let explicitTask: Bool
        let parsed = Intent.parse(input)
        let intent: Intent
        if case .task(let command) = parsed {
            goal = command
            explicitTask = true
            intent = Intent.parse(command)
        } else {
            goal = input
            explicitTask = false
            intent = parsed
        }
        switch intent {
        case .click, .point:
            goal = Intent.correctedTarget(Intent.requestText(goal)) ?? goal
            guard !goal.isEmpty else { return .missing }
        case .ask: return .missing
        default: break
        }
        let request = Intent.requestText(goal)
        if case .point(let query) = intent, query != request {
            return highlight(query, in: labels)
        }
        switch LocalGoal.evaluate(request: request, intent: intent, in: labels) {
        case .found(let label): return .click(label, goal: goal)
        case .ambiguous: return .ambiguous
        case .alreadySet: return .alreadySet
        case .unknownState: return .unknownState
        case .missing: break
        }
        switch intent {
        case .point(let query) where !explicitTask:
            let result = highlight(query, in: labels)
            if result != .missing { return result }
        case .click(let query) where !explicitTask:
            // Preserve literal clicks on OCR-only text. Inferred actions require Accessibility.
            if request.lowercased().hasPrefix("click ") {
                switch LabelIndex(labels).match(query, allowSubstring: false) {
                case .found(let label):
                    if label.hasCompetingControl(in: labels) { return .ambiguous }
                    return .click(label, goal: nil)
                case .ambiguous: return .ambiguous
                case .missing: break
                }
            }
        case .stop: return .missing
        default: break
        }
        guard !normalize(request).isEmpty else { return .missing }
        return .unmatched(goal, explicitTask: explicitTask)
    }

    private static func highlight(_ query: String, in labels: [Label]) -> TargetPreview {
        switch LabelIndex(labels).match(query, allowSubstring: true) {
        case .found(let label): return .highlight(label)
        case .ambiguous: return .ambiguous
        case .missing: return .missing
        }
    }
}
