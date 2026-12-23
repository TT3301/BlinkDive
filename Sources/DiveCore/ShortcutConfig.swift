import Foundation

public struct ShortcutModifiers: OptionSet, Codable, Equatable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let control = ShortcutModifiers(rawValue: 1 << 0)
    public static let option = ShortcutModifiers(rawValue: 1 << 1)
    public static let shift = ShortcutModifiers(rawValue: 1 << 2)
    public static let command = ShortcutModifiers(rawValue: 1 << 3)
}

public struct ShortcutBinding: Codable, Equatable, Sendable {
    public var modifiers: ShortcutModifiers
    public var key: String
    public var source: String

    public static let blinkDiveDefault = ShortcutBinding(modifiers: [.control, .option], key: "Space", source: "default")
    public static let skydiveDefault = ShortcutBinding(modifiers: [.control], key: "Space", source: "skydive")

    public init(modifiers: ShortcutModifiers, key: String, source: String = "custom") {
        self.modifiers = modifiers
        self.key = Self.normalizeKey(key) ?? key
        self.source = source
    }

    public var isValid: Bool {
        guard !modifiers.isEmpty, let norm = Self.normalizeKey(key), let _ = Self.carbonKeyCode(for: norm) else {
            return false
        }
        // Reject bare Escape and dangerous macOS system chords.
        if norm == "Escape" { return false }
        if modifiers == [.command], norm == "Q" || norm == "W" || norm == "H" || norm == "M" { return false }
        return true
    }

    public var displaySymbols: String {
        var out = ""
        if modifiers.contains(.control) { out += "⌃" }
        if modifiers.contains(.option) { out += "⌥" }
        if modifiers.contains(.shift) { out += "⇧" }
        if modifiers.contains(.command) { out += "⌘" }
        let label = Self.normalizeKey(key) ?? key
        if !out.isEmpty { out += " " }
        out += label
        return out
    }

    public var serialized: String {
        var parts = [String]()
        if modifiers.contains(.control) { parts.append("Ctrl") }
        if modifiers.contains(.option) { parts.append("Option") }
        if modifiers.contains(.shift) { parts.append("Shift") }
        if modifiers.contains(.command) { parts.append("Command") }
        parts.append(Self.normalizeKey(key) ?? key)
        return parts.joined(separator: "+")
    }

    public var keyCode: UInt16? {
        guard let norm = Self.normalizeKey(key) else { return nil }
        return Self.carbonKeyCode(for: norm)
    }

