import BlinkDiveMobileCore
import FoundationModels
import Foundation
import SwiftUI

enum AppTab: Hashable {
    case talk
    case browser
    case desktop
}

struct DesktopCommandEntry: Identifiable, Equatable {
    let id = UUID()
    let command: String
    let response: String
    let succeeded: Bool
    let timestamp = Date()
}

/// Central application coordinator connecting Pairing Protocol v1, Direct OpenAI-compatible HTTPS API,
/// continuous interruptible voice conversation, built-in reviewable WKWebView browser automation,
/// and Dynamic Island Live Activity updates.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    private enum DefaultsKey {
        static let mode = "blinkdive.connection.mode"
        static let endpoint = "blinkdive.direct.endpoint"
        static let model = "blinkdive.direct.model"
        static let continuousVoice = "blinkdive.voice.continuous"
        static let speakReplies = "blinkdive.voice.speakReplies"
    }

    @Published var selectedTab: AppTab = .talk {
        didSet {
            guard oldValue == .browser, selectedTab != .browser else { return }
            if isListeningForBrowser {
                preserveDictation()
                stopAllVoiceAndActions()
            } else if isExecutingBrowser {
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
    @Published var language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "blinkdive.language") ?? "") ?? .system {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: "blinkdive.language")
            readyVoiceTabs.removeAll()
            setupError = nil
            releasePreparedSession()
            if voiceTaskActive { stopAllVoiceAndActions() }
        }
    }
    var voiceLocale: Locale { language.locale() }
    func localized(_ key: String) -> String {
        let language = voiceLocale.language
        guard language.languageCode?.identifier == "zh" else { return key }
        let code = language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
        guard let url = Bundle.main.url(forResource: code, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    private var assistantPrompt: String {
        DirectAPIConfig.defaultSystemPrompt + " " + language.replyInstruction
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
                voiceEngine.receiveError("Couldn’t open the app. Check that it’s installed.", generation: generation)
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
        liveActivity.end()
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
    @Published var pendingBrowserPlan: BrowserActionPlan?
    @Published var browserStatusMessage: String?
    @Published var browserErrorMessage: String?
    private var pendingBrowserDocToken: String = ""
    private var pendingBrowserPageURL: String = ""
    private var browserPlanTask: Task<Void, Never>?
    private var browserExecutionTask: Task<Void, Never>?

    // MARK: - Desktop Remote
    @Published var desktopCommandText: String = ""
    @Published var isSendingDesktopCommand: Bool = false
    @Published var desktopHistory: [DesktopCommandEntry] = []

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
            selectedTab = .talk
        case "task":
            selectedTab = isListeningForBrowser || pendingBrowserPlan != nil || isPlanningBrowser ? .browser : .talk
        case "browser":
            selectedTab = .browser
        case "desktop":
            selectedTab = .desktop
        default:
            break
        }
    }

    // MARK: - Pairing Protocol v1

    func connect(_ payload: PairingPayload) async throws {
        let candidate = try PinnedDesktopClient(payload: payload)
        try await candidate.verifyConnection()
        try Task.checkCancellation()
        if connectionMode == .pairedPC { resetAssistant() }
        pairedClient?.disconnect()
        desktopHistory.removeAll()
        desktopCommandText = ""
        pairedClient = candidate
        pairedPayload = payload
        offline = false
        pairingStatusBanner = nil
        connectionMode = .pairedPC
    }

    func refreshConnection() async {
        guard let client = pairedClient, !checking else { return }
        checking = true
        defer { checking = false }
        do {
            try await client.verifyConnection()
            guard client === pairedClient else { return }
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
        pairedClient?.disconnect()
        pairedClient = nil
        pairedPayload = nil
        offline = false
        pairingStatusBanner = reason
        if connectionMode == .pairedPC { connectionMode = .onDevice }
        if liveActivity.isDesktop { liveActivity.end() }
        if selectedTab == .desktop { selectedTab = .talk }
        desktopCommandText = ""
        desktopHistory.removeAll()
    }

    private func resetAssistant() {
        releasePreparedSession()
        stopAllVoiceAndActions()
        clearChat()
    }

    // MARK: - Voice & Chat

    func enterBackground() {
        if liveActivity.isDesktop { return }
        if voiceTaskActive && !isListeningForBrowser && speechController.hasActiveInput { return }
        if isListeningForBrowser { preserveDictation() }
        if isExecutingBrowser || (phoneAction == nil && pendingBrowserPlan == nil) { stopAllVoiceAndActions() }
    }

    func startVoiceTask(inBrowser: Bool) {
        guard UIApplication.shared.applicationState == .active, !voiceTaskActive else { return }
        showTaskSetup = false
        liveActivity.end()
        selectedTab = inBrowser ? .browser : .talk
        isListeningForBrowser = inBrowser
        cancelPendingBrowserPlan()
        voiceTaskActive = true
        phoneAction = nil
        runVoiceActions(voiceEngine.startOrInterrupt())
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
        phoneAction = nil
        let actions = voiceEngine.stopAll()
        runVoiceActions(actions)
        cancelPendingBrowserPlan()
    }

    func sendTypedMessage(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        finishVoiceTask()
        liveActivity.end()
        cancelPendingBrowserPlan()
        if phoneAction != nil { dismissPhoneAction() }
        let actions = voiceEngine.submitTyped(text, modeBadge: localized(connectionBadgeTitle))
        runVoiceActions(actions)
    }

    func clearChat() {
        phoneAction = nil
        let actions = voiceEngine.clearConversation()
        runVoiceActions(actions)
        liveActivity.end()
    }

    private func finishVoiceTask() {
        guard voiceTaskActive else { return }
        voiceTaskActive = false
        isListeningForBrowser = false
        speechController.stopListening()
        liveActivity.end()
    }

    private func preserveDictation() {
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
        speechController.onInterruption = { [weak self] in
            self?.preserveDictation()
            self?.stopAllVoiceAndActions()
        }
        speechController.onListening = { [weak self] in
            guard let self, self.voiceTaskActive else { return }
            self.readyVoiceTabs.insert(self.isListeningForBrowser ? .browser : .talk)
            self.syncLiveActivity(headline: "Listening", detail: "Speak now")
        }
        speechController.onFailure = { [weak self] message in
            guard let self, self.voiceTaskActive else { return }
            let target: AppTab = self.isListeningForBrowser ? .browser : .talk
            self.preserveDictation()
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
            self.voiceEngine.updatePartialTranscript(transcript)
        }
        speechController.onFinalUtterance = { [weak self] text in
            guard let self, self.voiceTaskActive, self.voiceEngine.phase == .listening else { return }
            if self.isListeningForBrowser {
                self.finishBrowserDictation(text)
                return
            }
            let actions = self.voiceEngine.finishUtterance(text, modeBadge: self.localized(self.connectionBadgeTitle))
            self.runVoiceActions(actions)
        }
        speechController.onSpokenStop = { [weak self] in
            self?.stopAllVoiceAndActions()
        }
        speechController.onFinishedSpeaking = { [weak self] gen in
            guard let self else { return }
            let actions = self.voiceEngine.didFinishSpeaking(generation: gen)
            self.runVoiceActions(actions)
        }
    }

    private func runVoiceActions(_ actions: [VoiceTurnEngine.Action]) {
        for action in actions {
            switch action {
            case .startListening:
                speechController.startListening(locale: voiceLocale)
                prepareForQuestion()
            case .stopListening:
                speechController.stopListening(keepingInput: voiceTaskActive && voiceEngine.phase == .thinking)
            case .stopSpeaking:
                speechController.stopSpeaking()
            case .cancelInFlightRequest:
                inFlightTask?.cancel()
                inFlightTask = nil
                partialAnswer = ""
            case .submitPrompt(let text, let previous, let generation):
                phoneAction = PhoneAction(text, spoken: voiceEngine.isVoiceTurn)
                if phoneAction != nil {
                    voiceEngine.awaitLocalReview()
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
                        self.finishVoiceTask()
                        self.voiceEngine.receiveError(self.localized(error.localizedDescription), generation: generation)
                        self.liveActivity.end()
                    }
                }
            case .speak(let text, let generation):
                syncLiveActivity(headline: "Speaking", detail: "Tap Stop to end the task.")
                speechController.speak(text, generation: generation)
            }
        }
        if voiceEngine.phase == .idle {
            finishVoiceTask()
            if phoneAction == nil && pendingBrowserPlan == nil { liveActivity.end() }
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
                return try await session.respond(to: context + question).content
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
            return answer
        case .directAPI:
            let client = try DirectOpenAIClient(config: directConfig, apiKey: directAPIKey)
            return try await client.ask(question: question, previous: previous, systemOverride: assistantPrompt, onPartial: onPartial)
        }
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

    func planBrowserGoal() {
        let goal = browserGoalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !voiceTaskActive, !goal.isEmpty, !isPlanningBrowser, !isExecutingBrowser, pendingBrowserPlan == nil else { return }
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
            defer { if !Task.isCancelled { isPlanningBrowser = false } }
            do {
                let local = BrowserAgentPlanner.localPlan(for: goal)
                let snapshot = try await browserController.inspectDOM(includeControls: local == nil)
                try Task.checkCancellation()
                let plan: BrowserActionPlan
                if let local {
                    plan = local
                } else {
                    let prompt = try BrowserAgentPlanner.buildPlanningPrompt(
                        goal: goal,
                        pageTitle: browserController.pageTitle,
                        pageURL: snapshot.pageURL,
                        elements: snapshot.elements
                    )
                    syncLiveActivity(phaseOverride: .thinking, headline: "Planning browser steps", detail: goal)
                    let response = try await askBackend(question: prompt, previous: nil)
                    try Task.checkCancellation()
                    plan = try BrowserAgentPlanner.parseAndValidate(rawResponse: response, elements: snapshot.elements)
                }
                if let question = plan.question {
                    browserStatusMessage = question
                    liveActivity.end()
                    return
                }
                let highlightIDs = plan.steps.compactMap(\.targetElementID)
                if !highlightIDs.isEmpty {
                    await browserController.highlightElements(ids: highlightIDs)
                    try Task.checkCancellation()
                }
                pendingBrowserDocToken = snapshot.documentToken
                pendingBrowserPageURL = snapshot.pageURL
                pendingBrowserPlan = plan
                syncLiveActivity(
                    phaseOverride: .reviewing,
                    headline: plan.requiresExtraApproval ? "Sensitive Action Approval" : "Review Browser Plan",
                    detail: plan.summary,
                    stepIndex: 0,
                    totalSteps: plan.steps.count,
                    requiresApproval: true
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                liveActivity.end()
                browserErrorMessage = error.localizedDescription
            }
        }
    }

    func confirmPendingBrowserPlan() {
        guard !isExecutingBrowser, let plan = pendingBrowserPlan else { return }
        let expectedDocToken = pendingBrowserDocToken
        let expectedPageURL = pendingBrowserPageURL
        browserExecutionTask?.cancel()
        isExecutingBrowser = true
        browserErrorMessage = nil

        browserExecutionTask = Task {
            defer {
                if !Task.isCancelled {
                    isExecutingBrowser = false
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
                syncLiveActivity(
                    phaseOverride: .running,
                    headline: "Running",
                    detail: step.humanDescription,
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
                        isLast: index == plan.steps.count - 1
                    )
                    outcomes.append(result)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    browserErrorMessage = "Stopped at step \(index + 1): \(error.localizedDescription)"
                    liveActivity.end()
                    return
                }
            }
            guard !Task.isCancelled else { return }
            browserStatusMessage = outcomes.last ?? "Completed \(plan.steps.count) steps."
            browserGoalText = ""
            liveActivity.end()
        }
    }

    func cancelPendingBrowserPlan() {
        guard isPlanningBrowser || isExecutingBrowser || pendingBrowserPlan != nil else { return }
        browserPlanTask?.cancel()
        browserPlanTask = nil
        browserExecutionTask?.cancel()
        browserExecutionTask = nil
        isPlanningBrowser = false
        isExecutingBrowser = false
        pendingBrowserPlan = nil
        pendingBrowserDocToken = ""
        pendingBrowserPageURL = ""
        Task { await browserController.clearHighlights() }
        liveActivity.end()
    }

    // MARK: - Desktop Remote (/v1/desktop)

    func sendDesktopCommand(_ rawCommand: String? = nil) async -> String? {
        let command = PairingDesktopRequest.normalizeCommand(rawCommand ?? desktopCommandText)
        guard !isSendingDesktopCommand, !command.isEmpty else { return nil }
        guard let client = pairedClient, isPaired else {
            let msg = PairingError.notPaired.localizedDescription
            desktopHistory.insert(DesktopCommandEntry(command: command, response: msg, succeeded: false), at: 0)
            return nil
        }

        isSendingDesktopCommand = true
        stopAllVoiceAndActions()
        syncLiveActivity(
            phaseOverride: .waitingPC,
            headline: "Sending to PC",
            detail: command,
            requiresApproval: true
        )
        let activityID = liveActivity.currentID
        defer { isSendingDesktopCommand = false }

        do {
            let response = try await client.sendDesktopCommand(command)
            guard pairedClient === client else { return nil }
            desktopHistory.insert(DesktopCommandEntry(command: command, response: response, succeeded: true), at: 0)
            if rawCommand == nil && PairingDesktopRequest.normalizeCommand(desktopCommandText) == command {
                desktopCommandText = ""
            }
            guard let activityID, activityID == liveActivity.currentID else { return response }
            syncLiveActivity(
                phaseOverride: .waitingPC,
                headline: "Confirm on PC",
                detail: response,
                requiresApproval: true
            )
            return response
        } catch {
            guard pairedClient === client else { return nil }
            handleBackendError(error)
            guard pairedClient === client else { return nil }
            desktopHistory.insert(
                DesktopCommandEntry(command: command, response: error.localizedDescription, succeeded: false),
                at: 0
            )
            if activityID == liveActivity.currentID { liveActivity.end() }
            return nil
        }
    }

    private func syncLiveActivity(
        phaseOverride: VoicePhase? = nil,
        headline: String,
        detail: String,
        stepIndex: Int = 0,
        totalSteps: Int = 0,
        requiresApproval: Bool = false
    ) {
        liveActivity.update(
            phase: phaseOverride ?? voiceEngine.phase,
            headline: localized(headline),
            detail: phaseOverride == .waitingPC ? localized("Confirm on PC") : localized(detail),
            connectionLabel: localized(connectionBadgeTitle),
            openLabel: localized("Open"),
            stopLabel: localized("Stop"),
            stepIndex: stepIndex,
            totalSteps: totalSteps,
            requiresApproval: requiresApproval
        )
    }
}

private enum OnDeviceError: LocalizedError {
    case unavailable
    var errorDescription: String? {
        "Apple Intelligence is unavailable. Try “Find coffee in Maps” or choose another assistant in Settings."
    }
}
