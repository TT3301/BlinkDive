import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import DiveCore
import SwiftUI

private enum SettingsTheme {
    // Unified BlinkDive monochrome neutral tokens (matching Windows v4 & instabox.sh)
    static let primaryLight = Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255)   // #18181B
    static let primaryDark = Color.white                                                // #FFFFFF
    static let liveEmerald = Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255)   // #3ECF8E live dot only
    static let canvasLight = Color(red: 243 / 255, green: 243 / 255, blue: 243 / 255)  // #F3F3F3
    static let canvasDark = Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255)      // #111111
    static let cardDark = Color(red: 30 / 255, green: 30 / 255, blue: 30 / 255)        // #1E1E1E
    static let lineLight = Color(red: 229 / 255, green: 229 / 255, blue: 229 / 255)    // #E5E5E5
    static let lineDark = Color.white.opacity(0.09)
}

@MainActor
final class AppPreferences: ObservableObject {
    private let store: AppPreferencesStore

    @Published var appearance: AppearanceMode {
        didSet {
            store.appearance = appearance
            applyAppearance()
        }
    }

    @Published var menuBarIcon: MenuBarIconStyle {
        didSet {
            store.menuBarIcon = menuBarIcon
            onIconChanged?(menuBarIcon)
        }
    }

    @Published var confirmBeforeRunning: Bool {
        didSet { store.confirmBeforeRunning = confirmBeforeRunning }
    }

    @Published var guideMode: Bool {
        didSet { store.guideMode = guideMode }
    }

    @Published var repliesEnabled: Bool {
        didSet {
            store.repliesEnabled = repliesEnabled
            onRepliesChanged?(repliesEnabled)
        }
    }

    @Published var liveVoice: LiveVoice {
        didSet { store.liveVoice = liveVoice }
    }

    @Published var geminiScreenVideo: Bool {
        didSet { store.geminiScreenVideo = geminiScreenVideo }
    }

    var onIconChanged: ((MenuBarIconStyle) -> Void)?
    var onRepliesChanged: ((Bool) -> Void)?

    init(store: AppPreferencesStore = AppPreferencesStore()) {
        self.store = store
        self.appearance = store.appearance
        self.menuBarIcon = store.menuBarIcon
        self.confirmBeforeRunning = store.confirmBeforeRunning
        self.guideMode = store.guideMode
        self.repliesEnabled = store.repliesEnabled
        self.liveVoice = store.liveVoice
        self.geminiScreenVideo = store.geminiScreenVideo
    }

    func applyAppearance() {
        switch appearance {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    static func statusBarImage(for style: MenuBarIconStyle) -> NSImage? {
        let image: NSImage?
        switch style {
        case .bird:
            image = NSImage(named: "BlinkDiveTemplate")
                ?? NSImage(systemSymbolName: style.symbolName, accessibilityDescription: "BlinkDive")
        case .monochrome, .scope:
            image = NSImage(systemSymbolName: style.symbolName, accessibilityDescription: "BlinkDive")
                ?? NSImage(named: "BlinkDiveTemplate")
        }
        image?.isTemplate = true
        image?.size = NSSize(width: 18, height: 18)
        return image
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let preferences: AppPreferences
    private let session: Session
    private let onTestModel: () -> Void

    init(preferences: AppPreferences, session: Session, onTestModel: @escaping () -> Void) {
        self.preferences = preferences
        self.session = session
        self.onTestModel = onTestModel
    }

    func show() {
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsView(
            preferences: preferences,
            session: session,
            onTestModel: onTestModel
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        let size = NSSize(width: 590, height: 684)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "BlinkDive Settings"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.contentView = hosting
        win.contentMinSize = NSSize(width: 500, height: 480)
        win.setContentSize(size)
        win.collectionBehavior = [.fullScreenPrimary]
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.delegate = self
        win.center()
        window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General"
    case models = "Models"
    case connections = "Connections"
    case diagnostics = "Diagnostics"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .models: return "cpu"
        case .connections: return "link"
        case .diagnostics: return "stethoscope"
        }
    }
}

private enum DiagSeverity {
    case ok, warn, fail

    var color: Color {
        switch self {
        case .ok: return SettingsTheme.liveEmerald
        case .warn: return Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255)
        case .fail: return Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255)
        }
    }
}

private struct MacDiagItem: Identifiable {
    let id: String
    let icon: String
    let title: String
    let detail: String
    let status: String
    let severity: DiagSeverity
    let actionLabel: String?
    let actionKey: String?
}

private struct SettingsCard<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme

    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(colorScheme == .dark ? SettingsTheme.cardDark : Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(colorScheme == .dark ? SettingsTheme.lineDark : SettingsTheme.lineLight, lineWidth: 1)
        )
    }
}

