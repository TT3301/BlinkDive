import Foundation

/// Independent support for a model-selected single control. Never ranks or selects a different one.
public struct TargetEvidence {
    private let phrase: String
    private let request: Set<String>

    init(goal: String) {
        phrase = Intent.requestText(goal)
        request = Self.requiresPrivateInput(goal) ? [] : Self.terms(phrase)
    }

    public static func requiresPrivateInput(_ goal: String) -> Bool {
        goal.range(of: #"(?i)\b(?:passwords?|passcodes?|passphrases?|one[ -]time codes?|verification codes?)\b"#,
                   options: .regularExpression) != nil
    }

    private static let ignored: Set<String> = [
        "a", "an", "the", "to", "and", "of", "for", "it", "me", "my", "your", "with",
        "this", "that", "is", "do", "you", "please", "button", "link", "option", "menu", "icon",
        "click", "select", "choose", "tap", "press", "show", "open", "view"
    ]
    private static let opposites = [
        ("enable", "disable"), ("accept", "decline"), ("add", "remove"), ("start", "stop"),
        ("save", "delete"), ("undo", "redo"), ("on", "off"), ("left", "right"),
        ("next", "previous"), ("increase", "decrease"), ("connect", "disconnect")
    ]

    private static func terms(_ text: String) -> Set<String> {
        let split = text.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression)
        let words = split.lowercased().split { !$0.isLetter && !$0.isNumber }
        var result = Set(words.map { word in
            if word == "vertically" || word == "horizontally" { return String(word.dropLast(2)) }
            return String(word)
        }).subtracting(ignored)
        if result.contains("blank") && !result.isDisjoint(with: ["create", "start", "make"]) {
            result.insert("new")
        }
        return result
    }

    func supports(label: String, alternatives: [String]) -> Bool {
        let control = Self.terms(label)
        guard !request.isEmpty, !control.isEmpty,
              request.isDisjoint(with: ["not", "never", "don", "without"]) else { return false }
        // Only the local resolver can check the dialog title and control role.
        if control == ["allow"] || control == ["apply"] || control == ["login"] ||
            control == ["signin"] || control == ["log", "in"] || control == ["sign", "in"] {
            return false
        }
        let qualifiers: Set<String> = ["first", "last", "all", "every", "permanently"]
        guard control.intersection(qualifiers).isSubset(of: request) else { return false }
        // State changes and purchase buttons need a precise match.
        // A goal can mention a purchase just to decline it or view a policy.
        let state: Set<String> = ["enable", "disable"]
        let paid: Set<String> = ["upgrade", "subscribe", "purchase", "buy"]
        if !request.isDisjoint(with: state) || !control.isDisjoint(with: state) ||
            !control.isDisjoint(with: paid) {
            guard request == control, control.count > 1 else { return false }
        }
        if control.count == 1, !control.isDisjoint(with: ["recent", "latest", "current", "auto"]) {
            return control == request
        }
        // A button cannot focus a text field or enter the requested query.
        if control == ["search"] || control == ["search", "field"] {
            return control == ["search"] && [
                "search", "start a search", "start a file search", "open search",
                "click search", "click the search button", "press search", "press the search button"
            ].contains(phrase.lowercased().trimmingCharacters(in: .punctuationCharacters))
        }
        if control == ["try", "connect"] {
            return request.contains("connect") && !request.isDisjoint(with: ["try", "attempt"])
        }
        for (first, second) in Self.opposites {
            if (request.contains(first) && control.contains(second)) ||
                (request.contains(second) && control.contains(first)) { return false }
        }
        if !request.isDisjoint(with: ["cancel", "dismiss", "decline", "close"]) {
            return !control.isDisjoint(with: ["cancel", "dismiss", "decline", "close", "skip", "no"])
        }
        if !request.isDisjoint(with: paid), control.count == 1 {
            return control == ["shop"] && request.contains("shop")
        }
        if request.contains("zoom") {
            guard control.contains("zoom") else { return false }
            if request.contains("out") { return control.contains("out") || label.hasSuffix("-") || label.hasSuffix("−") }
            if request.contains("in") { return control.contains("in") || label.hasSuffix("+") }
        }
        if control == ["redo"] {
            return request.contains("redo") || (request.isSuperset(of: ["bring", "back"]) &&
                !request.isDisjoint(with: ["edit", "change", "action", "move"]))
        }
        if control == ["settings"] || control == ["preferences"] {
            return !request.isDisjoint(with: ["settings", "preferences", "theme", "appearance", "dark", "light"])
        }
        if control == ["i", "agree"] { return request.contains("accept") || request.contains("agree") }
        if !control.isDisjoint(with: ["sign", "log"]) && !control.isDisjoint(with: ["in", "out", "up"]) {
            return !request.isDisjoint(with: ["sign", "log"]) &&
                control.subtracting(["sign", "log"]).isSubset(of: request) &&
                control.intersection(["in", "out", "up"]) == request.intersection(["in", "out", "up"])
        }
        let shared = control.intersection(request).subtracting(["in", "on", "out"])
        if control.count == 1, shared.count == 1 {
            if control == ["extract"], request.count > 1 { return false }
            if request.contains("options") || request.contains("settings") { return false }
            // A generic "Add" cannot displace a more specific "Add Folder" that fits the request.
            return !alternatives.contains { text in
                let other = Self.terms(text)
                return other.isStrictSuperset(of: control) && other.isSubset(of: request)
            }
        }
        return shared.count >= 2
    }
}
