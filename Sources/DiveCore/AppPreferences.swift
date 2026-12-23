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

public enum AppUILanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case system = "auto"
    case english = "en"
    case zhHant = "zh-Hant"
    case zhHans = "zh-Hans"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "Auto (System)"
        case .english: return "English"
        case .zhHant: return "繁體中文"
        case .zhHans: return "简体中文"
        }
    }

    public var resolved: AppUILanguage {
        if self != .system { return self }
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
        if preferred.hasPrefix("zh") {
            if preferred.contains("hant") || preferred.contains("tw") || preferred.contains("hk") || preferred.contains("mo") {
                return .zhHant
            }
            return .zhHans
        }
        return .english
    }
}

public enum ActionSpeed: String, CaseIterable, Codable, Sendable, Identifiable {
    case deliberate
    case balanced
    case fast

    public var id: String { rawValue }

    public var pointerSteps: Int {
        switch self {
        case .deliberate: return 14
        case .balanced: return 6
        case .fast: return 1
        }
    }

    public var stepDelayMilliseconds: UInt64 {
        switch self {
        case .deliberate: return 16
        case .balanced: return 8
        case .fast: return 0
        }
    }
}

public enum KeepFocusMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case automatic
    case always
    case never

    public var id: String { rawValue }
}

public enum BarSnapPosition: String, CaseIterable, Codable, Sendable, Identifiable {
    case topLeft
    case topCenter
    case topRight

    public var id: String { rawValue }
}

public enum IconColorTheme: String, CaseIterable, Codable, Sendable, Identifiable {
    case obsidian
    case polarWhite
    case holidayRed
    case pineGreen
    case arcticBlue
    case champagneGold

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .obsidian: return "Obsidian"
        case .polarWhite: return "Polar White"
        case .holidayRed: return "Holiday Red"
        case .pineGreen: return "Pine Green"
        case .arcticBlue: return "Arctic Blue"
        case .champagneGold: return "Champagne Gold"
        }
    }

    /// Background RGB tuple (0...1) for medallion & icon badge.
    public var rgb: (Double, Double, Double) {
        switch self {
        case .obsidian: return (11 / 255, 12 / 255, 16 / 255)
        case .polarWhite: return (244 / 255, 244 / 255, 247 / 255)
        case .holidayRed: return (220 / 255, 38 / 255, 38 / 255)
        case .pineGreen: return (21 / 255, 128 / 255, 61 / 255)
        case .arcticBlue: return (2 / 255, 132 / 255, 199 / 255)
        case .champagneGold: return (217 / 255, 119 / 255, 6 / 255)
        }
    }

    /// Whether the bird glyph drawn over this badge should be dark ink (vs crisp white).
    public var usesDarkGlyph: Bool {
        self == .polarWhite
    }
}

