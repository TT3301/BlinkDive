import Foundation

/// A confirmed moving target. Require a stable, disjoint position before each repeat.
public struct Follow: Sendable {
    public let initial: Label
    public let seconds: Int

    public init(initial: Label, seconds: Int) throws {
        guard (1...60).contains(seconds), !normalize(initial.text).isEmpty,
              !initial.rect.isEmpty else { throw WorkflowError.invalid }
        self.initial = initial
        self.seconds = seconds
    }

    public var summary: String {
        "Click “\(initial.text)” each time it moves for \(seconds)s. Press Esc to stop."
    }

    @MainActor
    public func run(first: Label, observe: () async throws -> [Label],
                    click: (Label) async throws -> Void,
                    progress: (Int) -> Void,
                    lookForChange: (() async throws -> [Label]?)? = nil) async throws -> Int {
        guard normalize(initial.text) == normalize(first.text), initial.sameLocation(as: first)
        else { throw WorkflowError.missing }
        try Task.checkCancellation()
        try await click(first)
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        var previous = first
        var candidate: Label?
        var sent = 1
        progress(sent)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let started = ContinuousClock.now
            let labels: [Label]
            if let lookForChange {
                guard let frame = try await lookForChange() else {
                    // Streamed captures arrive at display rate. Keep the candidate
                    // while waiting for a distinct confirming frame, without spinning.
                    let nextPoll = started.advanced(by: .milliseconds(4))
                    try await Task.sleep(until: min(nextPoll, deadline), clock: .continuous)
                    continue
                }
                labels = frame
            } else {
                labels = try await observe()
            }
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { break }
            switch LabelIndex(labels).match(initial.text, allowSubstring: false) {
            case .ambiguous: throw WorkflowError.ambiguous
            case .missing: candidate = nil
            case .found(let fresh):
                guard !fresh.hasCompetingControl(in: labels) else { throw WorkflowError.ambiguous }
                guard fresh.actionRole == initial.actionRole else { throw WorkflowError.missing }
                guard abs(initial.rect.width - fresh.rect.width) <= max(3, initial.rect.width * 0.1),
                      abs(initial.rect.height - fresh.rect.height) <= max(3, initial.rect.height * 0.1)
                else { throw WorkflowError.expired }
                // Adjacent targets can share an edge after downsampling.
                // CGRect.intersects also reports zero-area contact.
                let overlap = fresh.rect.intersection(previous.rect)
                if overlap.width > 0.001 && overlap.height > 0.001 {
                    candidate = nil
                } else if let pending = candidate, pending.sameLocation(as: fresh) {
                    try await click(fresh)
                    try Task.checkCancellation()
                    previous = fresh
                    candidate = nil
                    sent += 1
                    progress(sent)
                } else {
                    candidate = fresh
                }
            }
            if lookForChange == nil {
                let nextRead = started.advanced(by: .milliseconds(16))
                try await Task.sleep(until: min(nextRead, deadline), clock: .continuous)
            }
        }
        try Task.checkCancellation()
        return sent
    }
}