@MainActor
private struct SettingsView: View {
    @ObservedObject var preferences: AppPreferences
    @ObservedObject var session: Session
    let onTestModel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var section: SettingsSection = .general
    @State private var speechLanguage: String = UserDefaults.standard.string(forKey: "SpeechLanguage") ?? "auto"
    @State private var selectedAPI: ModelAPI?
    @State private var endpoint: String
    @State private var modelName: String
    @State private var apiKey = ""
    @State private var planUnmatched: Bool
    @State private var requiresKey: Bool
    @State private var codexTask: Task<Void, Never>?
    @State private var chatGPTAccountEmail = ""
    @State private var chatGPTModels: [String] = ChatGPTClient.defaultModels
    @State private var feedbackMessage = ""
    @State private var feedbackIsError = false
    @State private var showRemoteCompute = false
    @State private var instaBoxKey = KeychainStore.loadInstaBoxKey()
    @State private var instaBoxSandbox = UserDefaults.standard.string(forKey: "InstaBoxSandbox") ?? ""
    @State private var instaBoxPort = UserDefaults.standard.string(forKey: "InstaBoxPort") ?? "8000"
    @State private var instaBoxStatus = ""
    @State private var checkingInstaBox = false
    @State private var codexPromptStatus = ""
    @State private var diagItems: [MacDiagItem] = []
    @State private var diagCheckedAt = ""

    private static let codexStarterPrompt = "Use the BlinkDive MCP tools to control my desktop. First call list_windows, then call session_manage (action=\"start\", scope=\"desktop\") so I can approve once in BlinkDive. After I approve, ask me what task to run, always observe_window before clicking #N elements, and verify action_status after each step."

    private let defaults = UserDefaults.standard

    private var accentColor: Color {
        colorScheme == .dark ? SettingsTheme.primaryDark : SettingsTheme.primaryLight
    }

