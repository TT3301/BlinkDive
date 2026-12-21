import Foundation

public enum AppearanceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

public enum LiveVoice: String, CaseIterable, Codable, Sendable, Identifiable {
    case blinkdive
    case gemini

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .blinkdive: return "BlinkDive Live"
        case .gemini: return "Gemini Live"
        }
    }
}

public enum MenuBarIconStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case bird
    case monochrome
    case scope

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bird: return "Bird"
        case .monochrome: return "Monochrome"
        case .scope: return "Scope"
        }
    }

    public var symbolName: String {
        switch self {
        case .bird: return "bird"
        case .monochrome: return "bird.fill"
        case .scope: return "scope"
        }
    }
}

public struct AppPreferencesStore {
    public static let appearanceKey = "AppearanceMode"
    public static let menuBarIconKey = "MenuBarIconStyle"
    public static let runDirectCommandsKey = "RunDirectCommands"
    public static let muteRepliesKey = "MuteSpokenReplies"
    public static let liveVoiceKey = "LiveVoice"
    public static let geminiScreenVideoKey = "GeminiScreenVideo"
    public static let guideModeKey = "GuideMode"
    public static let sawFirstRunHintKey = "SawFirstRunHint"
    public static let sawStartSetupKey = "SawStartSetup"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var appearance: AppearanceMode {
        get {
            guard let raw = defaults.string(forKey: Self.appearanceKey),
                  let mode = AppearanceMode(rawValue: raw) else {
                return .system
            }
            return mode
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.appearanceKey)
        }
    }

    public var menuBarIcon: MenuBarIconStyle {
        get {
            guard let raw = defaults.string(forKey: Self.menuBarIconKey),
                  let style = MenuBarIconStyle(rawValue: raw) else {
                return .bird
            }
            return style
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.menuBarIconKey)
        }
    }

    public var confirmBeforeRunning: Bool {
        get { !(defaults.object(forKey: Self.runDirectCommandsKey) as? Bool ?? false) }
        nonmutating set { defaults.set(!newValue, forKey: Self.runDirectCommandsKey) }
    }

    /// Sending or deleting still waits for an explicit confirmation.
    public static func holdsForReview(_ text: String) -> Bool {
        let key = normalize(text)
        if key.isEmpty { return false }
        if ["delete", "send", "pay", "purchase", "erase", "shred"].contains(key) { return true }
        return key.hasPrefix("delete") || key.hasPrefix("erase")
    }

    public func canRunDirectly(_ intent: Intent, complete: Bool, resolvedLocally: Bool) -> Bool {
        guard !guideMode, complete, resolvedLocally, !confirmBeforeRunning, !Self.holdsForReview(intent) else { return false }
        switch intent {
        case .point, .click, .type, .scroll, .repeatScroll, .follow, .sequence, .pressInOrder, .openApplication: return true
        case .browserCommand(let command): return command != .reload
        case .typeIn(_, _, let submit): return !submit
        case .key(let key): return [.escape, .up, .down, .left, .right].contains(key)
        default: return false
        }
    }

    private static func holdsForReview(_ intent: Intent) -> Bool {
        switch intent {
        case .click(let name), .point(let name):
            return holdsForReview(name)
        case .pressInOrder(let list):
            return list.split(separator: ",").contains { holdsForReview(String($0)) }
        case .sequence(let command):
            return (try? Workflow.parse(command))?.clicks.contains(where: holdsForReview) == true
        default:
            return false
        }
    }

    public var repliesEnabled: Bool {
        get { !defaults.bool(forKey: Self.muteRepliesKey) }
        nonmutating set { defaults.set(!newValue, forKey: Self.muteRepliesKey) }
    }

    public var liveVoice: LiveVoice {
        get { LiveVoice(rawValue: defaults.string(forKey: Self.liveVoiceKey) ?? "") ?? .blinkdive }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.liveVoiceKey) }
    }

    /// Off by default. When enabled, compressed window frames and concise
    /// visible screen metadata may leave this Mac during Gemini Live sessions.
    public var geminiScreenVideo: Bool {
        get { defaults.bool(forKey: Self.geminiScreenVideoKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.geminiScreenVideoKey) }
    }

    /// Preview and highlight without sending clicks, typing or scrolling.
    public var guideMode: Bool {
        get { defaults.bool(forKey: Self.guideModeKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.guideModeKey) }
    }

    public var sawFirstRunHint: Bool {
        get { defaults.bool(forKey: Self.sawFirstRunHintKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.sawFirstRunHintKey) }
    }

    public var sawStartSetup: Bool {
        get { defaults.bool(forKey: Self.sawStartSetupKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.sawStartSetupKey) }
    }
}
