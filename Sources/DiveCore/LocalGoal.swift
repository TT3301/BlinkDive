import Foundation

/// Match a bounded English phrase to one enabled accessibility control.
/// Never guess between alternatives, including static text with the same name.
public enum LocalGoal {
    public enum Decision: Equatable {
        case found(Label), ambiguous, missing, alreadySet, unknownState
    }

    public static func resolve(_ goal: String, in labels: [Label]) -> LabelIndex.Match {
        switch evaluate(goal, in: labels) {
        case .found(let label): return .found(label)
        case .ambiguous: return .ambiguous
        case .missing, .alreadySet, .unknownState: return .missing
        }
    }

    public static func evaluate(_ goal: String, in labels: [Label]) -> Decision {
        let text = Intent.requestText(goal)
        return evaluate(request: Intent.correctedTarget(text) ?? text, intent: Intent.parse(goal), in: labels)
    }

    static func evaluate(request text: String, intent: Intent, in labels: [Label]) -> Decision {
        let decision = resolveRequest(text, intent: intent, in: labels)
        guard case .found(let label) = decision else { return decision }
        if label.hasCompetingControl(in: labels) { return .ambiguous }
        // Navigation can name a purchase page or a file preference. Require
        // an explicit click for an action button or an unrelated toggle.
        let verb = text.prefix { !$0.isWhitespace }.lowercased()
        if ["open", "view", "show", "go", "return", "navigate", "visit", "bring", "take", "switch"].contains(verb) {
            if label.actionRole == "AXCheckBox", case .click(let query) = intent,
               query.lowercased().trimmingCharacters(in: .punctuationCharacters).hasSuffix(" file") {
                return .ambiguous
            }
            if label.actionRole == "AXButton", ["buy", "purchase", "subscribe", "upgrade"].contains(key(label.text)) {
                return .ambiguous
            }
        }
        return decision
    }