    public static func normalizeKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case " ", "space", "spacebar": return "Space"
        case "return", "enter": return "Return"
        case "tab": return "Tab"
        case "esc", "escape": return "Escape"
        case "/", "slash": return "/"
        case "\\", "backslash": return "\\"
        case "`", "backquote", "grave": return "`"
        case ",", "comma": return ","
        case ".", "period": return "."
        case ";", "semicolon": return ";"
        default:
            if trimmed.count == 1, let scalar = trimmed.unicodeScalars.first, scalar.isASCII,
               CharacterSet.alphanumerics.contains(scalar) {
                return trimmed.uppercased()
            }
            if trimmed.lowercased().hasPrefix("f"),
               let n = Int(trimmed.dropFirst()), (1...12).contains(n) {
                return "F\(n)"
            }
            if trimmed.lowercased().hasPrefix("key"), trimmed.count == 4 {
                return String(trimmed.last!).uppercased()
            }
            return nil
        }
    }

    public static func keyName(forKeyCode code: UInt16) -> String? {
        keyCodeToName[code]
    }

    public static func carbonKeyCode(for key: String) -> UInt16? {
        nameToKeyCode[key.lowercased()]
    }

    public static func parse(_ spec: String, source: String = "custom") -> ShortcutBinding? {
        let cleaned = spec.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "⌃", with: "Ctrl+")
            .replacingOccurrences(of: "⌥", with: "Option+")
            .replacingOccurrences(of: "⇧", with: "Shift+")
            .replacingOccurrences(of: "⌘", with: "Command+")
            .replacingOccurrences(of: "CommandOrControl", with: "Command")
            .replacingOccurrences(of: "CmdOrCtrl", with: "Command")
        let tokens = cleaned.split(whereSeparator: { $0 == "+" || $0 == "-" || $0 == " " }).map(String.init)
        guard tokens.count >= 2 else { return nil }

        var mods: ShortcutModifiers = []
        var parsedKey: String?
        for token in tokens {
            switch token.lowercased() {
            case "ctrl", "control", "ctl": mods.insert(.control)
            case "alt", "option", "opt": mods.insert(.option)
            case "shift": mods.insert(.shift)
            case "cmd", "command", "meta", "super": mods.insert(.command)
            default:
                guard parsedKey == nil, let norm = normalizeKey(token) else { return nil }
                parsedKey = norm
            }
        }
        guard !mods.isEmpty, let parsedKey else { return nil }
        let binding = ShortcutBinding(modifiers: mods, key: parsedKey, source: source)
        return binding.isValid ? binding : nil
    }

    private static let keyCodePairs: [(UInt16, String)] = [
        (49, "Space"), (36, "Return"), (48, "Tab"), (53, "Escape"),
        (44, "/"), (42, "\\"), (50, "`"), (43, ","), (47, "."), (41, ";"),
        (0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"),
        (4, "H"), (34, "I"), (38, "J"), (40, "K"), (37, "L"), (46, "M"), (45, "N"),
        (31, "O"), (35, "P"), (12, "Q"), (15, "R"), (1, "S"), (17, "T"), (32, "U"),
        (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z"),
        (29, "0"), (18, "1"), (19, "2"), (20, "3"), (21, "4"),
        (23, "5"), (22, "6"), (26, "7"), (28, "8"), (25, "9"),
        (122, "F1"), (120, "F2"), (99, "F3"), (118, "F4"), (96, "F5"), (97, "F6"),
        (98, "F7"), (100, "F8"), (101, "F9"), (109, "F10"), (103, "F11"), (111, "F12")
    ]

    private static let keyCodeToName: [UInt16: String] = Dictionary(uniqueKeysWithValues: keyCodePairs)
    private static let nameToKeyCode: [String: UInt16] = Dictionary(uniqueKeysWithValues: keyCodePairs.map { ($1.lowercased(), $0) })
}

public struct ChatGPTShortcutImportResult: Equatable, Sendable {
    public let found: Bool
    public let binding: ShortcutBinding?
    public let sourcePath: String?

    public init(found: Bool, binding: ShortcutBinding?, sourcePath: String?) {
        self.found = found
        self.binding = binding
        self.sourcePath = sourcePath
    }
}

/// Opt-in, read-only importer for ChatGPT / Codex shortcuts.
/// Call ONLY after the user explicitly consents or clicks Import.
public enum ChatGPTShortcutImporter {
    private static let preferredKeys = [
        "openSkydive",
        "skydiveShortcut",
        "skydive_shortcut",
        "skydiveHotkey",
        "skydive_hotkey",
        "companionWindowShortcut",
        "companionWindowHotkey",
        "companion_window_hotkey",
        "globalShortcut",
        "global_shortcut",
        "KeyboardShortcut",
        "shortcut",
        "hotkey"
    ]

    public static func candidatePaths(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            home.appendingPathComponent("Library/Preferences/com.openai.chat.plist"),
            home.appendingPathComponent("Library/Preferences/com.openai.chatgpt.plist"),
            home.appendingPathComponent("Library/Preferences/com.openai.codex.plist"),
            home.appendingPathComponent("Library/Application Support/OpenAI/ChatGPT/settings.json"),
            home.appendingPathComponent("Library/Application Support/ChatGPT/settings.json"),
            home.appendingPathComponent(".codex/config.toml")
        ]
    }

    public static func importIfPermitted(
        overridePaths: [URL]? = nil
    ) -> ChatGPTShortcutImportResult {
        for url in overridePaths ?? candidatePaths() {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber,
                  size.intValue > 0, size.intValue <= 256 * 1024,
                  let data = try? Data(contentsOf: url) else {
                continue
            }
            if url.pathExtension.lowercased() == "plist",
               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
               let dict = plist as? [String: Any],
               let found = searchDictionary(dict, depth: 0) {
                return ChatGPTShortcutImportResult(found: true, binding: found, sourcePath: url.path)
            }
            if url.pathExtension.lowercased() == "json",
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let found = searchDictionary(obj, depth: 0) {
                return ChatGPTShortcutImportResult(found: true, binding: found, sourcePath: url.path)
            }
            if url.pathExtension.lowercased() == "toml",
               let text = String(data: data, encoding: .utf8),
               let found = extractFromTOML(text) {
                return ChatGPTShortcutImportResult(found: true, binding: found, sourcePath: url.path)
            }
        }
        return ChatGPTShortcutImportResult(found: false, binding: nil, sourcePath: nil)
    }

    public static func extractFromTOML(_ toml: String) -> ShortcutBinding? {
        var inSection = false
        for raw in toml.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                let section = line.dropFirst().dropLast().lowercased()
                inSection = section.contains("skydive") || section.contains("keybinding") || section.contains("shortcut") || section.contains("companion")
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = line[line.index(after: eq)...]
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
            let keyMatches = ["open_skydive", "skydive_shortcut", "skydive_hotkey", "companion_window_hotkey", "toggle_shortcut", "hotkey", "shortcut"].contains(key)
                || (inSection && ["toggle", "open", "summon", "activate"].contains(key))
            if keyMatches, let parsed = ShortcutBinding.parse(val, source: "chatgpt") {
                return parsed
            }
        }
        return nil
    }

    private static func searchDictionary(_ dict: [String: Any], depth: Int) -> ShortcutBinding? {
        guard depth <= 5 else { return nil }
        for wanted in preferredKeys {
            for (k, v) in dict where k.caseInsensitiveCompare(wanted) == .orderedSame {
                if let str = v as? String, let parsed = ShortcutBinding.parse(str, source: "chatgpt") {
                    return parsed
                }
                if let nested = v as? [String: Any], let structured = extractStructured(nested) {
                    return structured
                }
            }
        }
        for (k, v) in dict {
            guard let nested = v as? [String: Any] else { continue }
            let lower = k.lowercased()
            if lower.contains("skydive") || lower.contains("shortcut") || lower.contains("hotkey")
                || lower.contains("keybinding") || lower.contains("companion")
                || ["app", "settings", "preferences", "integrations"].contains(lower) {
                if let found = searchDictionary(nested, depth: depth + 1) {
                    return found
                }
            }
        }
        return nil
    }

    private static func extractStructured(_ obj: [String: Any]) -> ShortcutBinding? {
        var mods: ShortcutModifiers = []
        var keyName: String?
        if let strKey = obj["key"] as? String {
            keyName = strKey
        } else if let code = (obj["keyCode"] as? NSNumber)?.uint16Value ?? (obj["carbonKeyCode"] as? NSNumber)?.uint16Value {
            keyName = ShortcutBinding.keyName(forKeyCode: code)
        }
        if let list = obj["modifiers"] as? [String] {
            for item in list {
                switch item.lowercased() {
                case "ctrl", "control": mods.insert(.control)
                case "alt", "option": mods.insert(.option)
                case "shift": mods.insert(.shift)
                case "cmd", "command", "meta", "super": mods.insert(.command)
                default: break
                }
            }
        } else {
            if (obj["ctrl"] as? Bool) == true || (obj["control"] as? Bool) == true { mods.insert(.control) }
            if (obj["alt"] as? Bool) == true || (obj["option"] as? Bool) == true { mods.insert(.option) }
            if (obj["shift"] as? Bool) == true { mods.insert(.shift) }
            if (obj["cmd"] as? Bool) == true || (obj["command"] as? Bool) == true { mods.insert(.command) }
        }
        guard !mods.isEmpty, let keyName, let norm = ShortcutBinding.normalizeKey(keyName) else { return nil }
        let binding = ShortcutBinding(modifiers: mods, key: norm, source: "chatgpt")
        return binding.isValid ? binding : nil
    }
}
