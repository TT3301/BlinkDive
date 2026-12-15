import Foundation

public enum WorkflowError: LocalizedError, Equatable {
    case invalidButtons
    case invalid, ambiguous, missing, unchanged, expired, noPlanner, endpoint, unsupportedTarget, privateInput, server(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidButtons: return "List 2–12 visible button names separated by commas."
        case .invalid: return "Review the command. Use up to six distinct, short button labels."
        case .ambiguous: return "Several matches. Use a unique label."
        case .missing: return "No unique target. Try the full visible label."
        case .unchanged: return "The expected change was already visible. Check the window."
        case .expired: return "Could not verify the change. Check the window."
        case .noPlanner: return "Configure a model in BlinkDive → Settings."
        case .endpoint: return "Check the model and endpoint. Use HTTPS or local HTTP without a query."
        case .unsupportedTarget: return "The model's choice could not be verified. Which control do you mean?"
        case .privateInput: return "Enter private information directly in the app."
        case .server(let status): return "Model server returned HTTP \(status)."
        }
    }
}

/// A single reviewed sequence. The next label is also evidence of a transition.
public struct Workflow: Equatable, Sendable {
    public let clicks: [String]
    public let evidence: String?

    public init(clicks: [String], evidence: String? = nil) throws {
        let fields = clicks + [evidence].compactMap { $0 }
        let keys = fields.map(normalize)
        guard (1...6).contains(clicks.count), !keys.contains(""),
              Set(keys).count == keys.count,
              fields.allSatisfy({ $0.count <= 120 && $0.rangeOfCharacter(from: .controlCharacters) == nil })
        else { throw WorkflowError.invalid }
        self.clicks = clicks
        self.evidence = evidence
    }

    public var summary: String {
        var items = clicks.map { "“\($0)”" }
        if let evidence { items.append("Check “\(evidence)”") }
        return items.joined(separator: " → ")
    }

    /// Only offer an editable remainder when parsing it preserves every label.
    public func remainingCommand(after sent: Int) -> String? {
        guard clicks.indices.contains(sent) else { return nil }
        let pending = Array(clicks.dropFirst(sent))
        var commands = pending.map { "Click \($0)" }
        if let evidence { commands.append("verify \(evidence)") }
        let command = commands.joined(separator: " then ")
        guard let parsed = try? Workflow.parse(command),
              parsed.clicks == pending, parsed.evidence == evidence else { return nil }
        return command
    }

    public static func parse(_ input: String) throws -> Workflow {
        let separator = try NSRegularExpression(pattern: #"(?i)\s*,?\s+(?:and\s+)?then\s+"#)
        let text = separator.stringByReplacingMatches(in: input, range: NSRange(input.startIndex..., in: input),
                                                     withTemplate: "\n")
        var commands = text.components(separatedBy: "\n")
        var expected: String?
        if let last = commands.last, last.lowercased().hasPrefix("verify ") {
            expected = String(last.dropFirst(7))
            commands.removeLast()
        }
        let names = try commands.map { command -> String in
            guard case .click(let target) = Intent.parse(command) else { throw WorkflowError.invalid }
            return target
        }
        return try Workflow(clicks: names, evidence: expected)
    }

    public func resolve(in labels: [Label]) throws -> Label {
        let index = LabelIndex(labels)
        switch index.match(clicks[0], allowSubstring: false) {
        case .found(let label):
            guard !label.hasCompetingControl(in: labels) else { throw WorkflowError.ambiguous }
            // A later step or the final result can appear while the user reviews the plan.
            if let evidence, index.match(evidence, allowSubstring: false) != .missing {
                throw WorkflowError.unchanged
            }
            guard clicks.dropFirst().allSatisfy({ index.match($0, allowSubstring: false) == .missing })
            else { throw WorkflowError.unchanged }
            return label
        case .missing: throw WorkflowError.missing
        case .ambiguous: throw WorkflowError.ambiguous
        }
    }

    /// The caller has already revalidated the reviewed first target. Each later click
    /// depends on a new, stable label and a fresh check in the original window.
    @MainActor
    public func run(first: Label, initial: [Label],
                    observe: () async throws -> [Label],
                    click: (Label) async throws -> Void,
                    progress: (String) -> Void,
                    transitionTimeout: Duration = .seconds(4)) async throws -> String {
        guard try resolve(in: initial) == first else { throw WorkflowError.missing }
        var screen = initial
        var target = first
        for i in clicks.indices {
            try Task.checkCancellation()
            let next = i + 1 < clicks.count ? clicks[i + 1] : evidence
            if let next, LabelIndex(screen).match(next, allowSubstring: false) != .missing {
                throw WorkflowError.unchanged
            }
            progress("Step \(i + 1) of \(clicks.count) · \(target.text)")
            try await click(target)
            try Task.checkCancellation()
            guard let next else {
                return "Sent \(i + 1) \(i == 0 ? "click" : "clicks"). Check the result."
            }
            progress("Checking for “\(next)”…")
            let deadline = ContinuousClock.now.advanced(by: transitionTimeout)
            var candidate: Label?
            var stable: Label?
            // A transition can briefly pair new text with an old control.
            // Only the final, read-only check can retry a conflicting frame.
            var canRetryConflict = i == clicks.count - 1
            var backoff = 20
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                let started = ContinuousClock.now
                screen = try await observe()
                try Task.checkCancellation()
                guard ContinuousClock.now <= deadline else { break }
                switch LabelIndex(screen).match(next, allowSubstring: false) {
                case .missing:
                    candidate = nil
                case .found(let fresh) where !fresh.hasCompetingControl(in: screen):
                    if let candidate, candidate.sameLocation(as: fresh) { stable = fresh }
                    candidate = fresh
                case .ambiguous, .found:
                    guard canRetryConflict else { throw WorkflowError.ambiguous }
                    canRetryConflict = false
                    candidate = nil
                }
                if stable != nil { break }
                // Count observation time towards the interval between independent reads.
                let interval = candidate == nil ? backoff : 50
                backoff = candidate == nil ? min(backoff * 2, 120) : 20
                let nextSample = started.advanced(by: .milliseconds(interval))
                try await Task.sleep(until: min(nextSample, deadline), clock: .continuous)
            }
            guard let stable else { throw WorkflowError.expired }
            target = stable
        }
        return "Found “\(target.text)” after \(clicks.count) \(clicks.count == 1 ? "step" : "steps")."
    }
}
