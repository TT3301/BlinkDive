import AppKit
import DiveCore
import SwiftUI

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
        // The grouped form is scrollable and has no reliable intrinsic window size.
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        let size = NSSize(width: 560, height: 580)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "BlinkDive Settings"
        win.contentView = hosting
        win.contentMinSize = NSSize(width: 480, height: 460)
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
        // Drop unapplied edits, including the secure field, when the user closes Settings.
        window = nil
    }
}

@MainActor
private struct SettingsView: View {
    @ObservedObject var preferences: AppPreferences
    @ObservedObject var session: Session
    let onTestModel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedAPI: ModelAPI?
    @State private var endpoint: String
    @State private var modelName: String
    @State private var apiKey = ""
    @State private var planUnmatched: Bool
    @State private var requiresKey: Bool
    @State private var codexTask: Task<Void, Never>?
    @State private var feedbackMessage = ""
    @State private var feedbackIsError = false

    private let defaults = UserDefaults.standard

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
        TabView {
            generalSettings
                .tabItem { Label("General", systemImage: "gearshape") }
            modelSettings
                .tabItem { Label("Models", systemImage: "cpu") }
            connectionSettings
                .tabItem { Label("Connections", systemImage: "link") }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            if !feedbackMessage.isEmpty {
                HStack {
                    Text(feedbackMessage)
                        .foregroundStyle(feedbackIsError ? Color.red : Color.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let codexTask {
                        Button("Cancel") { codexTask.cancel() }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .background(.regularMaterial)
            }
        }
        .onDisappear { codexTask?.cancel() }
        .onChange(of: planUnmatched) { _, enabled in
            if session.planner?.usesCodex == true {
                defaults.set(enabled, forKey: "PlanUnmatchedRequests")
            }
        }
        .padding(.top, 12)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: feedbackMessage)
    }

    private var generalSettings: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $preferences.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Menu Bar Icon", selection: $preferences.menuBarIcon) {
                    ForEach(MenuBarIconStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbolName).tag(style)
                    }
                }
                .pickerStyle(.menu)
            }

            Section("Voice and Commands") {
                Toggle("Confirm before running", isOn: $preferences.confirmBeforeRunning)
                if !preferences.confirmBeforeRunning {
                    Text("Direct commands run immediately. Model plans still ask for confirmation.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Toggle("Guide mode", isOn: $preferences.guideMode)
                if preferences.guideMode {
                    Text("BlinkDive highlights the target and waits. Confirming does not click, type or scroll.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Toggle("Speak Replies", isOn: $preferences.repliesEnabled)
                Picker("Live", selection: $preferences.liveVoice) {
                    ForEach(LiveVoice.allCases) { voice in
                        Text(voice.title).tag(voice)
                    }
                }
                .onChange(of: preferences.liveVoice) { _, voice in
                    if voice == .gemini, session.geminiKey.isEmpty {
                        session.geminiKey = KeychainStore.loadGeminiKey()
                    }
                }
                if preferences.liveVoice == .gemini {
                    SecureField("Gemini API key", text: $session.geminiKey)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: session.geminiKey) { _, key in
                            KeychainStore.saveGeminiKey(key)
                        }
                    Toggle("Share screen context with Gemini", isOn: $preferences.geminiScreenVideo)
                    Text(preferences.geminiScreenVideo
                         ? "While listening, compressed window frames and concise visible text/control metadata can be sent to Google. Turn this off to keep screen content on this Mac."
                         : "The key is stored in the macOS Keychain. Gemini Live sends microphone audio to Google while it is listening. Screen context stays off unless enabled.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("BlinkDive Live listens on this Mac. Speech can stop the next action. Audio is not uploaded.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Keyboard Shortcuts") {
                LabeledContent("Show or Hide", value: "⌃⌥Space")
                LabeledContent("Dictate", value: "⌘D")
                LabeledContent("Confirm", value: "⌘Return")
                LabeledContent("Open Settings", value: "⌘,")
            }
        }
    }

    private var savedAPI: ModelAPI {
        ModelAPI(rawValue: defaults.string(forKey: "PlannerAPI") ?? "") ?? .chat
    }

    private var modelSettings: some View {
        let canConfigure = selectedAPI != nil || session.planner != nil
        let canDisconnect = session.planner?.usesCodex == true ||
            (selectedAPI == savedAPI && (session.planner != nil || requiresKey))
        return Form {
            Section {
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
                            Text("Codex").tag(Optional<ModelAPI>.none)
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
                        Button("Connect Codex") { startCodex(register: false) }
                    }
                }

                if canConfigure {
                    Toggle("Send unmatched commands to the model", isOn: $planUnmatched)
                }

                Text(selectedAPI == .jev
                     ? "Jev selects one visible control per task. It receives your goal and control names."
                     : "Ask sends your question. Tasks may share visible control names.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if canConfigure {
                    HStack(spacing: 10) {
                        if selectedAPI != nil {
                            Button("Apply") { applyModelSettings() }
                                .buttonStyle(.borderedProminent)
                        }
                        if session.planner != nil {
                            Button("Test Model", action: onTestModel)
                                .disabled(hasUnappliedModelChanges)
                                .help(hasUnappliedModelChanges ? "Apply changes before testing" : "Test with sample labels")
                        }
                        Spacer()
                        if canDisconnect {
                            Button("Disconnect", role: .destructive) { disableModelSettings() }
                        }
                    }
                }
            }
        }
        .disabled(codexTask != nil)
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
            Text("Keys are stored in the macOS Keychain and restored the next time you open BlinkDive.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private var connectionSettings: some View {
        Form {
            Section("Codex Tools") {
                Text("Let Codex request desktop actions through BlinkDive. You review each request.")
                Button("Add to Codex") { startCodex(register: true) }
                    .disabled(codexTask != nil)
            }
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
                    feedbackMessage = "Added to Codex. Start a new Codex session."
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
        if session.planner?.usesCodex == true {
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