    private var primaryFg: Color {
        colorScheme == .dark ? Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255) : .white
    }

    private var lineColor: Color {
        colorScheme == .dark ? SettingsTheme.lineDark : SettingsTheme.lineLight
    }

    init(preferences: AppPreferences, session: Session, onTestModel: @escaping () -> Void) {
        self.preferences = preferences
        self.session = session
        self.onTestModel = onTestModel
        let defaults = UserDefaults.standard
        ModelSettings.importPreviousSettings(into: defaults)
        let savedAPI = ModelAPI(rawValue: defaults.string(forKey: "PlannerAPI") ?? "") ?? .chat
        _selectedAPI = State(initialValue: session.planner?.usesCodex == true ? nil : savedAPI)
        _endpoint = State(initialValue: ModelSettings.savedEndpoint(defaults))
        _modelName = State(initialValue: defaults.string(forKey: "PlannerModel") ?? "")
        _planUnmatched = State(initialValue: defaults.bool(forKey: "PlanUnmatchedRequests"))
        _requiresKey = State(initialValue: defaults.bool(forKey: "PlannerRequiresKey"))
    }

    var body: some View {
        ZStack {
            (colorScheme == .dark ? SettingsTheme.canvasDark : SettingsTheme.canvasLight)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 24)
                    .padding(.top, 26)
                    .padding(.bottom, 12)

                pillTabs
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)

                ScrollView {
                    VStack(spacing: 12) {
                        switch section {
                        case .general: generalSettings
                        case .models: modelSettings
                        case .connections: connectionSettings
                        case .diagnostics: diagnosticsSettings
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
                }

                bottomFooter
            }
        }
        .onAppear { runDiagnostics() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("BlinkDiveOpenModelsTab"))) { _ in
            section = .models
        }
        .onChange(of: section) { _, next in
            if next == .diagnostics { runDiagnostics() }
        }
        .onDisappear { codexTask?.cancel() }
        .onChange(of: planUnmatched) { _, enabled in
            if session.planner?.usesCodex == true {
                defaults.set(enabled, forKey: "PlanUnmatchedRequests")
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: section)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: showRemoteCompute)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: feedbackMessage)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 38, height: 38)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("BlinkDive")
                    .font(.system(size: 19, weight: .semibold))
                Text("Desktop voice, vision & automation settings")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var pillTabs: some View {
        HStack(spacing: 3) {
            ForEach(Array(SettingsSection.allCases.enumerated()), id: \.element.id) { idx, item in
                let selected = section == item
                Button {
                    section = item
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.icon)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .padding(.vertical, 6.5)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(colorScheme == .dark ? SettingsTheme.cardDark : Color.white)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(lineColor, lineWidth: 1)
                                )
                        }
                    }
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(item.rawValue)
                .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
            }
        }
        .padding(3)
        .background(colorScheme == .dark ? Color.white.opacity(0.06) : Color(red: 238 / 255, green: 242 / 255, blue: 246 / 255),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(lineColor, lineWidth: 1))
    }

    private var bottomFooter: some View {
        VStack(spacing: 0) {
            if !feedbackMessage.isEmpty {
                HStack(spacing: 8) {
                    Circle()
                        .fill(feedbackIsError ? Color.red : SettingsTheme.liveEmerald)
                        .frame(width: 6, height: 6)
                    Text(feedbackMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(feedbackIsError ? Color.red : Color.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let codexTask {
                        Button("Cancel") { codexTask.cancel() }
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .overlay(alignment: .top) { Rectangle().fill(lineColor).frame(height: 1) }
            }

            Rectangle().fill(lineColor).frame(height: 1)
            HStack(spacing: 4) {
                Text("Compute sponsored by")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Button("InstaBox ↗") {
                    if let url = URL(string: "https://instabox.sh") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(accentColor)
                Spacer()
                Text("⌃⌥Space · ⌘D")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .background(colorScheme == .dark ? SettingsTheme.cardDark : Color.white)
        }
    }

    private var generalSettings: some View {
        VStack(spacing: 12) {
            SettingsCard(title: "Appearance") {
                VStack(alignment: .leading, spacing: 11) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Theme").font(.system(size: 12)).foregroundStyle(.secondary)
                        Picker("Theme", selection: $preferences.appearance) {
                            ForEach(AppearanceMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }

                    Divider().overlay(lineColor)

                    HStack {
                        Text("Menu Bar Icon").font(.system(size: 13))
                        Spacer()
                        Picker("Menu Bar Icon", selection: $preferences.menuBarIcon) {
                            ForEach(MenuBarIconStyle.allCases) { style in
                                Label(style.title, systemImage: style.symbolName).tag(style)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 180)
                    }
                }
            }

            SettingsCard(title: "Voice & Commands") {
                VStack(alignment: .leading, spacing: 10) {
                    toggleRow("Confirm before running", isOn: $preferences.confirmBeforeRunning)
                    if !preferences.confirmBeforeRunning {
                        Text("Direct commands run immediately. Model plans still ask for confirmation.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Divider().overlay(lineColor)
                    toggleRow("Guide mode (highlight only)", isOn: $preferences.guideMode)
                    if preferences.guideMode {
                        Text("Highlights the target without clicking, typing or scrolling.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Divider().overlay(lineColor)
                    toggleRow("Speak replies", isOn: $preferences.repliesEnabled)
                    Divider().overlay(lineColor)

                    HStack {
                        Text("Speech language").font(.system(size: 13))
                        Spacer()
                        Picker("Speech language", selection: $speechLanguage) {
                            Text("Auto (System)").tag("auto")
                            Text("English (US)").tag("en-US")
                            Text("中文（繁體）").tag("zh-Hant-TW")
                            Text("中文（简体）").tag("zh-Hans-CN")
                        }
                        .labelsHidden()
                        .frame(maxWidth: 190)
                        .onChange(of: speechLanguage) { _, next in
                            UserDefaults.standard.set(next, forKey: "SpeechLanguage")
                        }
                    }

                    Divider().overlay(lineColor)

                    HStack {
                        Text("Live voice engine").font(.system(size: 13))
                        Spacer()
                        Picker("Live", selection: $preferences.liveVoice) {
                            ForEach(LiveVoice.allCases) { voice in
                                Text(voice.title).tag(voice)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 190)
                        .onChange(of: preferences.liveVoice) { _, voice in
                            if voice == .gemini, session.geminiKey.isEmpty {
                                session.geminiKey = KeychainStore.loadGeminiKey()
                            }
                        }
                    }

                    if preferences.liveVoice == .gemini {
                        SecureField("Gemini API key", text: $session.geminiKey)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: session.geminiKey) { _, key in
                                KeychainStore.saveGeminiKey(key)
                            }
                        toggleRow("Share screen context with Gemini", isOn: $preferences.geminiScreenVideo)
                        Text(preferences.geminiScreenVideo
                             ? "While listening, compressed window frames and visible labels may be sent to Google."
                             : "Stored in the macOS Keychain. Audio is sent to Google only while listening.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("BlinkDive Live prefers on-device speech recognition. Non-English locales may use Apple Speech servers if an offline pack is unavailable.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            SettingsCard(title: "Keyboard Shortcuts") {
                VStack(spacing: 8) {
                    shortcutRow("Show or Hide", keys: "⌃⌥Space")
                    shortcutRow("Dictate", keys: "⌘D")
                    shortcutRow("Confirm", keys: "⌘Return")
                    shortcutRow("Open Settings", keys: "⌘,")
                }
            }
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(.system(size: 13.5))
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(accentColor)
        }
    }

    private func shortcutRow(_ label: String, keys: String) -> some View {
        HStack {
            Text(label).font(.system(size: 13)).foregroundStyle(.secondary)
            Spacer()
            Text(keys)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(colorScheme == .dark ? Color.white.opacity(0.08) : Color(red: 238 / 255, green: 242 / 255, blue: 246 / 255),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    private var savedAPI: ModelAPI {
        ModelAPI(rawValue: defaults.string(forKey: "PlannerAPI") ?? "") ?? .chat
    }

    private var modelSettings: some View {
        let canConfigure = selectedAPI != nil || session.planner != nil
        let canDisconnect = session.planner?.usesManagedAccount == true ||
            (selectedAPI == savedAPI && (session.planner != nil || requiresKey))
        let signedInChatGPT = session.planner?.usesChatGPT == true
        return VStack(spacing: 12) {
            // Standalone Direct ChatGPT Browser OAuth Card (zero Codex CLI required!)
            SettingsCard(title: "ChatGPT Account") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 12) {
                        Circle()
                            .fill(signedInChatGPT ? SettingsTheme.liveEmerald : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(signedInChatGPT ? "Signed in with ChatGPT" : "Sign in with ChatGPT")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(signedInChatGPT
                                 ? (chatGPTAccountEmail.isEmpty ? "Direct OAuth session stored in macOS Keychain." : "Signed in as \(chatGPTAccountEmail) · Direct OAuth")
                                 : "Direct browser OAuth sign-in — no Codex CLI or API key needed.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            if signedInChatGPT {
                                disableModelSettings()
                            } else {
                                startChatGPTSignIn()
                            }
                        } label: {
                            Text(signedInChatGPT ? "Sign out" : "Sign in with ChatGPT")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(signedInChatGPT ? Color.primary : primaryFg)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6.5)
                                .background(
                                    signedInChatGPT
                                        ? (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                                        : accentColor,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    if let planner = session.planner, planner.usesChatGPT {
                        Divider().overlay(lineColor)
                        HStack {
                            Text("ChatGPT model").font(.system(size: 13))
                            Spacer()
                            Picker("ChatGPT model", selection: Binding(
                                get: { planner.model },
                                set: { selectChatGPTModel($0) }
                            )) {
                                ForEach(chatGPTModels, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 210)
                        }
                    }
                }
            }

            SettingsCard(title: "API & Local Providers") {
            VStack(alignment: .leading, spacing: 12) {
                if let planner = session.planner, planner.usesCodex {
                    Picker("Codex model", selection: Binding(
                        get: { planner.model },
                        set: { selectCodexModel($0) }
                    )) {
                        ForEach(session.codexModels, id: \.self) { Text($0).tag($0) }
                    }
                } else {
                    Picker("Provider", selection: $selectedAPI) {
                        if session.planner == nil {
                            Text("Codex CLI").tag(Optional<ModelAPI>.none)
                        }
                        ForEach(ModelAPI.allCases, id: \.self) { api in
                            Text(api.title).tag(Optional(api))
                        }
                    }
                    .onChange(of: selectedAPI) { _, newValue in
                        if newValue == savedAPI, let savedModel = defaults.string(forKey: "PlannerModel") {
                            endpoint = ModelSettings.savedEndpoint(defaults)
                            modelName = savedModel
                        } else {
                            endpoint = newValue?.defaultEndpoint ?? ""
                            modelName = newValue == .jev ? "jev-1.14.0" : ""
                        }
                        apiKey = ""
                        planUnmatched = false
                    }
                    if let selectedAPI {
                        apiFields(for: selectedAPI)
                    } else {
                        Button("Connect Codex CLI") { startCodex(register: false) }
                    }
                }

                if canConfigure {
                    toggleRow("Send unmatched commands to the model", isOn: $planUnmatched)
                }

                Text(selectedAPI == .jev
                     ? "Jev selects one visible control per task using your goal and control names."
                     : "Connect ChatGPT above or configure OpenAI, Anthropic, Gemini, Ollama, or any compatible endpoint.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if canConfigure {
                    HStack(spacing: 10) {
                        if selectedAPI != nil {
                            Button {
                                applyModelSettings()
                            } label: {
                                Text("Apply")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(primaryFg)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 6.5)
                                    .background(accentColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        if session.planner != nil {
                            Button("Test Model", action: onTestModel)
                                .disabled(hasUnappliedModelChanges)
                        }
                        Spacer()
                        if canDisconnect {
                            Button("Disconnect", role: .destructive) { disableModelSettings() }
                        }
                    }
                }
            }
            }
        }
        .disabled(codexTask != nil)
        .onAppear {
            if let data = KeychainStore.loadChatGPTSession(),
               let s = try? JSONDecoder().decode(ChatGPTSession.self, from: data) {
                if let email = s.email { chatGPTAccountEmail = email }
                if session.planner?.usesChatGPT == true {
                    let refreshClient = ChatGPTClient(session: s) { updated in
                        if let encoded = try? JSONEncoder().encode(updated) {
                            KeychainStore.saveChatGPTSession(encoded)
                        }
                    }
                    Task {
                        let live = await refreshClient.fetchAvailableModels()
                        await MainActor.run {
                            if !live.isEmpty {
                                chatGPTModels = live
                                if let current = session.planner, current.usesChatGPT,
                                   !live.contains(where: { $0.caseInsensitiveCompare(current.model) == .orderedSame }) {
                                    selectChatGPTModel(live[0])
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func apiFields(for api: ModelAPI) -> some View {
        if api != .jev {
            TextField("Endpoint", text: $endpoint)
                .textFieldStyle(.roundedBorder)
                .onChange(of: endpoint) { _, _ in
                    apiKey = ""
                    planUnmatched = false
                }
        }

        TextField("Model ID", text: $modelName)
            .textFieldStyle(.roundedBorder)

        SecureField(
            api == .jev ? "TypeSafe API key" :
                (api == savedAPI && requiresKey && session.planner == nil ? "Re-enter API key" : "API Key (optional)"),
            text: $apiKey
        )
        .textFieldStyle(.roundedBorder)
        Text("Stored in the macOS Keychain.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private var connectionSettings: some View {
        VStack(spacing: 12) {
            // Card 1: Clean Codex MCP registration + ready-to-paste prompt
            SettingsCard {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Codex MCP")
                                .font(.system(size: 14.5, weight: .semibold))
                            Text("Let Codex observe windows and act after you approve once.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            startCodex(register: true)
                        } label: {
                            Text("Add to Codex")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(primaryFg)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6.5)
                                .background(accentColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(codexTask != nil)
                    }

                    Divider().overlay(lineColor)

                    Text("After adding, start a new Codex session and paste this prompt:")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    Text(Self.codexStarterPrompt)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(colorScheme == .dark ? SettingsTheme.canvasDark : SettingsTheme.canvasLight,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(lineColor, lineWidth: 1))

                    HStack(spacing: 10) {
                        Button("Copy prompt") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Self.codexStarterPrompt, forType: .string)
                            codexPromptStatus = "Copied! Paste into a new Codex session."
                        }
                        if !codexPromptStatus.isEmpty {
                            Text(codexPromptStatus)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // Card 2: Collapsed Remote Compute disclosure (keeps Connections clean & calm)
            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Remote compute")
                                .font(.system(size: 14.5, weight: .semibold))
                            Text("Optional InstaBox cloud sandbox (off by default).")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(showRemoteCompute ? "Hide" : "Configure") {
                            showRemoteCompute.toggle()
                        }
                    }

                    if showRemoteCompute {
                        Divider().overlay(lineColor)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("API key (optional; stored in macOS Keychain)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            SecureField("ibk_…", text: $instaBoxKey)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: instaBoxKey) { _, key in
                                    KeychainStore.saveInstaBoxKey(key)
                                }
                        }

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Sandbox name")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                TextField("your-sandbox-name", text: $instaBoxSandbox)
                                    .textFieldStyle(.roundedBorder)
                                    .onChange(of: instaBoxSandbox) { _, value in
                                        defaults.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "InstaBoxSandbox")
                                    }
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Port")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                TextField("8000", text: $instaBoxPort)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 90)
                                    .onChange(of: instaBoxPort) { _, value in
                                        defaults.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "InstaBoxPort")
                                    }
                            }
                        }

                        HStack(spacing: 8) {
                            Button {
                                checkInstaBox()
                            } label: {
                                Text(checkingInstaBox ? "Checking…" : "Check connection")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(primaryFg)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(accentColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(checkingInstaBox)

                            Button("Copy tunnel cmd") {
                                let sandbox = instaBoxSandbox.trimmingCharacters(in: .whitespacesAndNewlines)
                                let port = Int(instaBoxPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 8000
                                guard (1...65535).contains(port) else {
                                    instaBoxStatus = "Enter a valid port (1–65535)."
                                    return
                                }
                                let target = sandbox.isEmpty ? "<your-sandbox>" : sandbox
                                let cmd = "instabox port-forward \(target) \(port):\(port)"
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(cmd, forType: .string)
                                instaBoxStatus = "Copied: \(cmd)"
                            }

                            Spacer()

                            Button("Clear key", role: .destructive) {
                                KeychainStore.deleteInstaBoxKey()
                                instaBoxKey = ""
                                instaBoxStatus = "Saved key cleared."
                            }
                        }

                        if !instaBoxStatus.isEmpty {
                            Text(instaBoxStatus)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var diagnosticsSettings: some View {
        let fails = diagItems.filter { $0.severity == .fail }.count
        let warns = diagItems.filter { $0.severity == .warn }.count
        let summaryColor: Color = fails > 0 ? DiagSeverity.fail.color : warns > 0 ? DiagSeverity.warn.color : DiagSeverity.ok.color
        let summaryTitle = fails > 0
            ? "\(fails) permission\(fails == 1 ? "" : "s") blocking full control"
            : warns > 0
                ? (warns == 1 ? "Ready · 1 optional item needs attention" : "Ready · \(warns) optional items need attention")
                : "All systems ready"
        let summarySub = diagCheckedAt.isEmpty
            ? "Check macOS permissions, app discovery, and AI model status."
            : "Checked at \(diagCheckedAt) · Fix any red items below, then click Run diagnostics."

        return VStack(spacing: 12) {
            SettingsCard {
                HStack(alignment: .center, spacing: 12) {
                    Circle()
                        .fill(summaryColor)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summaryTitle)
                            .font(.system(size: 14, weight: .semibold))
                        Text(summarySub)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        runDiagnostics()
                    } label: {
                        Text("Run diagnostics")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(primaryFg)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(accentColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            ForEach(diagItems) { item in
                SettingsCard {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: item.icon)
                            .font(.system(size: 14.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.system(size: 13.5, weight: .medium))
                            Text(item.detail)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(item.severity.color)
                                .frame(width: 6.5, height: 6.5)
                            Text(item.status)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(lineColor, lineWidth: 1))

                        if let actionLabel = item.actionLabel, let actionKey = item.actionKey {
                            Button(actionLabel) {
                                handleDiagAction(actionKey)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func runDiagnostics() {
        var rows = [MacDiagItem]()

        // 1. Accessibility permission
        let axOK = AXIsProcessTrusted()
        rows.append(MacDiagItem(
            id: "ax",
            icon: "hand.point.up.left",
            title: "Accessibility permission",
            detail: axOK
                ? "Granted. BlinkDive can read controls, click, type, and send shortcuts in any app."
                : "Not granted. If already toggled ON after an update/rebuild, select BlinkDive in System Settings, click “−” to remove the old entry, click “+” to re-add BlinkDive.app, then Quit & Reopen.",
            status: axOK ? "Granted" : "Action required",
            severity: axOK ? .ok : .fail,
            actionLabel: axOK ? nil : "Open Settings",
            actionKey: axOK ? nil : "privacy_ax"
        ))

        // 2. Screen Recording permission
        let screenOK = CGPreflightScreenCaptureAccess()
        rows.append(MacDiagItem(
            id: "screen",
            icon: "rectangle.dashed.badge.record",
            title: "Screen Recording permission",
            detail: screenOK
                ? "Granted. BlinkDive can run on-screen OCR and capture screenshots for visual verification."
                : "Not granted. Ad-hoc rebuilds change the app signature: in System Settings select the old BlinkDive entry, click “−”, click “+” to add this BlinkDive.app, then Quit & Reopen BlinkDive.",
            status: screenOK ? "Granted" : "Action required",
            severity: screenOK ? .ok : .fail,
            actionLabel: screenOK ? nil : "Open Settings",
            actionKey: screenOK ? nil : "privacy_screen"
        ))

        // 3. Microphone permission
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch micStatus {
        case .authorized:
            rows.append(MacDiagItem(
                id: "mic",
                icon: "mic",
                title: "Microphone permission",
                detail: "Granted. Live voice dictation (⌘D) is ready.",
                status: "Granted",
                severity: .ok,
                actionLabel: nil,
                actionKey: nil
            ))
        case .notDetermined:
            rows.append(MacDiagItem(
                id: "mic",
                icon: "mic",
                title: "Microphone permission",
                detail: "Not requested yet. Press ⌘D in the command bar or grant access in Privacy settings.",
                status: "Not requested",
                severity: .warn,
                actionLabel: "Open Settings",
                actionKey: "privacy_mic"
            ))
        default:
            rows.append(MacDiagItem(
                id: "mic",
                icon: "mic.slash",
                title: "Microphone permission",
                detail: "Denied or restricted. Voice dictation will not hear audio until allowed in System Settings.",
                status: "Denied",
                severity: .fail,
                actionLabel: "Open Settings",
                actionKey: "privacy_mic"
            ))
        }

        // 4. AI Model / Autonomous Agent
        if let planner = session.planner {
            rows.append(MacDiagItem(
                id: "model",
                icon: "cpu",
                title: "AI model & autonomous agent",
                detail: "Connected to \(planner.model). Natural-language multi-step control across any app is active.",
                status: "Connected",
                severity: .ok,
                actionLabel: nil,
                actionKey: nil
            ))
        } else {
            rows.append(MacDiagItem(
                id: "model",
                icon: "cpu",
                title: "AI model & autonomous agent",
                detail: "No AI model connected yet. App/URL commands work offline; connect ChatGPT or an API model for full autonomous multi-step control.",
                status: "Not connected",
                severity: .warn,
                actionLabel: "Configure",
                actionKey: "open_models"
            ))
        }

        // 5. Dynamic OS App Discovery
        let discoveredApps = Desktop.installedAppNames()
        rows.append(MacDiagItem(
            id: "apps",
            icon: "square.grid.2x2",
            title: "App discovery & OS launcher",
            detail: "Discovered \(discoveredApps.count) macOS apps across /Applications & /System/Applications. Works from empty desktop.",
            status: discoveredApps.isEmpty ? "Warning" : "Ready",
            severity: discoveredApps.isEmpty ? .warn : .ok,
            actionLabel: nil,
            actionKey: nil
        ))

        // 6. Codex CLI
        let hasCodex = (try? CodexCLI()) != nil
        rows.append(MacDiagItem(
            id: "codex",
            icon: "terminal",
            title: "Codex CLI & MCP",
            detail: hasCodex
                ? "Codex CLI detected on PATH. ChatGPT sign-in and MCP registration are ready."
                : "Codex CLI not found (optional — install with: npm install -g @openai/codex).",
            status: hasCodex ? "Ready" : "Optional",
            severity: hasCodex ? .ok : .warn,
            actionLabel: hasCodex ? nil : "Copy install",
            actionKey: hasCodex ? nil : "copy_codex"
        ))

        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        diagCheckedAt = fmt.string(from: Date())
        diagItems = rows
    }

    private func handleDiagAction(_ key: String) {
        switch key {
        case "privacy_ax":
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        case "privacy_screen":
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        case "privacy_mic":
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        case "open_models":
            section = .models
        case "copy_codex":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("npm install -g @openai/codex", forType: .string)
            feedbackIsError = false
            feedbackMessage = "Copied: npm install -g @openai/codex"
        default:
            break
        }
    }

    private func findInstaBoxCLI() -> String? {
        let candidates = ["/opt/homebrew/bin/instabox", "/usr/local/bin/instabox"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in envPath.split(separator: ":") {
            let candidate = String(dir) + "/instabox"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private func checkInstaBox() {
        guard let cli = findInstaBoxCLI() else {
            instaBoxStatus = "InstaBox CLI not found. Install with: npm install -g instabox"
            return
        }
        let sandbox = instaBoxSandbox.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sandbox.isEmpty, sandbox.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#, options: .regularExpression) == nil {
            instaBoxStatus = "Sandbox name may only contain letters, digits, '.', '_' or '-'."
            return
        }
        var key = instaBoxKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { key = KeychainStore.loadInstaBoxKey().trimmingCharacters(in: .whitespacesAndNewlines) }
        if key.isEmpty { key = (ProcessInfo.processInfo.environment["INSTABOX_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

        checkingInstaBox = true
        instaBoxStatus = sandbox.isEmpty ? "Checking InstaBox account…" : "Checking sandbox \(sandbox)…"
        let args = sandbox.isEmpty ? ["whoami", "--json"] : ["get", sandbox, "--json"]
        Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            if !key.isEmpty { env["INSTABOX_API_KEY"] = key }
            process.environment = env
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            let message: String
            do {
                try process.run()
                let deadline = DispatchWorkItem {
                    if process.isRunning { process.terminate() }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: deadline)
                async let stdoutTask: Data = Task.detached(priority: .utility) {
                    outPipe.fileHandleForReading.readDataToEndOfFile()
                }.value
                async let stderrTask: Data = Task.detached(priority: .utility) {
                    errPipe.fileHandleForReading.readDataToEndOfFile()
                }.value
                let (data, _) = await (stdoutTask, stderrTask)
                process.waitUntilExit()
                deadline.cancel()
                if process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGTERM {
                    message = "Timed out checking InstaBox CLI."
                } else if process.terminationStatus == 3 {
                    message = "Not authorized. Enter an API key or run instabox login."
                } else if process.terminationStatus != 0 {
                    message = sandbox.isEmpty
                        ? "Check failed (exit \(process.terminationStatus))."
                        : "Could not read sandbox '\(sandbox)' (exit \(process.terminationStatus))."
                } else if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if sandbox.isEmpty {
                        let plan = (obj["plan"] as? String) ?? "active"
                        message = "Connected · account authenticated (\(plan))."
                    } else {
                        let state = (obj["state"] as? String) ?? "unknown"
                        let vcpus = obj["vcpus"].map { "\($0)" } ?? "?"
                        message = "Connected · '\(sandbox)' is \(state) (\(vcpus) vCPU)."
                    }
                } else {
                    message = "Connected to InstaBox."
                }
            } catch {
                message = "Check failed: \(error.localizedDescription)"
            }
            await MainActor.run {
                checkingInstaBox = false
                instaBoxStatus = message
            }
        }
    }

    private func startChatGPTSignIn() {
        feedbackIsError = false
        feedbackMessage = "Opening ChatGPT sign-in in your browser…"
        codexTask = Task { @MainActor in
            defer { codexTask = nil }
            do {
                let oauthSession = try await ChatGPTClient.signInWithBrowser { url in
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
                try Task.checkCancellation()
                if let encoded = try? JSONEncoder().encode(oauthSession) {
                    KeychainStore.saveChatGPTSession(encoded)
                }
                let client = ChatGPTClient(session: oauthSession) { updated in
                    if let encoded = try? JSONEncoder().encode(updated) {
                        KeychainStore.saveChatGPTSession(encoded)
                    }
                }
                feedbackMessage = "Loading latest ChatGPT models…"
                let liveModels = await client.fetchAvailableModels()
                try Task.checkCancellation()
                chatGPTModels = liveModels.isEmpty ? ChatGPTClient.defaultModels : liveModels
                let savedModel = defaults.string(forKey: "ChatGPTModel")
                let chosenModel = (savedModel != nil && chatGPTModels.contains(savedModel!)) ? savedModel! : chatGPTModels[0]
                defaults.set("chatgpt-oauth", forKey: "PlannerAPI")
                defaults.set(chosenModel, forKey: "ChatGPTModel")
                defaults.set(true, forKey: "PlanUnmatchedRequests")
                chatGPTAccountEmail = oauthSession.email ?? ""
                apiKey = ""
                planUnmatched = true
                session.stop("")
                session.planner = Planner(chatGPT: client, model: chosenModel)
                feedbackMessage = oauthSession.email.map { "Signed in to ChatGPT (\($0)) · \(chosenModel)." } ?? "Signed in to ChatGPT · \(chosenModel)."
                runDiagnostics()
            } catch {
                feedbackIsError = !Task.isCancelled
                feedbackMessage = Task.isCancelled ? "Cancelled." : error.localizedDescription
            }
        }
    }

    private func selectChatGPTModel(_ model: String) {
        defaults.set(model, forKey: "ChatGPTModel")
        if let data = KeychainStore.loadChatGPTSession(),
           let s = try? JSONDecoder().decode(ChatGPTSession.self, from: data) {
            let client = ChatGPTClient(session: s) { updated in
                if let encoded = try? JSONEncoder().encode(updated) {
                    KeychainStore.saveChatGPTSession(encoded)
                }
            }
            session.planner = Planner(chatGPT: client, model: model)
            feedbackIsError = false
            feedbackMessage = "Switched ChatGPT model to \(model)."
        }
    }

    private func startCodex(register: Bool) {
        feedbackIsError = false
        feedbackMessage = register ? "Adding BlinkDive to Codex…" : "Connecting to Codex…"
        codexTask = Task { @MainActor in
            defer { codexTask = nil }
            do {
                let cli = try CodexCLI()
                if register {
                    guard let app = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
                    try await cli.register(app: app)
                    try Task.checkCancellation()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.codexStarterPrompt, forType: .string)
                    codexPromptStatus = "Added & prompt copied! Paste into a new Codex session."
                    feedbackMessage = "Added to Codex and copied starter prompt."
                } else {
                    let models = try await cli.connect { feedbackMessage = "Sign in to Codex in your browser." }
                    try Task.checkCancellation()
                    apiKey = ""
                    planUnmatched = false
                    defaults.set(false, forKey: "PlanUnmatchedRequests")
                    session.stop("")
                    session.codexModels = models
                    session.planner = Planner(codex: cli)
                    feedbackMessage = "Codex connected."
                }
            } catch {
                feedbackIsError = !Task.isCancelled
                feedbackMessage = Task.isCancelled ? "Cancelled." : error.localizedDescription
            }
        }
    }

    private func selectCodexModel(_ name: String) {
        do {
            let cli = try CodexCLI()
            session.stop("")
            session.planner = Planner(codex: cli, model: name)
            feedbackIsError = false
            feedbackMessage = "Ready to use \(name)."
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
        }
    }

    private var hasUnappliedModelChanges: Bool {
        if session.planner?.usesCodex == true { return false }
        let savedEndpoint = ModelSettings.savedEndpoint(defaults)
        let savedModel = defaults.string(forKey: "PlannerModel") ?? ""
        let savedAuto = defaults.bool(forKey: "PlanUnmatchedRequests")
        return selectedAPI != savedAPI ||
            endpoint.trimmingCharacters(in: .whitespacesAndNewlines) != savedEndpoint ||
            modelName.trimmingCharacters(in: .whitespacesAndNewlines) != savedModel ||
            planUnmatched != savedAuto ||
            !apiKey.isEmpty
    }

    private func applyModelSettings() {
        guard let selectedAPI else { return }
        let name = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedKey = KeychainStore.loadPlannerKey(endpoint: address)
        let reuseKey = requiresKey && apiKey.isEmpty && address == ModelSettings.savedEndpoint(defaults)
        let resolvedKey = apiKey.isEmpty ? savedKey : apiKey
        if selectedAPI == .jev && resolvedKey.isEmpty {
            feedbackIsError = true
            feedbackMessage = "Enter your TypeSafe API key."
            return
        }
        do {
            let planner: Planner
            if reuseKey, apiKey.isEmpty, let current = session.planner, current.api == selectedAPI {
                planner = try current.updatingModel(name, api: selectedAPI, endpoint: address, onTiming: Timings.network)
            } else if reuseKey, apiKey.isEmpty, !savedKey.isEmpty {
                planner = try Planner(model: name, api: selectedAPI, endpoint: address,
                                      apiKey: savedKey, onTiming: Timings.network)
            } else {
                planner = try Planner(model: name, api: selectedAPI, endpoint: address,
                                      apiKey: resolvedKey, onTiming: Timings.network)
            }
            defaults.set(name, forKey: "PlannerModel")
            defaults.set(selectedAPI.rawValue, forKey: "PlannerAPI")
            defaults.set(address, forKey: "PlannerEndpoint")
            requiresKey = reuseKey || !resolvedKey.isEmpty
            defaults.set(requiresKey, forKey: "PlannerRequiresKey")
            defaults.set(planUnmatched, forKey: "PlanUnmatchedRequests")
            if !apiKey.isEmpty {
                KeychainStore.savePlannerKey(apiKey, endpoint: address)
            } else if requiresKey, !savedKey.isEmpty {
                KeychainStore.savePlannerKey(savedKey, endpoint: address)
            }
            apiKey = ""
            session.planner = planner
            session.stop("Ready to use \(name).")
            feedbackIsError = false
            feedbackMessage = "Ready to use \(name)."
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
        }
    }

    private func disableModelSettings() {
        if session.planner?.usesChatGPT == true {
            KeychainStore.deleteChatGPTSession()
            defaults.removeObject(forKey: "PlannerAPI")
            defaults.removeObject(forKey: "ChatGPTModel")
            chatGPTAccountEmail = ""
        } else if session.planner?.usesCodex == true {
            defaults.set(false, forKey: "PlanUnmatchedRequests")
        } else {
            KeychainStore.deletePlannerKey(endpoint: ModelSettings.savedEndpoint(defaults))
            for key in ModelSettings.preferenceKeys {
                defaults.removeObject(forKey: key)
            }
            selectedAPI = .chat
            endpoint = ModelAPI.chat.defaultEndpoint
            modelName = ""
            requiresKey = false
        }
        apiKey = ""
        planUnmatched = false
        session.codexModels = []
        session.planner = nil
        session.stop("Model disconnected.")
        feedbackIsError = false
        feedbackMessage = "Model disconnected."
    }
}
