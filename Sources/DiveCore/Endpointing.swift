import Foundation

/// Graduated endpointing: how long the transcript may stall before a spoken
/// command may be submitted, given how complete it already looks. Submission
/// itself is still gated by measured microphone quiet, so a shorter stall
/// only matters once speech has actually ended; a command that still expects
/// more words keeps the conservative wait.
public enum Endpointing {
    /// Words that strongly suggest the sentence continues after them.
    private static let openEndings: Set<String> = [
        "and", "then", "to", "in", "on", "the", "a", "an", "for", "with",
        "at", "of", "into", "onto", "by", "from", "or", "but", "so",
    ]

    public static func endsOpen(_ text: String) -> Bool {
        let outer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Trailing conjunction punctuation signals continuation as well.
        if outer.hasSuffix(",") || outer.hasSuffix(";") { return true }
        let trimmed = outer.lowercased()
        guard let last = trimmed.split(separator: " ").last else { return false }
        return openEndings.contains(String(last).trimmingCharacters(in: CharacterSet(charactersIn: ",;.")))
    }

    /// Milliseconds to wait after the last transcript update before the
    /// quiet-gated submission loop may start.
    ///
    /// - resolved: the command's target is already previewed/resolved, or the
    ///   intent needs no on-screen target at all.
    public static func stallMilliseconds(for text: String, resolved: Bool) -> Int {
        if endsOpen(text) { return 1400 }
        return resolved ? 500 : 1400
    }

    /// Whether the intent is actionable without resolving any screen target.
    public static func isSelfContained(_ intent: Intent) -> Bool {
        switch intent {
        case .scroll, .repeatScroll, .key, .shortcut, .openApplication, .openAddress,
             .clickAtPointer, .browserCommand, .clickPoint, .drag, .type, .pressInOrder:
            return true
        case .stop, .point, .click, .typeIn, .task, .sequence, .ask, .follow:
            return false
        }
    }
}
