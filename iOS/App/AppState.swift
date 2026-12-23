import BlinkDiveMobileCore
import FoundationModels
import Foundation
import SwiftUI

enum AppTab: Hashable {
    case talk
    case browser
    case desktop
    case skills
    case phone
}

struct DesktopCommandEntry: Identifiable, Equatable {
    let id = UUID()
    let command: String
    var response: String
    var status: DesktopCommandStatus
    var receipt: UUID?
    var activityID: String?
    var checking = false

    var canRefresh: Bool { receipt != nil && !status.isFinal }
}

/// Central application coordinator connecting Pairing Protocol v1, Direct OpenAI-compatible HTTPS API,
/// continuous interruptible voice conversation, built-in reviewable WKWebView browser automation,
/// and Dynamic Island Live Activity updates.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    private enum DefaultsKey {
        static let appMode = "blinkdive.app.mode"
        static let mode = "blinkdive.connection.mode"
        static let endpoint = "blinkdive.direct.endpoint"
        static let model = "blinkdive.direct.model"
        static let continuousVoice = "blinkdive.voice.continuous"
        static let speakReplies = "blinkdive.voice.speakReplies"
        static let preferAppleSpeech = "blinkdive.voice.preferAppleSpeech"
        static let iconColor = "blinkdive.ui.iconColor"
        static let christmasSnow = "blinkdive.ui.christmasSnow"
        static let orbTopper = "blinkdive.ui.orbTopper"
    }

    @Published var iconColorIndex: Int = UserDefaults.standard.integer(forKey: DefaultsKey.iconColor) {
        didSet { UserDefaults.standard.set(iconColorIndex, forKey: DefaultsKey.iconColor) }
    }

    @Published var christmasSnow: Bool = UserDefaults.standard.bool(forKey: DefaultsKey.christmasSnow) {
        didSet { UserDefaults.standard.set(christmasSnow, forKey: DefaultsKey.christmasSnow) }
    }

    @Published var orbTopperIndex: Int = UserDefaults.standard.integer(forKey: DefaultsKey.orbTopper) {
        didSet { UserDefaults.standard.set(orbTopperIndex, forKey: DefaultsKey.orbTopper) }
    }

    /// Top-level dual mode switchable in Settings like switching accounts:
    /// `.standalonePhone` (no PC required; Apple AI + optional InstaBox GPU)
    /// vs `.remoteComputer` (Yosei-style live Windows screen + voice + touch control).
    @Published var appMode: BlinkDiveAppMode = {
        BlinkDiveAppMode(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.appMode) ?? "") ?? .standalonePhone
    }() {
        didSet {
            guard oldValue != appMode else { return }
            UserDefaults.standard.set(appMode.rawValue, forKey: DefaultsKey.appMode)
        }
    }

    @Published var preferAppleSpeech: Bool = {
        UserDefaults.standard.object(forKey: DefaultsKey.preferAppleSpeech) as? Bool ?? true
    }() {
        didSet {
            UserDefaults.standard.set(preferAppleSpeech, forKey: DefaultsKey.preferAppleSpeech)
            speechController.preferAppleSpeech = preferAppleSpeech
        }
    }

    @Published var selectedTab: AppTab = .talk {
        didSet {
            guard oldValue == .browser, selectedTab != .browser else { return }
            if isListeningForBrowser {
                preservePendingInput()
                stopAllVoiceAndActions()
            } else if isExecutingBrowser || isPlanningBrowser {
                cancelPendingBrowserPlan()
            }
        }
    }
    @Published var showSettings: Bool = false
    @Published var showQRScanner = false
    @Published var showTaskSetup = false {
        didSet { if !showTaskSetup { setupError = nil } }
    }
    @Published private(set) var setupError: String?
    private var readyVoiceTabs: Set<AppTab> = []
    private(set) var isListeningForBrowser = false
    @Published private(set) var voiceTaskActive = false
    @Published var language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "blinkdive.language") ?? "") ?? .english {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: "blinkdive.language")
            readyVoiceTabs.removeAll()
            setupError = nil
            releasePreparedSession()
            if isPlanningBrowser { cancelPendingBrowserPlan() }
            if voiceTaskActive || voiceEngine.phase == .thinking {
                preservePendingInput()
                stopAllVoiceAndActions()
            }
        }
    }
    let phone = PhoneTasks()
    private var phoneDictation = false
    @Published private(set) var liveStep = ""
    @Published private(set) var needsControlSetup = false
    @Published var handsFreeNavigation = UserDefaults.standard.object(forKey: "blinkdive.live.navigate") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(handsFreeNavigation, forKey: "blinkdive.live.navigate")
            if !handsFreeNavigation { stopAllVoiceAndActions() }
        }
    }
    #if targetEnvironment(simulator)
    private let liveTest = ProcessInfo.processInfo.environment["BLINK_LIVE_CHANNEL"] != nil
    private var testTurns = ["打开设置", "滑到通用", "点开本机", "我要看一下序列号"]
    #endif
    @Published var liveLanguage = LiveLanguage(rawValue: UserDefaults.standard.string(forKey: "blinkdive.live.locale") ?? "") ?? .interface {
        didSet {
            guard oldValue != liveLanguage else { return }
            UserDefaults.standard.set(liveLanguage.rawValue, forKey: "blinkdive.live.locale")
            setupError = nil
            readyVoiceTabs.removeAll()
            resetAssistant(keepingHistory: true)
        }
    }
    @Published var blinkLive = UserDefaults.standard.object(forKey: "blinkdive.live.enabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(blinkLive, forKey: "blinkdive.live.enabled")
            if voiceTaskActive { preservePendingInput(); stopAllVoiceAndActions() }
        }
    }
    var voiceLocale: Locale { liveLanguage.locale(interface: language) }
    func localized(_ key: String) -> String {
        let language = self.language.locale().language
        guard language.languageCode?.identifier == "zh" else { return key }
        let code = language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
        guard let url = Bundle.main.url(forResource: code, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    private var assistantPrompt: String {
        DirectAPIConfig.defaultSystemPrompt + " " + liveLanguage.instruction(interface: language)
    }
    @Published var draft = ""
    @Published private(set) var phoneAction: PhoneAction?
    @Published var skills = UserDefaults.standard.stringArray(forKey: "blinkdive.skills") ?? [] {
        didSet { UserDefaults.standard.set(skills, forKey: "blinkdive.skills") }
    }

    func toggleSkill(_ request: String) {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let index = skills.firstIndex(of: text) {
            skills.remove(at: index)
        } else {
            skills.insert(text, at: 0)
        }
    }

    func recordPhoneReceipt(_ id: UUID, status: String, evidence: String, failed: Bool) {
        let message = localized(status) + (evidence.isEmpty ? "" : "\n" + evidence)
        voiceEngine.recordLocalReceipt(for: id, text: message, badge: localized("iPhone tasks"), failed: failed)
    }

    func openPhoneAction() {
        guard let action = phoneAction, let url = action.url else { return }
        dismissPhoneAction()
        switch action {
        case .search:
            cancelPendingBrowserPlan()
            browserController.load(urlString: url.absoluteString)
            selectedTab = .browser
        case .maps, .shortcut:
            let generation = voiceEngine.activeGeneration
            Task {
                guard !(await UIApplication.shared.open(url)), generation == voiceEngine.activeGeneration else { return }
                voiceEngine.receiveError(localized("Couldn’t open the app. Check that it’s installed."), generation: generation)
                if draft.isEmpty { draft = voiceEngine.messages.dropLast().last?.text ?? "" }
            }
        }
    }

    func editPhoneAction() {
        guard phoneAction != nil, draft.isEmpty, let request = voiceEngine.messages.last,
              request.role == .user else { return }
        dismissPhoneAction()
        draft = request.text
    }

    func dismissPhoneAction() {
        phoneAction = nil
        liveActivity.end(only: .talk)
    }

    // MARK: - Pairing
    @Published var connectionMode: ConnectionMode {
        didSet {
            guard oldValue != connectionMode else { return }
            resetAssistant()
            UserDefaults.standard.set(connectionMode.rawValue, forKey: DefaultsKey.mode)
        }
    }
    @Published private(set) var pairedPayload: PairingPayload?
    @Published var pairingStatusBanner: String?
    private var pairedClient: PinnedDesktopClient?
    @Published private(set) var offline = false
    @Published private(set) var checking = false

    // MARK: - Direct OpenAI-Compatible HTTPS API
    @Published var directConfig: DirectAPIConfig {
        didSet {
            guard oldValue != directConfig else { return }
            if connectionMode == .directAPI { resetAssistant(keepingHistory: true) }
            if oldValue.endpoint != directConfig.endpoint {
                directAPIKey = KeychainStore.loadAPIKey(for: try? directConfig.validatedURL())
            }
            UserDefaults.standard.set(directConfig.endpoint, forKey: DefaultsKey.endpoint)
            UserDefaults.standard.set(directConfig.model, forKey: DefaultsKey.model)
        }
    }
    @Published var directAPIKey: String {
        didSet {
            if oldValue != directAPIKey {
                if connectionMode == .directAPI { resetAssistant(keepingHistory: true) }
                let url = try? directConfig.validatedURL()
                if KeychainStore.loadAPIKey(for: url) != directAPIKey {
                    KeychainStore.saveAPIKey(directAPIKey, for: url)
                }
            }
        }
    }

    // MARK: - Voice & Conversation
    @Published var continuousListening: Bool {
        didSet {
            UserDefaults.standard.set(continuousListening, forKey: DefaultsKey.continuousVoice)
            voiceEngine.setContinuousListening(continuousListening)
        }
    }
    @Published var speakReplies: Bool {
        didSet { UserDefaults.standard.set(speakReplies, forKey: DefaultsKey.speakReplies) }
    }
    @Published private(set) var voiceEngine: VoiceTurnEngine
    private(set) lazy var speechController: SpeechController = {
        let controller = SpeechController()
        controller.preferAppleSpeech = preferAppleSpeech
        wireSpeechCallbacks(controller)
        return controller
    }()
    @Published private(set) var partialAnswer = ""
    private var preparedSession: AnyObject?
    let liveActivity = LiveActivityManager()
    private var inFlightTask: Task<Void, Never>?

    // MARK: - Built-in Browser Automation
    let browserController = BrowserController()
    @Published var browserGoalText: String = ""
    @Published var isPlanningBrowser: Bool = false
    @Published var isExecutingBrowser: Bool = false
    @Published private(set) var pendingBrowserPlan: BrowserActionPlan?
    @Published private(set) var browserReviewID = UUID()
    @Published private(set) var browserStep = 0
    @Published var browserStatusMessage: String?
    @Published var browserErrorMessage: String?
    @Published private(set) var browserClarification: PairingExchange?
    private var pendingBrowserDocToken: String = ""
    private var pendingBrowserPageURL: String = ""
    private var browserPlanTask: Task<Void, Never>?
    private var browserExecutionTask: Task<Void, Never>?

    // MARK: - Desktop Remote (Yosei-Style Live Windows Screen & Voice)
    @Published var desktopCommandText: String = ""
    @Published var isSendingDesktopCommand: Bool = false
    @Published private(set) var desktopHistory: [DesktopCommandEntry] = []
    @Published private(set) var remoteScreenImageData: Data?
    @Published private(set) var remoteScreenSize: CGSize = CGSize(width: 1280, height: 720)
    @Published private(set) var remoteWindowTitle: String = ""
    @Published private(set) var remoteMachineName: String = ""
    @Published private(set) var remoteLatencyMs: Int?
    @Published private(set) var isStreamingRemoteScreen: Bool = false
    @Published private(set) var remoteTouchFeedback: String?
    @Published private(set) var isListeningForPC: Bool = false
    private var remoteStreamTask: Task<Void, Never>?
    private var remoteFeedbackTask: Task<Void, Never>?

    init() {
        let savedMode = UserDefaults.standard.string(forKey: DefaultsKey.mode)
            .flatMap(ConnectionMode.init(rawValue:)) ?? .onDevice
        let savedEndpoint = UserDefaults.standard.string(forKey: DefaultsKey.endpoint) ?? DirectAPIConfig.defaultEndpoint
        let savedModel = UserDefaults.standard.string(forKey: DefaultsKey.model) ?? DirectAPIConfig.defaultModel
        let savedContinuous = UserDefaults.standard.object(forKey: DefaultsKey.continuousVoice) as? Bool ?? true
        let savedSpeak = UserDefaults.standard.object(forKey: DefaultsKey.speakReplies) as? Bool ?? true

        self.connectionMode = savedMode == .pairedPC ? .onDevice : savedMode
        let config = DirectAPIConfig(endpoint: savedEndpoint, model: savedModel)
        self.directConfig = config
        self.directAPIKey = KeychainStore.loadAPIKey(for: try? config.validatedURL())
        self.continuousListening = savedContinuous
        self.speakReplies = savedSpeak
        self.voiceEngine = VoiceTurnEngine(continuousListening: savedContinuous)
        browserController.onPageChange = { [weak self] in self?.browserPageChanged() }
    }

    /// Switch seamlessly between Standalone iPhone mode and Remote Computer (Windows) mode.
    func switchAppMode(_ next: BlinkDiveAppMode) {
        guard appMode != next else { return }
        stopAllVoiceAndActions()
        stopRemoteScreenStream()
        appMode = next
        switch next {
        case .standalonePhone:
            if connectionMode == .pairedPC {
                connectionMode = .onDevice
            }
            if selectedTab == .desktop {
                selectedTab = .talk
            }
        case .remoteComputer:
            selectedTab = .desktop
            if isPaired {
                connectionMode = .pairedPC
                startRemoteScreenStream()
            }
        }
    }

    /// Configure Direct API mode for a curated InstaBox GPU preset (e.g. RTX 5090 Qwen3-VL).
    func applyInstaBoxPreset(_ preset: InstaBoxModelPreset, endpoint: String? = nil) {
        connectionMode = .directAPI
        if let endpoint, !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            directConfig.endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        directConfig.model = preset.modelID
    }

    var isPaired: Bool {
        !offline && pairedPayload != nil && pairedClient?.isDisconnected == false
    }

    var connectionBadgeTitle: String {
        switch connectionMode {
        case .pairedPC:
            if let payload = pairedPayload, isPaired {
                return "PC \(payload.host)"
            }
            return offline ? "Offline" : "Connect"
        case .onDevice:
            return "On iPhone"
        case .directAPI:
            return directConfig.model.isEmpty ? "Direct API" : directConfig.model
        }
    }

    var onDeviceAvailable: Bool {
        if #available(iOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        return false
    }

    var isReadyForQuestions: Bool {
        switch connectionMode {
        case .pairedPC:
            return isPaired
        case .onDevice:
            return onDeviceAvailable
        case .directAPI:
            return (try? DirectOpenAIClient(config: directConfig, apiKey: directAPIKey)) != nil
        }
    }

    // MARK: - Deep Links (Dynamic Island / App Intents)

    func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "blinkdive" else { return }
        switch url.host?.lowercased() {
        case "voice":
            switchAppMode(.standalonePhone)
            selectedTab = .talk
        case "phone":
            switchAppMode(.standalonePhone)
            selectedTab = .phone
        case "task":
            if appMode == .remoteComputer && isPaired {
                selectedTab = .desktop
                return
            }
            if phone.running || phone.busy || phone.review != nil { selectedTab = .phone; return }
            selectedTab = isListeningForBrowser || pendingBrowserPlan != nil || isPlanningBrowser ? .browser : .talk
        case "browser":
            switchAppMode(.standalonePhone)
            selectedTab = .browser
        case "desktop":
            switchAppMode(.remoteComputer)
            selectedTab = .desktop
        default:
            break
        }
    }

    // MARK: - Pairing Protocol v1

    func connect(_ payload: PairingPayload) async throws {
        guard UIApplication.shared.applicationState == .active, !isSendingDesktopCommand else {
            throw CancellationError()
        }
        let candidate = try PinnedDesktopClient(payload: payload)
        try await candidate.verifyConnection()
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active, !isSendingDesktopCommand else {
            throw CancellationError()
        }
        liveActivity.end(only: .desktop)
        if connectionMode == .pairedPC { resetAssistant() }
        pairedClient?.disconnect()
        desktopHistory.removeAll()
        desktopCommandText = ""
        pairedClient = candidate
        pairedPayload = payload
        offline = false
        pairingStatusBanner = nil
        remoteScreenImageData = nil
        remoteWindowTitle = ""
        remoteMachineName = ""
        remoteLatencyMs = nil
        connectionMode = .pairedPC
        appMode = .remoteComputer
        selectedTab = .desktop
        startRemoteScreenStream()
    }

    func refreshConnection() async {
        guard let client = pairedClient, !checking else { return }
        checking = true
        defer { checking = false }
        do {
            try await client.verifyConnection()
            guard !Task.isCancelled, client === pairedClient else { return }
            offline = false
            pairingStatusBanner = nil
        } catch {
            guard !Task.isCancelled, client === pairedClient else { return }
            handleBackendError(error)
            if pairedClient === client && !offline {
                offline = true
                pairingStatusBanner = "Couldn’t verify the connection. Try again."
            }
        }
    }

    func disconnectPC(reason: String? = nil) {
        stopRemoteScreenStream()
        isListeningForPC = false
        pairedClient?.disconnect()
        pairedClient = nil
        pairedPayload = nil
        offline = false
        pairingStatusBanner = reason
        remoteScreenImageData = nil
        remoteWindowTitle = ""
        remoteMachineName = ""
        remoteLatencyMs = nil
        remoteTouchFeedback = nil
        if connectionMode == .pairedPC { connectionMode = .onDevice }
        if liveActivity.isDesktop { liveActivity.end() }
        if appMode == .standalonePhone && selectedTab == .desktop { selectedTab = .talk }
        desktopCommandText = ""
        desktopHistory.removeAll()
    }

    private func resetAssistant(keepingHistory: Bool = false) {
        dismissBrowserQuestion()
        preservePendingInput()
        if draft.isEmpty, let question = voiceEngine.failedQuestion { draft = question }
        releasePreparedSession()
        cancelPendingBrowserPlan()
        phoneAction = nil
        runVoiceActions(voiceEngine.clearConversation(keepingHistory: keepingHistory))
    }

    // MARK: - Voice & Chat

    func enterBackground() {
        stopRemoteScreenStream()
        #if targetEnvironment(simulator)
        if liveTest && voiceTaskActive { return }
        #endif
        if phone.running { return }
        if liveActivity.isDesktop { return }
        if voiceTaskActive && !isListeningForBrowser && speechController.hasActiveInput { return }
        preservePendingInput()
        if isExecutingBrowser || (phoneAction == nil && pendingBrowserPlan == nil) { stopAllVoiceAndActions() }
    }

    func startVoiceTask(inBrowser: Bool) {
        guard UIApplication.shared.applicationState == .active, !voiceTaskActive, !phone.running else { return }
        if inBrowser && browserController.pageUnavailable {
            showTaskSetup = false
            return
        }
        showTaskSetup = false
        liveActivity.end()
        needsControlSetup = false
        phoneDictation = selectedTab == .phone && !inBrowser
        speechController.liveEnabled = blinkLive && !inBrowser
        selectedTab = inBrowser ? .browser : .talk
        isListeningForBrowser = inBrowser
        cancelPendingBrowserPlan()
        voiceTaskActive = true
        phoneAction = nil
        syncLiveActivity(phaseOverride: .listening, headline: "BlinkDive Live", detail: "Preparing microphone…")
        runVoiceActions(voiceEngine.startOrInterrupt())
    }

    func startFromHome() {
        #if targetEnvironment(simulator)
        if liveTest { startVoiceTask(inBrowser: false); return }
        #endif
        if phone.device.canNavigate && blinkLive {
            startVoiceTask(inBrowser: false)
        } else {
            toggleOrInterruptVoice()
        }
    }

    var islandTurn: String { "\(voiceEngine.activeGeneration)-\(voiceEngine.phase.rawValue)" }

    func interruptFromIsland(_ token: String) {
        guard voiceTaskActive, !isListeningForBrowser, token == islandTurn else { return }
        switch voiceEngine.phase {
        case .listening:
            guard !voiceEngine.liveTranscript.isEmpty else { return }
            speechController.onFinalUtterance?(voiceEngine.liveTranscript)
        case .speaking, .thinking, .running: toggleOrInterruptVoice()
        default: break
        }
    }

    func stopFromIsland() {
        // The owner is fixed for the life of an activity ID. A saved phone
        // review must survive Stop on an unrelated voice/browser session.
        guard let owner = liveActivity.surface else { return }
        switch owner {
        case .desktop: break // Dismissal is not remote cancellation.
        case .phone:
            if phone.busy || phone.review != nil { phone.stop() }
        case .browser:
            if isListeningForBrowser { stopAllVoiceAndActions() }
            else { cancelPendingBrowserPlan() }
        case .talk: stopAllVoiceAndActions()
        }
        liveActivity.end(only: owner)
    }

    func toggleOrInterruptVoice() {
        if voiceTaskActive {
            if isListeningForBrowser {
                finishBrowserDictation(voiceEngine.liveTranscript)
            } else {
                runVoiceActions(voiceEngine.startOrInterrupt())
            }
        } else if readyVoiceTabs.contains(selectedTab) {
            startVoiceTask(inBrowser: selectedTab == .browser)
        } else {
            showTaskSetup = true
        }
    }

    func stopAllVoiceAndActions() {
        if phone.running { phone.stop() }
        phoneDictation = false
        phoneAction = nil
        let actions = voiceEngine.stopAll(partialAnswer: partialAnswer, interruptedBadge: localized("Stopped"))
        runVoiceActions(actions)
        cancelPendingBrowserPlan()
    }

    @discardableResult
    func sendTypedMessage(_ text: String) -> Bool {
        guard !phone.running else { selectedTab = .phone; return false }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        phoneDictation = false
        finishVoiceTask()
        liveActivity.end()
        cancelPendingBrowserPlan()
        if phoneAction != nil { dismissPhoneAction() }
        let actions = voiceEngine.submitTyped(text, modeBadge: localized(connectionBadgeTitle))
        runVoiceActions(actions)
        return true
    }

    func retryFailedQuestion() {
        guard voiceEngine.failedQuestion != nil, !voiceTaskActive, !phone.running else { return }
        cancelPendingBrowserPlan()
        liveActivity.end()
        runVoiceActions(voiceEngine.retryFailedQuestion())
    }

    func clearChat() {
        phoneAction = nil
        let actions = voiceEngine.clearConversation()
        runVoiceActions(actions)
        liveActivity.end(only: .talk)
    }

    private func finishVoiceTask() {
        guard voiceTaskActive else { return }
        let surface: ActivitySurface = isListeningForPC ? .desktop : (isListeningForBrowser ? .browser : .talk)
        phone.device.closeLive()
        liveStep = ""
        voiceTaskActive = false
        isListeningForBrowser = false
        isListeningForPC = false
        speechController.stopListening()
        liveActivity.end(only: surface)
    }

    private func preservePendingInput() {
        if voiceEngine.phase == .thinking, draft.isEmpty, let last = voiceEngine.messages.last, last.role == .user {
            draft = last.text
        }
        guard voiceEngine.phase == .listening, !voiceEngine.liveTranscript.isEmpty else { return }
        if isListeningForBrowser {
            if browserGoalText.isEmpty { browserGoalText = voiceEngine.liveTranscript }
        } else if draft.isEmpty {
            draft = voiceEngine.liveTranscript
        }
    }

    private func finishBrowserDictation(_ text: String) {
        runVoiceActions(voiceEngine.stopAll())
        guard !text.isEmpty else { return }
        browserGoalText = text
        planBrowserGoal()
    }

    private func wireSpeechCallbacks(_ speechController: SpeechController) {
        speechController.onBargeIn = { [weak self] in
            guard let self, self.voiceTaskActive, self.blinkLive, !self.isListeningForBrowser,
                  self.voiceEngine.phase == .thinking || self.voiceEngine.phase == .speaking || self.voiceEngine.phase == .running else { return }
            self.runVoiceActions(self.voiceEngine.bargeIn())
        }
        speechController.onInterruption = { [weak self] in
            guard let self, self.voiceTaskActive else { return }
            self.preservePendingInput()
            self.stopAllVoiceAndActions()
        }
        speechController.onListening = { [weak self] in
            guard let self, self.voiceTaskActive else { return }
            self.readyVoiceTabs.insert(self.isListeningForBrowser ? .browser : .talk)
            self.syncLiveActivity(headline: "Listening", detail: "Speak now")
        }
        speechController.onFailure = { [weak self] message in
            guard let self, self.voiceTaskActive else { return }
            let target: AppTab = self.isListeningForBrowser ? .browser : .talk
            self.preservePendingInput()
            self.readyVoiceTabs.remove(target)
            self.stopAllVoiceAndActions()
            if self.selectedTab == target && UIApplication.shared.applicationState != .background {
                self.setupError = self.localized(message)
                self.showTaskSetup = true
            } else if target == .browser {
                self.browserErrorMessage = self.localized(message)
            } else {
                self.voiceEngine.receiveError(self.localized(message), generation: self.voiceEngine.activeGeneration)
            }
        }
        speechController.onPartialTranscript = { [weak self] transcript in
            guard let self else { return }
            guard transcript != self.voiceEngine.liveTranscript else { return }
            let hadWords = !self.voiceEngine.liveTranscript.isEmpty
            self.voiceEngine.updatePartialTranscript(transcript)
            guard self.voiceEngine.phase == .listening, !self.isListeningForBrowser else { return }
            // Only show a known label, never a dictation or identifier.
            var label = ""
            if self.handsFreeNavigation, self.blinkLive,
               let route = LiveNavigation.parse(transcript), !route.destination.isField {
                label = route.destination.title(self.language.locale())
            }
            if self.liveStep != label || hadWords != !transcript.isEmpty {
                self.liveStep = label
                self.syncLiveActivity(headline: "Listening", detail: label.isEmpty ? "Speak now" : label)
            }
        }
        speechController.onFinalUtterance = { [weak self] text in
            guard let self, self.voiceTaskActive, self.voiceEngine.phase == .listening else { return }
            if self.isListeningForPC {
                self.finishRemotePCDictation(text)
                return
            }
            if self.isListeningForBrowser {
                self.finishBrowserDictation(text)
                return
            }
            let actions = self.voiceEngine.finishUtterance(text, modeBadge: self.localized(self.connectionBadgeTitle))
            self.runVoiceActions(actions)
        }
        speechController.onSpokenStop = { [weak self] in
            guard let self, self.voiceTaskActive, self.voiceEngine.phase == .listening else { return }
            self.stopAllVoiceAndActions()
        }
        speechController.onFinishedSpeaking = { [weak self] gen in
            guard let self else { return }
            let actions = self.voiceEngine.didFinishSpeaking(generation: gen)
            self.runVoiceActions(actions)
        }
    }

    // Live uses the existing BlinkDive microphone and interruption gate.
    // Only a local, whitelisted path can bypass the ordinary review page.
    private func runNavigation(_ route: LiveNavigation, generation: UInt64) {
        guard voiceEngine.beginLocalRun(generation: generation) else { return }
        phoneDictation = false
        let plan = route.plan
        let device = phone.device
        needsControlSetup = !device.canNavigate
        updateNavigation(route, index: 0)
        inFlightTask?.cancel()
        inFlightTask = Task { [weak self] in
            guard let self, generation == voiceEngine.activeGeneration, !Task.isCancelled else { return }
            var answer: (speech: String, history: String)?
            do {
                guard device.canNavigate, UIApplication.shared.isProtectedDataAvailable else { throw PhoneIssue.disconnected }
                let receipt = try await device.execute(plan, navigation: route) { [weak self] index in
                    guard let self, generation == self.voiceEngine.activeGeneration, self.voiceEngine.phase == .running else { return }
                    self.updateNavigation(route, index: index)
                }
                if UIApplication.shared.isProtectedDataAvailable {
                    answer = route.reply(receipt, locale: voiceLocale)
                }
            } catch {
                // The failure is spoken below. Never send this utterance or its
                // evidence to the fallback chat provider and never retry taps.
            }
            guard !Task.isCancelled, generation == voiceEngine.activeGeneration, voiceEngine.phase == .running else { return }
            inFlightTask = nil
            liveStep = ""
            let failed = answer == nil
            let zh = voiceLocale.language.languageCode?.identifier == "zh"
            if failed {
                needsControlSetup = !device.canNavigate
                let reason = needsControlSetup ? (zh ? "请先在控制环境中验证这台手机。" : "Verify this iPhone in Device setup first.") :
                    DeviceSetup.explanation(device.failure, chinese: zh)
                answer = (reason, reason)
            }
            guard let answer else { return }
            let actions = voiceEngine.finishLocalRun(history: answer.history, speech: answer.speech,
                generation: generation, speak: speakReplies, failed: failed)
            runVoiceActions(actions)
        }
    }

    private func updateNavigation(_ route: LiveNavigation, index: Int) {
        liveStep = route.progress(index, locale: language.locale())
        syncLiveActivity(phaseOverride: .running, headline: "BlinkDive Live", detail: liveStep,
                         stepIndex: index + 1, totalSteps: route.plan.steps.count)
    }

    private func runVoiceActions(_ actions: [VoiceTurnEngine.Action]) {
        for action in actions {
            switch action {
            case .startListening:
                liveStep = ""
                #if targetEnvironment(simulator)
                if liveTest {
                    // Drive the real turn engine with deterministic ASR finals
                    // only in Xcode UI tests. All external actions are real.
                    speechController.onListening?()
                    if testTurns.isEmpty { stopAllVoiceAndActions(); return }
                    let command = testTurns.removeFirst()
                    Task { @MainActor in
                        await Task.yield()
                        self.speechController.onFinalUtterance?(command)
                    }
                    continue
                }
                #endif
                speechController.startListening(locale: voiceLocale)
                prepareForQuestion()
            case .stopListening:
                speechController.stopListening(keepingInput: voiceTaskActive && voiceEngine.phase == .thinking)
            case .stopSpeaking:
                speechController.stopSpeaking()
            case .cancelInFlightRequest:
                phone.device.closeLive()
                liveStep = ""
                inFlightTask?.cancel()
                inFlightTask = nil
                partialAnswer = ""
            case .submitPrompt(let text, let previous, let generation):
                liveStep = ""
                if voiceEngine.isVoiceTurn, blinkLive, handsFreeNavigation,
                   let route = LiveNavigation.parse(text) {
                    runNavigation(route, generation: generation)
                    continue
                }
                // An identifier request may never fall through to a model.
                if LiveNavigation.mentionsSerial(text) {
                    voiceEngine.awaitLocalReview()
                    finishVoiceTask()
                    if let request = voiceEngine.messages.last?.id {
                        voiceEngine.recordLocalReceipt(for: request, text: localized("Ask for the serial number with BlinkDive Live."),
                                                       badge: "BlinkDive", failed: true)
                    }
                    continue
                }
                let requested = PhonePlan.stripped(text)
                if phoneDictation || requested != nil || PersonalRequest.reminder(text) != nil || PhonePlan.local(text) != nil {
                    phoneDictation = false
                    voiceEngine.awaitLocalReview()
                    finishVoiceTask()
                    selectedTab = .phone
                    phone.prepare(requested ?? text, requestID: voiceEngine.messages.last?.id)
                    updatePhoneReview()
                    continue
                }
                phoneAction = PhoneAction(text)
                if phoneAction != nil {
                    voiceEngine.awaitLocalReview()
                    phone.device.closeLive()
                    voiceTaskActive = false
                    speechController.stopListening()
                    syncLiveActivity(phaseOverride: .reviewing, headline: "Ready to review",
                                     detail: "Open BlinkDive to confirm.", requiresApproval: true)
                    continue
                }
                if voiceEngine.isVoiceTurn { syncLiveActivity(headline: "Thinking", detail: "Working on your request") }
                inFlightTask?.cancel()
                inFlightTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let answer = try await self.askBackend(question: text, previous: previous) { [weak self] partial in
                            guard let self, !Task.isCancelled, generation == self.voiceEngine.activeGeneration else { return }
                            self.partialAnswer = partial
                        }
                        guard !Task.isCancelled, generation == self.voiceEngine.activeGeneration else { return }
                        self.partialAnswer = ""
                        let nextActions = self.voiceEngine.receiveAnswer(
                            answer,
                            forQuestion: text,
                            generation: generation,
                            speakReplies: self.speakReplies && self.voiceEngine.isVoiceTurn,
                            modeBadge: self.connectionBadgeTitle
                        )
                        self.runVoiceActions(nextActions)
                    } catch {
                        guard !Task.isCancelled, generation == self.voiceEngine.activeGeneration else { return }
                        self.partialAnswer = ""
                        if self.voiceTaskActive && self.blinkLive && self.continuousListening {
                            let notice = self.voiceLocale.language.languageCode?.identifier == "zh"
                                ? "暂时无法回答。你可以继续说手机指令。"
                                : "I couldn't answer that. I'm still listening for phone commands."
                            let resume = self.voiceEngine.recoverLiveQuestion(generation: generation,
                                message: notice, speak: self.speakReplies)
                            if !resume.isEmpty {
                                self.runVoiceActions(resume)
                                return
                            }
                        }
                        self.finishVoiceTask()
                        self.voiceEngine.receiveError(self.localized(error.localizedDescription), generation: generation)
                        self.liveActivity.end(only: .talk)
                    }
                }
            case .speak(let text, let generation):
                syncLiveActivity(headline: "Speaking", detail: "Tap Stop to end the task.")
                #if targetEnvironment(simulator)
                if liveTest {
                    speechController.onFinishedSpeaking?(generation)
                    continue
                }
                #endif
                speechController.speak(text, generation: generation)
            }
        }
        if voiceEngine.phase == .idle {
            finishVoiceTask()
            if phoneAction == nil { liveActivity.end(only: .talk) }
        }
    }

    func updatePhoneReview() {
        if phone.review != nil {
            syncLiveActivity(surface: .phone, phaseOverride: .reviewing, headline: "Ready to review",
                             detail: "Open BlinkDive to confirm.", requiresApproval: true)
        } else if phone.busy {
            syncLiveActivity(surface: .phone, phaseOverride: .thinking, headline: "iPhone tasks",
                             detail: "Planning on this iPhone…")
        } else {
            liveActivity.end(only: .phone)
        }
    }

    // MARK: - Assistant

    func prepareForQuestion() {
        guard #available(iOS 26.0, *), connectionMode == .onDevice, preparedSession == nil,
              onDeviceAvailable else { return }
        let session = LanguageModelSession(instructions: assistantPrompt)
        preparedSession = session
        session.prewarm()
    }

    func releasePreparedSession() {
        preparedSession = nil
    }

    func askBackend(
        question: String,
        previous: PairingExchange?,
        onPartial: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        switch connectionMode {
        case .pairedPC:
            guard let client = pairedClient, !client.isDisconnected else {
                throw PairingError.notPaired
            }
            do {
                let result = try await client.ask(question: question, previous: previous)
                guard client === pairedClient else { throw CancellationError() }
                return result
            } catch {
                guard client === pairedClient, !Task.isCancelled else { throw CancellationError() }
                handleBackendError(error)
                throw error
            }
        case .onDevice:
            guard #available(iOS 26.0, *), onDeviceAvailable else {
                throw OnDeviceError.unavailable
            }
            let session = preparedSession as? LanguageModelSession
                ?? LanguageModelSession(instructions: assistantPrompt)
            preparedSession = nil
            let context = previous.map { "Previous question: \($0.question)\nReply: \($0.answer)\n" } ?? ""
            guard let onPartial else {
                return try await Self.nonemptyReply(session.respond(to: context + question).content)
            }
            var answer = ""
            var nextUpdate = ContinuousClock.now
            for try await snapshot in session.streamResponse(to: context + question) {
                try Task.checkCancellation()
                answer = snapshot.content
                if ContinuousClock.now >= nextUpdate {
                    onPartial(answer)
                    nextUpdate = .now + .milliseconds(50)
                }
            }
            return try Self.nonemptyReply(answer)
        case .directAPI:
            let client = try DirectOpenAIClient(config: directConfig, apiKey: directAPIKey)
            return try await client.ask(question: question, previous: previous, systemOverride: assistantPrompt, onPartial: onPartial)
        }
    }

    private static func nonemptyReply(_ answer: String) throws -> String {
        try Task.checkCancellation()
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OnDeviceError.emptyReply }
        return text
    }

    func testDirectAPIConnection() async -> Result<String, Error> {
        do {
            let client = try DirectOpenAIClient(config: directConfig, apiKey: directAPIKey)
            let reply = try await client.ask(question: "Reply with OK in one word.", previous: nil)
            return .success(reply)
        } catch {
            return .failure(error)
        }
    }

    private func handleBackendError(_ error: Error) {
        guard let failure = error as? PairingError else { return }
        if failure.shouldDisconnectSession {
            disconnectPC(reason: "Pairing ended. Scan the code on your computer again.")
        } else if case .transportError = failure {
            offline = true
            pairingStatusBanner = "Check that your PC is awake and on the same Wi-Fi network."
        }
    }

    // MARK: - Built-in Browser Automation (Review & Confirm)

    private func browserPageChanged() {
        guard !isExecutingBrowser else { return }
        if isListeningForBrowser {
            preservePendingInput()
            stopAllVoiceAndActions()
        }
        cancelPendingBrowserPlan()
        dismissBrowserQuestion()
        browserStatusMessage = nil
        browserErrorMessage = nil
    }

    func dismissBrowserQuestion() {
        guard let clarification = browserClarification else { return }
        if browserGoalText.isEmpty { browserGoalText = clarification.question }
        browserClarification = nil
    }

    func planBrowserGoal() {
        let goal = browserGoalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard selectedTab == .browser, UIApplication.shared.applicationState == .active,
              !voiceTaskActive, !phone.running, !goal.isEmpty, !browserController.pageUnavailable,
              !isPlanningBrowser, !isExecutingBrowser, pendingBrowserPlan == nil else { return }
        let clarification = browserClarification
        if phoneAction != nil { dismissPhoneAction() }
        if voiceEngine.phase != .idle { runVoiceActions(voiceEngine.stopAll()) }
        liveActivity.end()
        browserPlanTask?.cancel()
        browserExecutionTask?.cancel()
        browserErrorMessage = nil
        browserStatusMessage = nil
        pendingBrowserPlan = nil
        pendingBrowserDocToken = ""
        pendingBrowserPageURL = ""
        isPlanningBrowser = true

        browserPlanTask = Task {
            defer {
                if !Task.isCancelled {
                    isPlanningBrowser = false
                    browserPlanTask = nil
                }
            }
            do {
                let local = clarification == nil ? BrowserAgentPlanner.localPlan(for: goal) : nil
                let snapshot = try await browserController.inspectDOM(includeControls: local == nil)
                try Task.checkCancellation()
                let plan: BrowserActionPlan
                if let local {
                    plan = local
                } else if clarification == nil,
                          let tap = try BrowserAgentPlanner.localTap(for: goal, elements: snapshot.elements) {
                    plan = tap
                } else {
                    let prompt = try BrowserAgentPlanner.buildPlanningPrompt(
                        goal: goal,
                        pageTitle: browserController.pageTitle,
                        pageURL: snapshot.pageURL,
                        elements: snapshot.elements
                    )
                    syncLiveActivity(surface: .browser, phaseOverride: .thinking,
                                     headline: "Planning browser steps", detail: "Working on your request")
                    let response = try await askBackend(question: prompt, previous: clarification)
                    try Task.checkCancellation()
                    plan = try BrowserAgentPlanner.parseAndValidate(rawResponse: response, elements: snapshot.elements)
                }
                if let question = plan.question {
                    let request = clarification.map {
                        "\($0.question)\nAssistant: \($0.answer)\nUser: \(goal)"
                    } ?? goal
                    guard request.utf16.count <= PairingPayload.maxAskQuestionUTF16 else {
                        throw BrowserPlanError.goalTooLong
                    }
                    browserClarification = PairingExchange(question: request, answer: question)
                    browserGoalText = ""
                    liveActivity.end(only: .browser)
                    return
                }
                let highlightIDs = plan.steps.compactMap(\.targetElementID)
                if !highlightIDs.isEmpty {
                    await browserController.highlightElements(ids: highlightIDs)
                    try Task.checkCancellation()
                }
                if let clarification {
                    browserGoalText = clarification.question + "\n" + goal
                    browserClarification = nil
                }
                pendingBrowserDocToken = snapshot.documentToken
                pendingBrowserPageURL = snapshot.pageURL
                browserReviewID = UUID()
                browserStep = 0
                pendingBrowserPlan = plan
                syncLiveActivity(
                    surface: .browser,
                    phaseOverride: .reviewing,
                    headline: plan.requiresExtraApproval ? "Sensitive Action Approval" : "Review Browser Plan",
                    detail: "Open BlinkDive to confirm.",
                    stepIndex: 0,
                    totalSteps: plan.steps.count,
                    requiresApproval: true
                )
            } catch {
                guard !Task.isCancelled else { return }
                liveActivity.end(only: .browser)
                browserErrorMessage = localized(error.localizedDescription)
            }
        }
    }

    func confirmPendingBrowserPlan(_ reviewID: UUID, extraApproval: UUID?) {
        guard selectedTab == .browser, UIApplication.shared.applicationState == .active,
              !phone.running, !voiceTaskActive, !browserController.pageUnavailable, !isExecutingBrowser,
              reviewID == browserReviewID, let plan = pendingBrowserPlan,
              !plan.requiresExtraApproval || extraApproval == reviewID else { return }
        let expectedDocToken = pendingBrowserDocToken
        let expectedPageURL = pendingBrowserPageURL
        browserExecutionTask?.cancel()
        isExecutingBrowser = true
        browserErrorMessage = nil

        browserExecutionTask = Task {
            defer {
                if !Task.isCancelled {
                    isExecutingBrowser = false
                    browserStep = 0
                    pendingBrowserPlan = nil
                    pendingBrowserDocToken = ""
                    pendingBrowserPageURL = ""
                    browserExecutionTask = nil
                }
            }
            if plan.steps.contains(where: { $0.targetElementID != nil }) {
                await browserController.clearHighlights()
            }
            var outcomes: [String] = []
            for (index, step) in plan.steps.enumerated() {
                if Task.isCancelled { return }
                guard UIApplication.shared.applicationState == .active, selectedTab == .browser else {
                    cancelPendingBrowserPlan()
                    return
                }
                browserStep = index + 1
                syncLiveActivity(
                    surface: .browser,
                    phaseOverride: .running,
                    headline: "Running",
                    detail: "Running approved steps…",
                    stepIndex: index + 1,
                    totalSteps: plan.steps.count,
                    requiresApproval: false
                )
                do {
                    let result = try await browserController.execute(
                        step,
                        expectedDocToken: expectedDocToken,
                        expectedPageURL: expectedPageURL,
                        isFirst: index == 0,
                        isLast: index == plan.steps.count - 1,
                        expectedText: plan.expectedText
                    )
                    outcomes.append(result)
                } catch {
                    guard !Task.isCancelled else { return }
                    browserErrorMessage = "Stopped at step \(index + 1): \(error.localizedDescription)"
                    liveActivity.end(only: .browser)
                    return
                }
            }
            guard !Task.isCancelled else { return }
            browserStatusMessage = outcomes.last ?? "Completed \(plan.steps.count) steps."
            browserGoalText = ""
            liveActivity.end(only: .browser)
        }
    }

    func cancelPendingBrowserPlan() {
        guard isPlanningBrowser || isExecutingBrowser || pendingBrowserPlan != nil else { return }
        if isExecutingBrowser, browserStep > 0 {
            browserErrorMessage = localized("Stopped. Check the page before retrying.")
        }
        browserPlanTask?.cancel()
        browserPlanTask = nil
        browserExecutionTask?.cancel()
        browserExecutionTask = nil
        isPlanningBrowser = false
        isExecutingBrowser = false
        browserStep = 0
        pendingBrowserPlan = nil
        pendingBrowserDocToken = ""
        pendingBrowserPageURL = ""
        Task { await browserController.clearHighlights() }
        liveActivity.end(only: .browser)
    }

    // MARK: - Desktop Remote (/v1/desktop, /v1/screen, /v1/touch)

    func startRemoteScreenStream() {
        guard isPaired, appMode == .remoteComputer else { return }
        if remoteStreamTask != nil { return }
        isStreamingRemoteScreen = true
        remoteStreamTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.isStreamingRemoteScreen = false
                    self?.remoteStreamTask = nil
                }
            }
            var consecutiveFailures = 0
            while !Task.isCancelled {
                guard let self, self.isPaired, self.appMode == .remoteComputer else { return }
                if UIApplication.shared.applicationState != .active {
                    try? await Task.sleep(for: .milliseconds(600))
                    continue
                }
                let ok = await self.refreshRemoteScreenOnce()
                if ok {
                    consecutiveFailures = 0
                    try? await Task.sleep(for: .milliseconds(380))
                } else {
                    consecutiveFailures += 1
                    let backoffMs = min(2400, 500 * consecutiveFailures)
                    try? await Task.sleep(for: .milliseconds(backoffMs))
                }
            }
        }
    }

    func stopRemoteScreenStream() {
        remoteStreamTask?.cancel()
        remoteStreamTask = nil
        isStreamingRemoteScreen = false
    }

    @discardableResult
    func refreshRemoteScreenOnce() async -> Bool {
        guard let client = pairedClient, isPaired else { return false }
        let start = ContinuousClock.now
        do {
            let frame = try await client.fetchScreenFrame(timeout: 5)
            guard !Task.isCancelled, pairedClient === client else { return false }
            let elapsed = ContinuousClock.now - start
            let ms = Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
            if let data = frame.imageData {
                remoteScreenImageData = data
                remoteScreenSize = CGSize(width: frame.width, height: frame.height)
            }
            remoteWindowTitle = frame.windowTitle
            remoteMachineName = frame.machineName
            remoteLatencyMs = max(1, ms)
            offline = false
            return true
        } catch {
            guard !Task.isCancelled, pairedClient === client else { return false }
            if let pairingError = error as? PairingError, pairingError.shouldDisconnectSession {
                handleBackendError(error)
            }
            return false
        }
    }

    func sendRemoteTouch(action: DesktopTouchAction, nx: Double, ny: Double, deltaY: Int = 0) async {
        guard let client = pairedClient, isPaired else { return }
        do {
            let request = try DesktopTouchRequest(action: action, nx: nx, ny: ny, deltaY: deltaY)
            let reply = try await client.sendTouch(request, timeout: 6)
            guard pairedClient === client else { return }
            showRemoteTouchFeedback(reply)
            try? await Task.sleep(for: .milliseconds(150))
            _ = await refreshRemoteScreenOnce()
        } catch {
            guard pairedClient === client else { return }
            handleBackendError(error)
            showRemoteTouchFeedback(error.localizedDescription)
        }
    }

    private func showRemoteTouchFeedback(_ text: String) {
        remoteTouchFeedback = text
        remoteFeedbackTask?.cancel()
        remoteFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.remoteTouchFeedback = nil
        }
    }

    /// Speak directly on iPhone over the live Windows screen; uses on-device Apple Speech
    /// and forwards the final utterance straight to the paired Windows PC.
    func toggleRemoteVoiceForPC() {
        guard isPaired else {
            showQRScanner = true
            return
        }
        if isListeningForPC {
            let spoken = voiceEngine.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !spoken.isEmpty {
                finishRemotePCDictation(spoken)
            } else {
                stopAllVoiceAndActions()
            }
            return
        }
        guard UIApplication.shared.applicationState == .active, !isSendingDesktopCommand else { return }
        stopAllVoiceAndActions()
        liveActivity.end()
        speechController.liveEnabled = false
        speechController.preferAppleSpeech = preferAppleSpeech
        isListeningForBrowser = false
        isListeningForPC = true
        voiceTaskActive = true
        syncLiveActivity(surface: .desktop, phaseOverride: .listening, headline: "Speak to PC", detail: "Listening on iPhone…")
        runVoiceActions(voiceEngine.startOrInterrupt())
    }

    private func finishRemotePCDictation(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        isListeningForPC = false
        runVoiceActions(voiceEngine.stopAll())
        guard !cleaned.isEmpty else { return }
        showRemoteTouchFeedback("“\(cleaned)”")
        Task {
            _ = await self.sendDesktopCommand(cleaned)
            try? await Task.sleep(for: .milliseconds(350))
            _ = await self.refreshRemoteScreenOnce()
        }
    }

    func sendDesktopCommand(_ rawCommand: String? = nil) async -> String {
        let command = PairingDesktopRequest.normalizeCommand(rawCommand ?? desktopCommandText)
        guard !isSendingDesktopCommand, !phone.running else { return localized("A command is already being sent.") }
        guard !command.isEmpty else { return PairingError.emptyInput.localizedDescription }
        guard let client = pairedClient, isPaired else {
            return offline ? localized("Reconnect to your computer.") : PairingError.notPaired.localizedDescription
        }

        isSendingDesktopCommand = true
        stopAllVoiceAndActions()
        // A previous receipt polling in the background cannot dismiss the new command.
        liveActivity.end()
        syncLiveActivity(
            phaseOverride: .waitingPC,
            headline: "Sending to PC",
            detail: "Waiting for a response"
        )
        let activityID = liveActivity.currentID
        defer { isSendingDesktopCommand = false }

        do {
            let result = try await client.offerDesktopCommand(command)
            guard pairedClient === client else { return PairingError.sessionExpired.localizedDescription }
            let entry = DesktopCommandEntry(command: command, response: localized(result.answer), status: .pending,
                                            receipt: result.receiptId, activityID: activityID)
            desktopHistory.insert(entry, at: 0)
            if rawCommand == nil && PairingDesktopRequest.normalizeCommand(desktopCommandText) == command {
                desktopCommandText = ""
            }
            if entry.canRefresh {
                if let activityID, activityID == liveActivity.currentID {
                    syncLiveActivity(phaseOverride: .waitingPC, headline: "Confirm on PC",
                                     detail: "Review and confirm the command on your PC.", requiresApproval: true)
                }
                followDesktopCommand(entry.id)
            } else if activityID == liveActivity.currentID {
                liveActivity.end()
            }
            return entry.response
        } catch {
            let message: String
            if case PairingError.serverError(409, let detail) = error {
                message = localized(detail)
            } else {
                message = localized(error.localizedDescription)
            }
            guard pairedClient === client else { return message }
            handleBackendError(error)
            guard pairedClient === client else { return message }
            desktopHistory.insert(DesktopCommandEntry(command: command, response: message, status: .failed), at: 0)
            if activityID == liveActivity.currentID { liveActivity.end() }
            return message
        }
    }

    // Bound automatic refresh. A manual refresh only reads the receipt, never resends a command.
    private func followDesktopCommand(_ id: UUID) {
        Task { [weak self] in
            for _ in 0..<60 {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, self.desktopHistory.contains(where: { $0.id == id && $0.canRefresh }) else { return }
                guard self.isPaired else { break }
                await self.refreshDesktopCommand(id)
            }
            guard let self, let entry = self.desktopHistory.first(where: { $0.id == id }),
                  let activityID = entry.activityID, activityID == self.liveActivity.currentID else { return }
            self.liveActivity.end()
        }
    }

    func refreshDesktopCommand(_ id: UUID) async {
        guard let client = pairedClient, isPaired,
              let index = desktopHistory.firstIndex(where: { $0.id == id && $0.canRefresh && !$0.checking }),
              let receipt = desktopHistory[index].receipt else { return }
        desktopHistory[index].checking = true
        do {
            let status = try await client.desktopStatus(for: receipt)
            guard client === pairedClient, let index = desktopHistory.firstIndex(where: { $0.id == id }) else { return }
            var entry = desktopHistory[index]
            let changed = entry.status != status
            entry.checking = false
            entry.status = status
            switch status {
            case .pending: entry.response = localized("Review and confirm the command on your PC.")
            case .running: entry.response = localized("Running on PC")
            case .completed: entry.response = localized("Completed on PC")
            case .cancelled: entry.response = localized("Cancelled on PC")
            case .failed: entry.response = localized("Failed on PC. Check BlinkDive on your computer.")
            }
            desktopHistory[index] = entry
            guard changed, let activityID = entry.activityID, liveActivity.currentID == activityID else { return }
            if status.isFinal {
                liveActivity.end()
            } else if status == .running {
                syncLiveActivity(phaseOverride: .waitingPC, headline: "Running on PC", detail: "Waiting for a response")
            }
        } catch {
            guard client === pairedClient, let index = desktopHistory.firstIndex(where: { $0.id == id }) else { return }
            desktopHistory[index].checking = false
            guard !Task.isCancelled else { return }
            desktopHistory[index].response = localized("Check the result on your computer.")
            if case PairingError.serverError(404, _) = error { desktopHistory[index].receipt = nil }
            if let activityID = desktopHistory[index].activityID, liveActivity.currentID == activityID {
                liveActivity.end(only: .desktop)
            }
            handleBackendError(error)
        }
    }

    private func syncLiveActivity(
        surface requestedSurface: ActivitySurface? = nil,
        phaseOverride: VoicePhase? = nil,
        headline: String,
        detail: String,
        stepIndex: Int = 0,
        totalSteps: Int = 0,
        requiresApproval: Bool = false
    ) {
        let phase = phaseOverride ?? voiceEngine.phase
        let surface: ActivitySurface = requestedSurface ?? (phase == .waitingPC ? .desktop :
            isListeningForBrowser ? .browser : .talk)
        let voice = voiceTaskActive && surface == .talk
        let label: String
        switch surface {
        case .desktop: label = "Computer"
        case .phone: label = "BlinkDive"
        case .browser: label = "Browser"
        case .talk: label = voice && blinkLive ? "BlinkDive Live" :
            (connectionMode == .pairedPC ? "Computer" : connectionMode == .directAPI ? "Direct API" : "On iPhone")
        }
        liveActivity.update(
            surface: surface,
            phase: phase,
            headline: localized(headline),
            detail: localized(surface.publicDetail(detail, phase: phase)),
            connectionLabel: localized(label),
            openLabel: localized("Open"),
            stopLabel: localized(phaseOverride == .waitingPC ? "Dismiss" : "Stop"),
            stepIndex: stepIndex,
            totalSteps: totalSteps,
            requiresApproval: requiresApproval,
            voiceActive: voice,
            interruptLabel: !voice ? nil : voiceEngine.phase == .listening ?
                (voiceEngine.liveTranscript.isEmpty ? nil : localized("Finish speaking")) : localized("Interrupt"),
            turnToken: voice ? islandTurn : nil
        )
    }
}

private enum OnDeviceError: LocalizedError {
    case unavailable, emptyReply
    var errorDescription: String? {
        if self == .emptyReply { return "No reply came back. Try again." }
        return "Apple Intelligence is unavailable. Try “Find coffee in Maps” or choose another assistant in Settings."
    }
}
