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

    public func canRunDirectly(_ intent: Intent, complete: Bool, resolvedLocally: Bool) -> Bool {
        guard complete, resolvedLocally, !confirmBeforeRunning else { return false }
        switch intent {
        case .point, .click, .type, .scrollDown, .scrollUp, .follow, .sequence, .pressInOrder: return true
        default: return false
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
}
