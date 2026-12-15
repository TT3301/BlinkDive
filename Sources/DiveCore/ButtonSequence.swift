import Foundation

/// A fixed keypad or toolbar. Unlike a navigation workflow, every button
/// must be present before the first press and stay at its reviewed location.
public struct ButtonSequence: Sendable {
    public let buttons: [Label]

    public init(_ list: String, in controls: [Label]) throws {
        let names = list.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard (2...12).contains(names.count), list.count <= 240,
              list.rangeOfCharacter(from: .controlCharacters) == nil,
              names.allSatisfy({ !normalize($0).isEmpty && $0.count <= 40 })
        else { throw WorkflowError.invalidButtons }
        let index = LabelIndex(controls)
        buttons = try names.map { name in
            switch index.match(name, allowSubstring: false) {
            case .missing: throw WorkflowError.missing
            case .ambiguous: throw WorkflowError.ambiguous
            case .found(let button):
                guard button.actionRole == "AXButton", !button.rect.isEmpty,
                      button.text.caseInsensitiveCompare(name) == .orderedSame
                else { throw WorkflowError.missing }
                guard !button.hasCompetingControl(in: controls) else { throw WorkflowError.ambiguous }
                return button
            }
        }
    }

    public var summary: String {
        buttons.map { "“\($0.text)”" }.joined(separator: " → ")
    }

    @MainActor
    public func run(initial: [Label], observe: () async throws -> [Label],
                    preview: (Int, Label) -> Void, click: (Label) async throws -> Void) async throws {
        let index = LabelIndex(initial)
        for button in buttons {
            try validate(button, index: index, controls: initial)
        }
        for (step, button) in buttons.enumerated() {
            try Task.checkCancellation()
            preview(step + 1, button)
            let controls = try await observe()
            try Task.checkCancellation()
            try validate(button, index: LabelIndex(controls), controls: controls)
            try await click(button)
            try Task.checkCancellation()
        }
    }

    private func validate(_ button: Label, index: LabelIndex, controls: [Label]) throws {
        guard case .found(let fresh) = index.match(button.text, allowSubstring: false),
              fresh == button, !fresh.hasCompetingControl(in: controls)
        else { throw WorkflowError.expired }
    }
}