    private static func resolveRequest(_ text: String, intent: Intent, in labels: [Label]) -> Decision {
        let punctuation = CharacterSet(charactersIn: ".!?,")
        let phrase = text.trimmingCharacters(in: punctuation)
        let words = phrase.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let verb = words.first, words.count > 1 else { return .missing }
        var forms = [text]
        let request = words.joined(separator: " ")
        if case .click(let query) = intent {
            let object = query.lowercased().trimmingCharacters(in: punctuation)
            let name = object.hasPrefix("the ") ? String(object.dropFirst(4)) : object
            if name == "search button" {
                return searchControl(field: false, in: labels)
            }
            if ["search box", "search field", "search bar"].contains(name) {
                let field = searchControl(field: true, in: labels)
                // "Open the search bar" can also reveal it via a Search tab.
                if verb != "open" || name != "search bar" || field != .missing { return field }
            }
        }
        if verb == "focus" || verb == "activate" {
            let name = words.dropFirst(words[1] == "the" ? 2 : 1).joined(separator: " ")
            if ["search", "search box", "search field", "search bar", "search input"].contains(name) {
                return searchControl(field: true, in: labels)
            }
        }
        var desired: (name: String, on: Bool)?
        switch intent {
        case .click(let query):
            var name = query.trimmingCharacters(in: punctuation).lowercased().split(whereSeparator: { $0.isWhitespace })
            let indefinite = name.first == "a" || name.first == "an"
            if let first = name.first, ["a", "an", "the"].contains(first) { name.removeFirst() }
            if let position = Position.extract(from: &name) {
                if name.count > 1 && name.last == "button" { name.removeLast() }
                return position.select(name.joined(separator: " "), in: labels)
            }
            let object = name.joined(separator: " ")
            forms = [query, "\(verb) \(object)"]
            if !indefinite { forms.append(object) }
            let previousScreen = words.starts(with: ["go", "back", "to"]) &&
                ["previous menu", "previous screen", "previous page"].contains(object)
            let previousFolder = verb == "go" && ["previous folder", "previous folder location"].contains(object) &&
                labels.contains { $0.actionRole == "AXPopUpButton" && key($0.text) == "where:" } &&
                labels.contains { $0.actionRole == "AXButton" && key($0.text) == "cancel" }
            if previousScreen || previousFolder,
               labels.contains(where: { $0.actionRole == "AXButton" && key($0.text) == "back" }) {
                // A generic navigation request cannot distinguish Back from Return.
                if labels.contains(where: { $0.actionRole != nil && key($0.text) == "return" }) {
                    return .ambiguous
                }
                forms.append("Back")
            }
            if verb == "open", object == "file" { forms.append("Open File(s)") }
            if verb == "open", name.count > 1, name.last == "file" {
                forms.append("open " + name.dropLast().joined(separator: " "))
            }
            if verb == "view", object.hasPrefix("details about ") || object.hasPrefix("details for ") {
                let subject = name.dropFirst(2)
                if subject.count > 1 { forms.append(subject.joined(separator: " ")) }
            }
            if ["select", "choose"].contains(verb), object.hasPrefix("option to ") {
                forms.append(name.dropFirst(2).joined(separator: " "))
            }
            let nouns = ["view", "section", "page", "tab", "panel", "button",
                         "option", "tool", "menu", "icon", "screen", "bar", "folder", "workspace",
                         "library", "category", "details"]
            if name.count > 1, let last = name.last,
               nouns.contains(String(last)) || (verb == "switch" && last == "mode") {
                forms.append(name.dropLast().joined(separator: " "))
            }
            if ["preferences", "settings", "app preferences", "app settings",
                "application preferences", "application settings"].contains(object) {
                forms += ["Settings", "Preferences"]
            }
        case .point where verb == "allow":
            // An "Allow …" preference describes the desired checked state.
            // A permission prompt with an unrelated Allow button is insufficient.
            desired = (phrase, true)
        case .point where ["turn", "switch", "enable", "disable"].contains(verb):
            guard let setting = setting(words) else { return .missing }
            desired = setting
            forms += [setting.name, (setting.on ? "Enable " : "Disable ") + setting.name]
        case .point where phraseAliases[request] != nil:
            break
        case .point where ["add", "create", "start", "join", "upload"].contains(verb):
            var object = words.dropFirst()
            if object.first == "a" || object.first == "an" { object = object.dropFirst() }
            if object.first == "new" {
                if verb == "create" || verb == "start" { forms.append(object.joined(separator: " ")) }
                object = object.dropFirst()
            }
            if !object.isEmpty { forms.append(([verb] + object).joined(separator: " ")) }
        case .point where ["undo", "redo"].contains(verb):
            let last = words.dropFirst(words[1] == "the" ? 2 : 1).joined(separator: " ")
            if ["last action", "last move"].contains(last) ||
                (verb == "redo" && ["last undone action", "last undone move"].contains(last)) {
                forms.append(verb)
            }
        case .point where verb == "confirm":
            let selection = words.dropFirst(words[1] == "the" ? 2 : 1).joined(separator: " ")
            guard ["selected folder", "selected directory", "selected folder to save the file",
                   "selected destination folder", "selected output folder"].contains(selection),
                  isFolderPicker(labels) else { return .missing }
            forms.append("Choose")
        case .point where ["save", "cancel", "close", "dismiss"].contains(verb):
            let object = words.dropFirst(words[1] == "the" ? 2 : 1)
            if verb == "dismiss", ["error", "error message", "error dialog"].contains(object.joined(separator: " ")),
               labels.contains(where: isErrorMessage) {
                forms += ["OK", "Dismiss", "Close"]
            }
            if matchesDialog(verb, object: object, labels: labels) {
                forms.append(verb)
            }
        case .point where verb == "show" && words[1] != "me":
            let bare = words.dropFirst(words[1] == "the" ? 2 : 1)
            forms.append(bare.joined(separator: " "))
            if isAppInformation(bare) { forms.append("About") }
            if bare.count > 1, let last = bare.last, ["tab", "panel", "page", "section", "view"].contains(last) {
                forms.append(bare.dropLast().joined(separator: " "))
            }
        case .point where ["toggle", "edit", "export", "import", "hide", "copy",
                           "restore", "clear", "change", "expand", "collapse", "download", "manage",
                           "connect", "share", "play", "skip", "set", "sort", "search", "zoom",
                           "calibrate", "reset", "reload", "send", "preview", "insert", "browse",
                           "remove", "apply", "sign", "log", "write", "rate", "check",
                           "scan", "convert", "upgrade", "register", "activate", "subscribe",
                           "continue", "proceed", "begin"].contains(verb):
            if words.count > 2 && ["the", "a", "an"].contains(words[1]) {
                forms.append(([verb] + words.dropFirst(2)).joined(separator: " "))
            }
        default:
            return .missing
        }

        forms += phraseAliases[request] ?? []
        if ["sign", "log"].contains(verb), matchesLogin(words, in: labels) {
            forms += ["Sign In", "Log In"]
        }
        if verb == "open", case .click(let query) = intent,
           ["the selected file", "the selected folder", "the selected document",
            "the selected file or folder", "the selected folder or file"].contains(query.lowercased().trimmingCharacters(in: punctuation)),
           labels.contains(where: { key($0.text) == "where:" }),
           labels.contains(where: { $0.actionRole == "AXButton" && key($0.text) == "cancel" }) {
            forms.append("Open")
        }

        // Settings panes often expose only the pane name as a tab or radio
        // button. Keep literal matches in contention to detect ambiguity.
        let panes = settingsPanes(words, in: labels)
        let keys = Set(forms.map(key)).subtracting([""])
        let matches = labels.filter { label in
            let name = key(label.text)
            return keys.contains(name) ||
                (panes.contains(name) && (label.actionRole == "AXTab" || label.actionRole == "AXRadioButton"))
        }
        guard matches.count <= 1 else { return .ambiguous }
        guard let match = matches.first else { return .missing }
        // When Settings is already selected, the requested pane is the
        // only remaining destination. Recheck both states at confirmation.
        if !words.contains("tab"), panes.contains(key(match.text)), labels.contains(where: {
            guard $0.actionRole == "AXTab" || $0.actionRole == "AXRadioButton" else { return false }
            let name = key($0.text)
            guard name == "preferences" || name.range(of: #"^set{2,}ings$"#, options: .regularExpression) != nil
            else { return false }
            return $0.isChecked != true || match.isChecked != false ||
                abs($0.rect.midY - match.rect.midY) >= min($0.rect.height, match.rect.height) / 2
        }) { return .ambiguous }
        if verb == "open", match.isStaticText, case .click(let query) = intent,
           key(query) == key(match.text) {
            return openButton(below: match, in: labels)
        }
        guard match.actionRole != nil else { return .missing }
        if let desired {
            if match.actionRole == "AXCheckBox" {
                // A checked "Disable X" box expresses the inverse of "X".
                guard key(match.text) == key(desired.name) else { return .unknownState }
                guard let checked = match.isChecked else { return .unknownState }
                if checked == desired.on { return .alreadySet }
            } else if verb == "allow" || key(desired.name) == key(match.text) {
                return .missing
            }
        }
        return .found(match)
    }

    private static func isFolderPicker(_ labels: [Label]) -> Bool {
        let buttons = Set(labels.filter { $0.actionRole == "AXButton" }.map { key($0.text) })
        return buttons.isSuperset(of: ["choose", "cancel", "newfolder"]) &&
            buttons.isDisjoint(with: ["open", "save"]) &&
            labels.contains { $0.actionRole == "AXPopUpButton" && key($0.text) == "where:" }
    }

    private static func matchesLogin(_ words: [String], in labels: [Label]) -> Bool {
        guard words.count >= 4, words[1] == "in", words[2] == "to" else { return false }
        var name = words.dropFirst(3)
        let account = name.last == "account"
        if account {
            if ["my", "your", "the"].contains(words[3]) { name = name.dropFirst() }
            name = name.dropLast()
        }
        let service = key(name.joined(separator: " "))
        guard !service.isEmpty, labels.contains(where: {
            $0.actionRole == "AXButton" && ["login", "signin"].contains(key($0.text))
        }) else { return false }
        let titles = Set(labels.filter(\.isStaticText).map { key($0.text) })
        if !account { return titles.contains(service) }
        return titles.contains(service + "login") && !titles.isDisjoint(with: ["username", "email"])
    }

    private static func isAppInformation(_ words: ArraySlice<String>) -> Bool {
        var phrase = words
        if phrase.starts(with: ["information", "about"]) || phrase.starts(with: ["info", "about"]) {
            phrase = phrase.dropFirst(2)
            if phrase.first == "the" || phrase.first == "this" { phrase = phrase.dropFirst() }
        } else if phrase.last == "information" || phrase.last == "info" {
            phrase = phrase.dropLast()
        } else { return false }
        return phrase.count == 1 && (phrase.first == "app" || phrase.first == "application")
    }

    private static func searchControl(field: Bool, in labels: [Label]) -> Decision {
        let names = field ? ["search", "searchbox", "searchfield", "searchbar"] : ["search", "searchbutton"]
        let accessible = labels.filter {
            $0.actionRole == (field ? "AXTextField" : "AXButton") && names.contains(key($0.text))
        }
        // Chrome and Safari often expose no page AX nodes. A unique OCR
        // "Search" label is enough to stage typeIn; Desktop then verifies
        // that the click focused an editable control.
        let matches = accessible.isEmpty && field
            ? labels.filter { $0.actionRole == nil && names.contains(key($0.text)) }
            : accessible
        guard matches.count <= 1 else { return .ambiguous }
        guard let match = matches.first else { return .missing }
        if field && match.isFocused == true { return .alreadySet }
        return .found(match)
    }

    private static func settingsPanes(_ words: [String], in labels: [Label]) -> Set<String> {
        let words = words.last == "tab" ? words.dropLast() : words[...]
        guard ["open", "show", "view", "select"].contains(words[0]),
              words.last == "settings" || words.last == "preferences" else { return [] }
        let subject = words.dropFirst(words[1] == "the" ? 2 : 1).dropLast()
        let title = subject.prefix { $0 != "tab" }
        guard !title.isEmpty else { return [] }
        let suffix = subject.dropFirst(title.count)
        if !suffix.isEmpty {
            guard suffix.starts(with: ["tab", "for"]) else { return [] }
            let app = suffix.dropFirst(2).joined(separator: " ")
            guard !app.isEmpty, app == "app" || labels.contains(where: {
                $0.actionRole == nil && $0.text.localizedCaseInsensitiveContains(app)
            }) else { return [] }
        }
        var names = [key(title.joined(separator: " "))]
        // A format pane can omit "file" (e.g. "Image Formats").
        if title.count > 2, title.dropLast().last == "file", let last = title.last,
           last == "format" || last == "formats" {
            names.append(key(title.dropLast(2).joined(separator: " ") + " " + last))
        }
        return Set(names + names.filter { !$0.hasSuffix("s") }.map { $0 + "s" })
    }

    /// A grid of cards must repeat the title/button layout in a neighboring column.
    private static func openButton(below title: Label, in labels: [Label]) -> Decision {
        let buttons = labels.filter { key($0.text) == "open" }
        guard buttons.count >= 2 else { return .missing }
        let heading = title.rect
        let aligned = buttons.filter { button in
            let rect = button.rect
            let gap = rect.minY - heading.maxY
            return rect.height > 0 && gap >= 0 && gap <= 4 * rect.height &&
                abs(rect.midX - heading.midX) <= rect.width / 4
        }
        guard aligned.count == 1, let selected = aligned.first else { return .ambiguous }
        guard selected.actionRole == "AXButton" else { return .missing }
        let rect = selected.rect
        let peers = buttons.filter {
            $0.actionRole == "AXButton" && abs($0.rect.midY - rect.midY) < rect.height / 4 &&
                !$0.rect.intersects(rect)
        }
        guard !peers.isEmpty else { return .missing }
        for peer in peers {
            guard !heading.contains(CGPoint(x: peer.rect.midX, y: heading.midY)) else { return .ambiguous }
            let titles = labels.filter {
                $0.isStaticText && !$0.rect.intersects(heading) &&
                    abs($0.rect.midY - heading.midY) < heading.height / 4 &&
                    abs($0.rect.midX - peer.rect.midX) <= peer.rect.width / 4
            }
            guard titles.count == 1 else { return .missing }
        }
        return .found(selected)
    }

    private enum Position: String {
        case leftmost, rightmost, topmost, bottommost

        static func extract(from words: inout [Substring]) -> Position? {
            if let first = words.first, let position = Position(rawValue: String(first)) {
                words.removeFirst()
                return position
            }
            let suffix = words.suffix(3).joined(separator: " ")
            let directions: [String: Position] = ["on the left": .leftmost, "on the right": .rightmost,
                                                 "at the top": .topmost, "at the bottom": .bottommost]
            guard let position = directions[suffix] else { return nil }
            words.removeLast(3)
            return position
        }

        func select(_ name: String, in labels: [Label]) -> Decision {
            let target = key(name)
            guard !target.isEmpty else { return .missing }
            let candidates = labels.filter { key($0.text) == target }
            guard !candidates.isEmpty else { return .missing }
            guard candidates.count >= 2 else { return .ambiguous }
            // A usable extreme must be completely separated on the requested axis.
            let winners = candidates.filter { candidate in
                candidates.allSatisfy { other in
                    if candidate == other { return true }
                    switch self {
                    case .leftmost: return candidate.rect.maxX <= other.rect.minX
                    case .rightmost: return candidate.rect.minX >= other.rect.maxX
                    case .topmost: return candidate.rect.maxY <= other.rect.minY
                    case .bottommost: return candidate.rect.minY >= other.rect.maxY
                    }
                }
            }
            guard winners.count == 1, let winner = winners.first else { return .ambiguous }
            guard winner.actionRole != nil else { return .missing }
            return .found(winner)
        }
    }

    private static func isErrorMessage(_ label: Label) -> Bool {
        let pattern = #"(?i)^(?:error\b[!:.]?($|\s*[:!])|(?:an? |the )(?:\w+ )?error (?:occurred|was\b))"#
        return label.actionRole == nil && label.text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func setting(_ words: [String]) -> (name: String, on: Bool)? {
        let on: Bool
        var object = words.dropFirst()
        switch words[0] {
        case "enable", "disable":
            on = words[0] == "enable"
        case "turn", "switch":
            if words[1] == "on" || words[1] == "off" {
                on = words[1] == "on"
                object = object.dropFirst()
            } else if words.last == "on" || words.last == "off" {
                on = words.last == "on"
                object = object.dropLast()
            } else { return nil }
        default: return nil
        }
        if object.first == "the" { object = object.dropFirst() }
        guard !object.isEmpty else { return nil }
        return (object.joined(separator: " "), on)
    }

    private static let phraseAliases: [String: [String]] = [
        "go back": ["Back"], "go forward": ["Forward"],
        "start using the app": ["Get Started"], "begin setup": ["Get Started", "Start Setup"],
        "begin the setup process": ["Get Started", "Start Setup"],
        "continue for free without subscribing": ["Continue for Free"],
        "continue without subscribing": ["Continue for Free", "Continue without a Subscription"],
        "go to the next step": ["Next", "Continue"], "go to the previous step": ["Previous", "Back"],
        "continue to the next step": ["Continue", "Next"], "continue to the next screen": ["Continue", "Next"],
        "open help resources": ["Help"], "open help or support information": ["Help", "Support"],
        "collapse the navigation panel": ["Hide Sidebar"], "expand the navigation panel": ["Show Sidebar"],
        "collapse the sidebar": ["Hide Sidebar"],
        "expand the sidebar": ["Show Sidebar"],
        "hide the navigation panel": ["Hide Sidebar"],
        "show the navigation panel": ["Show Sidebar"],
        "keep my changes": ["Save", "Save Changes"],
        "keep the changes i made": ["Save", "Save Changes"],
        "save my changes": ["Save", "Save Changes"],
        "get help": ["Help"], "log in": ["Sign In"], "sign in": ["Log In"],
        "log out": ["Sign Out"], "sign out": ["Log Out"]
    ]

    /// A unique button alone cannot identify a named dialog.
    private static func matchesDialog(_ verb: String, object: ArraySlice<String>, labels: [Label]) -> Bool {
        guard labels.contains(where: { $0.actionRole == "AXButton" && key($0.text) == verb }) else { return false }
        let subject = object.first == "current" ? object.dropFirst() : object
        let phrase = subject.joined(separator: " ")
        switch verb {
        case "save":
            return ["file", "document", "changes"].contains(phrase)
        case "close":
            guard subject.last == "window" || subject.last == "dialog" else { return false }
            if subject.count == 1 { return subject.last == "dialog" }
            let title = key(subject.dropLast().joined(separator: " "))
            return !title.isEmpty && labels.contains { $0.actionRole == nil && key($0.text) == title }
        case "cancel":
            let visible = Set(labels.map { key($0.text) })
            switch phrase {
            case "operation", "dialog":
                return true
            case "saving the file", "saving the document":
                return visible.contains("saveas:") && visible.contains("save")
            case "file selection", "file selection dialog", "selecting a file",
                 "folder selection", "folder selection dialog", "selecting a folder":
                return visible.contains("where:") && visible.contains("open")
            case "file import":
                return visible.contains("where:") && visible.contains("import")
            default:
                // A named operation needs its corresponding dialog title.
                let verbs = ["fixing": "fix", "exporting": "export", "importing": "import",
                             "printing": "print", "installing": "install", "downloading": "download"]
                guard subject.count >= 2, let action = verbs[subject.first ?? ""] else { return false }
                let title = key(([action] + subject.dropFirst()).joined(separator: " "))
                return labels.contains { $0.isStaticText && key($0.text) == title }
            }
        default:
            return false
        }
    }

    private static func key(_ text: String) -> String {
        let title = text.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
        return normalize(title.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "’", with: "'"))
    }
}
