import Foundation

/// A fixed keypad or toolbar. Unlike a navigation workflow, every button
/// must be present before the first press and stay at its reviewed location.
public struct ButtonSequence: Sendable {
    public let buttons: [Label]

    public init(_ list: String, in controls: [Label]) throws {
        let names = list.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard (2...12).contains(names.count), list.count <= 240,
              list.rangeOfCharacter(from: .controlCharacters) == nil,
              names.allSatisfy({ !$0.isEmpty && $0.count <= 40 })
        else { throw WorkflowError.invalidButtons }
        buttons = try names.map { name in
            switch Self.match(name, in: controls) {
            case .missing: throw WorkflowError.missing
            case .ambiguous: throw WorkflowError.ambiguous
            case .found(let button):
                guard button.actionRole == "AXButton", !button.rect.isEmpty
                else { throw WorkflowError.missing }
                guard !button.hasCompetingControl(in: controls) else { throw WorkflowError.ambiguous }
                return button
            }
        }
    }

    // On a keypad, punctuation can be the entire name of a button.
    static func match(_ name: String, in controls: [Label]) -> LabelIndex.Match {
        let matches = controls.filter { $0.text.caseInsensitiveCompare(name) == .orderedSame }
        guard let first = matches.first else { return .missing }
        return matches.count == 1 ? .found(first) : .ambiguous
    }

    public var summary: String {
        buttons.map { "“\($0.text)”" }.joined(separator: " → ")
    }

    @MainActor
    public func run(initial: [Label], observe: () async throws -> [Label],
                    preview: (Int, Label) -> Void, click: (Label) async throws -> Void) async throws {
        for button in buttons {
            try validate(button, controls: initial)
        }
        for (step, button) in buttons.enumerated() {
            try Task.checkCancellation()
            preview(step + 1, button)
            let controls = try await observe()
            try Task.checkCancellation()
            try validate(button, controls: controls)
            try await click(button)
            try Task.checkCancellation()
        }
    }

    private func validate(_ button: Label, controls: [Label]) throws {
        guard case .found(let fresh) = Self.match(button.text, in: controls),
              fresh == button, !fresh.hasCompetingControl(in: controls)
        else { throw WorkflowError.expired }
    }
}