public enum BarTopperStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case none
    case snowman
    case santaHat
    case pineTree
    case customDrawing

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: return "None"
        case .snowman: return "Snowman"
        case .santaHat: return "Santa Hat"
        case .pineTree: return "Pine Tree"
        case .customDrawing: return "Custom DIY"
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
    public static let appLanguageKey = "AppUILanguage"
    public static let iconColorKey = "IconColorTheme"
    public static let christmasSnowKey = "ChristmasSnow"
    public static let barTopperKey = "BarTopperStyle"
    public static let menuBarIconKey = "MenuBarIconStyle"
    public static let runDirectCommandsKey = "RunDirectCommands"
    public static let muteRepliesKey = "MuteSpokenReplies"
    public static let liveVoiceKey = "LiveVoice"
    public static let geminiScreenVideoKey = "GeminiScreenVideo"
    public static let actWhileSpeakingKey = "ActWhileSpeaking"
    public static let slowPointerKey = "SlowPointer"
    public static let actionSpeedKey = "ActionSpeed"
    public static let keepFocusModeKey = "KeepFocusMode"
    public static let barSnapPositionKey = "BarSnapPosition"
    public static let customInstructionsKey = "CustomInstructions"
    public static let launchAtLoginKey = "LaunchAtLogin"
    public static let checkUpdatesOnLaunchKey = "CheckUpdatesOnLaunch"
    public static let skippedUpdateVersionKey = "SkippedUpdateVersion"
    public static let lastUpdateCheckKey = "LastUpdateCheck"
    public static let allowChatGPTShortcutImportKey = "AllowChatGPTShortcutImport"
    public static let shortcutBindingKey = "ShortcutBinding"
    public static let screenEdgeGlowKey = "ScreenEdgeGlow"
    public static let hideUserCursorKey = "HideUserCursorWhileControlling"
    public static let pauseKeyKey = "PauseControlKey"
    public static let observeWhilePausedKey = "ObserveScreenWhilePaused"
    public static let codexVoiceAssistKey = "CodexVoiceAssist"
    public static let guideModeKey = "GuideMode"
    public static let sawFirstRunHintKey = "SawFirstRunHint"
    public static let sawStartSetupKey = "SawStartSetup"
    public static let completedStartSetupKey = "CompletedStartSetup"

    public static var customStickerURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("BlinkDive", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("custom_bar_sticker.png")
    }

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

    public var appLanguage: AppUILanguage {
        get {
            guard let raw = defaults.string(forKey: Self.appLanguageKey),
                  let lang = AppUILanguage(rawValue: raw) else {
                return .english
            }
            return lang
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.appLanguageKey)
        }
    }

    public var iconColor: IconColorTheme {
        get {
            guard let raw = defaults.string(forKey: Self.iconColorKey),
                  let color = IconColorTheme(rawValue: raw) else {
                return .obsidian
            }
            return color
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.iconColorKey)
        }
    }

    public var christmasSnow: Bool {
        get { defaults.bool(forKey: Self.christmasSnowKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.christmasSnowKey) }
    }

    public var barTopper: BarTopperStyle {
        get {
            guard let raw = defaults.string(forKey: Self.barTopperKey),
                  let style = BarTopperStyle(rawValue: raw) else {
                return .none
            }
            return style
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.barTopperKey)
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
        get { !(defaults.object(forKey: Self.runDirectCommandsKey) as? Bool ?? true) }
        nonmutating set { defaults.set(!newValue, forKey: Self.runDirectCommandsKey) }
    }

    /// Sending or deleting still waits for an explicit confirmation.
    public static func holdsForReview(_ text: String) -> Bool {
        let key = normalize(text)
        if key.isEmpty { return false }
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let sensitive: Set<String> = ["delete", "send", "pay", "purchase", "erase", "shred", "buy", "checkout", "submit", "transfer", "publish", "remove", "subscribe", "发送", "發送", "删除", "刪除", "支付", "购买", "購買"]
        if words.contains(where: { sensitive.contains($0) }) { return true }
        if ["刪除", "删除", "傳送", "发送", "發送", "送出", "付款", "支付", "購買", "购买",
            "提交", "轉帳", "转账", "發佈", "发布", "移除", "訂閱", "订阅"].contains(where: key.hasPrefix) { return true }
        if sensitive.contains(key) { return true }
        return key.hasPrefix("delete") || key.hasPrefix("erase")
    }

    /// Three-tier mouse/action speed matching Skydive (Deliberate / Balanced / Fast).
    /// Backward-compatible with legacy SlowPointer boolean.
    public var actionSpeed: ActionSpeed {
        get {
            if let raw = defaults.string(forKey: Self.actionSpeedKey),
               let speed = ActionSpeed(rawValue: raw) {
                return speed
            }
            return defaults.bool(forKey: Self.slowPointerKey) ? .deliberate : .balanced
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.actionSpeedKey)
            defaults.set(newValue == .deliberate, forKey: Self.slowPointerKey)
        }
    }

    /// Slow the pointer so a person can follow each click, matching Skydive's mouse-speed control.
    public var slowPointer: Bool {
        get { actionSpeed == .deliberate }
        nonmutating set {
            defaults.set(newValue, forKey: Self.slowPointerKey)
            defaults.set((newValue ? ActionSpeed.deliberate : ActionSpeed.balanced).rawValue, forKey: Self.actionSpeedKey)
        }
    }

    public var keepFocusMode: KeepFocusMode {
        get {
            guard let raw = defaults.string(forKey: Self.keepFocusModeKey),
                  let mode = KeepFocusMode(rawValue: raw) else {
                return .automatic
            }
            return mode
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.keepFocusModeKey)
        }
    }

    public var barSnapPosition: BarSnapPosition {
        get {
            guard let raw = defaults.string(forKey: Self.barSnapPositionKey),
                  let pos = BarSnapPosition(rawValue: raw) else {
                return .topCenter
            }
            return pos
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.barSnapPositionKey)
        }
    }

    public var customInstructions: String {
        get { defaults.string(forKey: Self.customInstructionsKey) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Self.customInstructionsKey) }
    }

    public var launchAtLogin: Bool {
        get { defaults.bool(forKey: Self.launchAtLoginKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.launchAtLoginKey) }
    }

    public var checkUpdatesOnLaunch: Bool {
        get {
            if defaults.object(forKey: Self.checkUpdatesOnLaunchKey) == nil { return true }
            return defaults.bool(forKey: Self.checkUpdatesOnLaunchKey)
        }
        nonmutating set { defaults.set(newValue, forKey: Self.checkUpdatesOnLaunchKey) }
    }

    public var skippedUpdateVersion: String {
        get { defaults.string(forKey: Self.skippedUpdateVersionKey) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Self.skippedUpdateVersionKey) }
    }

    public var lastUpdateCheck: Date? {
        get { defaults.object(forKey: Self.lastUpdateCheckKey) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Self.lastUpdateCheckKey) }
    }

    public var allowChatGPTShortcutImport: Bool {
        get { defaults.bool(forKey: Self.allowChatGPTShortcutImportKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.allowChatGPTShortcutImportKey) }
    }

    public var shortcutBinding: ShortcutBinding {
        get {
            if let raw = defaults.string(forKey: Self.shortcutBindingKey),
               let parsed = ShortcutBinding.parse(raw, source: defaults.string(forKey: "ShortcutBindingSource") ?? "custom") {
                return parsed
            }
            return .blinkDiveDefault
        }
        nonmutating set {
            defaults.set(newValue.serialized, forKey: Self.shortcutBindingKey)
            defaults.set(newValue.source, forKey: "ShortcutBindingSource")
        }
    }

    public var screenEdgeGlow: Bool {
        get {
            if defaults.object(forKey: Self.screenEdgeGlowKey) == nil { return true }
            return defaults.bool(forKey: Self.screenEdgeGlowKey)
        }
        nonmutating set { defaults.set(newValue, forKey: Self.screenEdgeGlowKey) }
    }

    public var hideUserCursor: Bool {
        get {
            if defaults.object(forKey: Self.hideUserCursorKey) == nil { return true }
            return defaults.bool(forKey: Self.hideUserCursorKey)
        }
        nonmutating set { defaults.set(newValue, forKey: Self.hideUserCursorKey) }
    }

    public var pauseKey: PauseKeyOption {
        get {
            guard let raw = defaults.string(forKey: Self.pauseKeyKey),
                  let parsed = PauseKeyOption(rawValue: raw) else {
                return .space
            }
            return parsed
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.pauseKeyKey) }
    }

    public var observeWhilePaused: Bool {
        get {
            if defaults.object(forKey: Self.observeWhilePausedKey) == nil { return true }
            return defaults.bool(forKey: Self.observeWhilePausedKey)
        }
        nonmutating set { defaults.set(newValue, forKey: Self.observeWhilePausedKey) }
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

    /// Start a completed spoken clause while the rest of the sentence is still
    /// being said. On by default so BlinkDive Live can keep up with Skydive-like pacing.
    public var actWhileSpeaking: Bool {
        get {
            if defaults.object(forKey: Self.actWhileSpeakingKey) == nil { return true }
            return defaults.bool(forKey: Self.actWhileSpeakingKey)
        }
        nonmutating set { defaults.set(newValue, forKey: Self.actWhileSpeakingKey) }
    }

    /// When ChatGPT is signed in and the user opted in, BlinkDive Live can send
    /// utterance audio to ChatGPT transcribe for a second, more accurate pass.
    public var codexVoiceAssist: Bool {
        get { defaults.bool(forKey: Self.codexVoiceAssistKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.codexVoiceAssistKey) }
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

    public var completedStartSetup: Bool {
        get { defaults.bool(forKey: Self.completedStartSetupKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.completedStartSetupKey) }
    }

    public var requiresStartSetup: Bool {
        guard completedStartSetup,
              let rawLanguage = defaults.string(forKey: Self.appLanguageKey),
              AppUILanguage(rawValue: rawLanguage) != nil,
              let rawShortcut = defaults.string(forKey: Self.shortcutBindingKey),
              let shortcut = ShortcutBinding.parse(rawShortcut, source: defaults.string(forKey: "ShortcutBindingSource") ?? "custom"),
              shortcut.isValid else { return true }
        return false
    }
}
