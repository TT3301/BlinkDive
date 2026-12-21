import Foundation

/// Stops a desktop agent from clicking the same control forever when the page
/// does not change, which is the usual failure on configurators such as
/// storage and color pickers.
public struct ActionLoopGuard: Equatable, Sendable {
    public private(set) var lastAction = ""
    public private(set) var repeats = 0
    public private(set) var noChange = 0

    public init() {}

    public mutating func shouldSkipRepeat(actionKey: String, alreadySelected: Bool) -> Bool {
        if alreadySelected { return true }
        return !actionKey.isEmpty && actionKey == lastAction && repeats >= 1
    }

    /// Returns true when the agent should stop and ask instead of clicking again.
    public mutating func record(actionKey: String, changed: Bool) -> Bool {
        if actionKey == lastAction {
            repeats += 1
        } else {
            lastAction = actionKey
            repeats = 1
        }
        if changed {
            noChange = 0
            lastAction = ""
            repeats = 0
        } else {
            noChange += 1
        }
        return repeats >= 2 || noChange >= 3
    }

    public static func fingerprint(_ labels: [Label]) -> String {
        labels.prefix(80).map { label in
            let selected = label.isChecked == true ? "1" : "0"
            return "\(normalize(label.text)):\(selected)"
        }.joined(separator: "|")
    }
}
