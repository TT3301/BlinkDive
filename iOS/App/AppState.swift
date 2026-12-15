import BlinkDiveMobileCore
import Combine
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

    @Published var selectedTab: AppTab = .talk
    @Published var showSettings: Bool = false
    @Published var showQRScanner: Bool = false

    // MARK: - Connection & Pairing (Pairing token is strictly in-memory!)
    @Published var connectionMode: ConnectionMode {
        didSet { UserDefaults.standard.set(connectionMode.rawValue, forKey: DefaultsKey.mode) }
    }
    @Published private(set) var pairedPayload: PairingPayload?
    @Published var pairingStatusBanner: String?
    private var pairedClient: PinnedDesktopClient?

    // MARK: - Direct OpenAI-Compatible HTTPS API
    @Published var directConfig: DirectAPIConfig {
        didSet {
            UserDefaults.standard.set(directConfig.endpoint, forKey: DefaultsKey.endpoint)
            UserDefaults.standard.set(directConfig.model, forKey: DefaultsKey.model)
        }
    }
    @Published var directAPIKey: String {
        didSet { KeychainStore.saveAPIKey(directAPIKey) }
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
    let speechController = SpeechController()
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

    private var cancellables = Set<AnyCancellable>()

    init() {
        let savedMode = UserDefaults.standard.string(forKey: DefaultsKey.mode)
            .flatMap(ConnectionMode.init(rawValue:)) ?? .pairedPC
        let savedEndpoint = UserDefaults.standard.string(forKey: DefaultsKey.endpoint) ?? DirectAPIConfig.defaultEndpoint
        let savedModel = UserDefaults.standard.string(forKey: DefaultsKey.model) ?? DirectAPIConfig.defaultModel
        let savedContinuous = UserDefaults.standard.object(forKey: DefaultsKey.continuousVoice) as? Bool ?? true
        let savedSpeak = UserDefaults.standard.object(forKey: DefaultsKey.speakReplies) as? Bool ?? true

        self.connectionMode = savedMode
        self.directConfig = DirectAPIConfig(endpoint: savedEndpoint, model: savedModel)
        self.directAPIKey = KeychainStore.loadAPIKey()
        self.continuousListening = savedContinuous
        self.speakReplies = savedSpeak
        self.voiceEngine = VoiceTurnEngine(continuousListening: savedContinuous)

        wireSpeechCallbacks()
    }

    var isPaired: Bool {
        pairedPayload != nil && pairedClient?.isDisconnected == false
    }

    var connectionBadgeTitle: String {
        switch connectionMode {
        case .pairedPC:
            if let payload = pairedPayload, isPaired {
                return "PC \(payload.host)"
            }
            return "PC Not Paired"
        case .directAPI:
            return directConfig.model.isEmpty ? "Direct API" : directConfig.model
        }
    }

    var isReadyForQuestions: Bool {
        switch connectionMode {
        case .pairedPC:
            return isPaired
        case .directAPI:
            return (try? directConfig.validatedURL()) != nil && (try? directConfig.validatedModel()) != nil
        }
    }

    // MARK: - Deep Links (Dynamic Island / App Intents)

    func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "blinkdive" else { return }
        switch url.host?.lowercased() {
        case "voice":
            selectedTab = .talk
            toggleOrInterruptVoice()
        case "stop":
            stopAllVoiceAndActions()
        case "browser":
            selectedTab = .browser
        case "desktop":
            selectedTab = .desktop
        default:
            break
        }
    }

    // MARK: - Pairing Protocol v1

    func pairWithQRString(_ rawJSON: String) {
        do {
            let payload = try PairingPayload.parse(jsonString: rawJSON)
            pairedClient?.disconnect()
            let client = try PinnedDesktopClient(payload: payload)
            pairedClient = client
            pairedPayload = payload
            connectionMode = .pairedPC
            pairingStatusBanner = "Paired with \(payload.displayAddress) (TLS pinned)"
            syncLiveActivity(headline: "Connected to PC", detail: payload.displayAddress)
        } catch {
            pairingStatusBanner = error.localizedDescription
        }
    }

    func disconnectPC(reason: String? = nil) {
        pairedClient?.disconnect()
        pairedClient = nil
        pairedPayload = nil
        pairingStatusBanner = reason ?? "Disconnected. Re-scan the QR code on your computer to reconnect."
        if voiceEngine.phase != .idle {
            stopAllVoiceAndActions()
        }
    }

    // MARK: - Voice & Chat

    func toggleOrInterruptVoice() {
        Task {
            let granted = await speechController.requestPermissions()
            guard granted else {
                voiceEngine.receiveError(
                    speechController.permissionError ?? "Microphone permission required.",
                    generation: voiceEngine.activeGeneration
                )
                return
            }
            let actions = voiceEngine.startOrInterrupt()
            runVoiceActions(actions)
        }
    }

    func stopAllVoiceAndActions() {
        let actions = voiceEngine.stopAll()
        runVoiceActions(actions)
        cancelPendingBrowserPlan()
    }

    func sendTypedMessage(_ text: String) {
        let actions = voiceEngine.finishUtterance(text, modeBadge: connectionBadgeTitle)
        runVoiceActions(actions)
    }

    func clearChat() {
        let actions = voiceEngine.clearConversation()
        runVoiceActions(actions)
        liveActivity.end()
    }

    private func wireSpeechCallbacks() {
        speechController.onPartialTranscript = { [weak self] transcript in
            guard let self else { return }
            self.voiceEngine.updatePartialTranscript(transcript)
            self.syncLiveActivity(headline: "Listening", detail: transcript.isEmpty ? "Speak now..." : transcript)
        }
        speechController.onFinalUtterance = { [weak self] text in
            guard let self else { return }
            let actions = self.voiceEngine.finishUtterance(text, modeBadge: self.connectionBadgeTitle)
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
                if speechController.startListening() {
                    syncLiveActivity(headline: "Listening", detail: "Speak or tap to interrupt")
                } else {
                    let message = speechController.permissionError ?? "Could not start microphone."
                    voiceEngine.receiveError(message, generation: voiceEngine.activeGeneration)
                    liveActivity.end()
                }
            case .stopListening:
                speechController.stopListening()
            case .stopSpeaking:
                speechController.stopSpeaking()
            case .cancelInFlightRequest:
                inFlightTask?.cancel()
                inFlightTask = nil
            case .submitPrompt(let text, let previous, let generation):
                syncLiveActivity(headline: "Thinking", detail: text)
                inFlightTask?.cancel()
                inFlightTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let answer = try await self.askBackend(question: text, previous: previous)
                        let nextActions = self.voiceEngine.receiveAnswer(
                            answer,
                            forQuestion: text,
                            generation: generation,
                            speakReplies: self.speakReplies,
                            modeBadge: self.connectionBadgeTitle
                        )
                        self.runVoiceActions(nextActions)
                    } catch is CancellationError {
                        return
                    } catch {
                        self.handleBackendError(error)
                        self.voiceEngine.receiveError(error.localizedDescription, generation: generation)
                        self.syncLiveActivity(headline: "Error", detail: error.localizedDescription)
                    }
                }
            case .speak(let text, let generation):
                syncLiveActivity(headline: "Speaking", detail: text)
                speechController.speak(text, generation: generation)
            }
        }
        if voiceEngine.phase == .idle && pendingBrowserPlan == nil {
            liveActivity.end()
        }
    }

    // MARK: - Unified Backend (/v1/ask or Direct OpenAI-compatible HTTPS API)

    func askBackend(question: String, previous: PairingExchange?) async throws -> String {
        switch connectionMode {
        case .pairedPC:
            guard let client = pairedClient, !client.isDisconnected else {
                throw PairingError.notPaired
            }
            return try await client.ask(question: question, previous: previous)
        case .directAPI:
            let client = try DirectOpenAIClient(config: directConfig, apiKey: directAPIKey)
            return try await client.ask(question: question, previous: previous)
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
        if let pairingErr = error as? PairingError, pairingErr.shouldDisconnectSession {
            disconnectPC(reason: pairingErr.localizedDescription)
        }
    }

    // MARK: - Built-in Browser Automation (Review & Confirm)

    func planBrowserGoal() {
        let goal = browserGoalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return }
        browserPlanTask?.cancel()
        browserExecutionTask?.cancel()
        browserErrorMessage = nil
        browserStatusMessage = nil
        pendingBrowserPlan = nil
        pendingBrowserDocToken = ""
        pendingBrowserPageURL = ""
        isPlanningBrowser = true

        browserPlanTask = Task {
            defer { isPlanningBrowser = false }
            let snapshot = await browserController.inspectDOM()
            guard !Task.isCancelled else { return }
            do {
                let prompt = try BrowserAgentPlanner.buildPlanningPrompt(
                    goal: goal,
                    pageTitle: browserController.pageTitle,
                    pageURL: snapshot.pageURL,
                    elements: snapshot.elements
                )
                syncLiveActivity(headline: "Planning browser steps", detail: goal)
                let rawResponse = try await askBackend(question: prompt, previous: nil)
                guard !Task.isCancelled else { return }
                let plan = try BrowserAgentPlanner.parseAndValidate(rawResponse: rawResponse, elements: snapshot.elements)
                if let question = plan.question {
                    browserStatusMessage = question
                    syncLiveActivity(headline: "Needs clarification", detail: question)
                    return
                }
                pendingBrowserPlan = plan
                pendingBrowserDocToken = snapshot.documentToken
                pendingBrowserPageURL = snapshot.pageURL
                let highlightIDs = plan.steps.compactMap(\.targetElementID)
                await browserController.highlightElements(ids: highlightIDs)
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
                handleBackendError(error)
                browserErrorMessage = error.localizedDescription
            }
        }
    }

    func confirmPendingBrowserPlan() {
        guard let plan = pendingBrowserPlan else { return }
        let expectedDocToken = pendingBrowserDocToken
        let expectedPageURL = pendingBrowserPageURL
        browserExecutionTask?.cancel()
        isExecutingBrowser = true
        browserErrorMessage = nil

        browserExecutionTask = Task {
            defer {
                isExecutingBrowser = false
                pendingBrowserPlan = nil
                pendingBrowserDocToken = ""
                pendingBrowserPageURL = ""
                browserExecutionTask = nil
            }
            await browserController.clearHighlights()
            var outcomes: [String] = []
            for (index, step) in plan.steps.enumerated() {
                if Task.isCancelled {
                    browserStatusMessage = "Cancelled before step \(index + 1)."
                    liveActivity.end()
                    return
                }
                syncLiveActivity(
                    phaseOverride: .running,
                    headline: "Running step \(index + 1) of \(plan.steps.count)",
                    detail: step.humanDescription,
                    stepIndex: index + 1,
                    totalSteps: plan.steps.count,
                    requiresApproval: false
                )
                do {
                    let result = try await browserController.execute(
                        step,
                        expectedDocToken: expectedDocToken,
                        expectedPageURL: expectedPageURL
                    )
                    outcomes.append(result)
                } catch is CancellationError {
                    browserStatusMessage = "Browser action cancelled."
                    liveActivity.end()
                    return
                } catch {
                    browserErrorMessage = "Stopped at step \(index + 1): \(error.localizedDescription)"
                    liveActivity.end()
                    return
                }
            }
            guard !Task.isCancelled else { return }
            _ = await browserController.inspectDOM()
            browserStatusMessage = outcomes.last ?? "Completed \(plan.steps.count) steps."
            browserGoalText = ""
            liveActivity.end()
        }
    }

    func cancelPendingBrowserPlan() {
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
        let command = (rawCommand ?? desktopCommandText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return nil }
        guard let client = pairedClient, !client.isDisconnected else {
            let msg = PairingError.notPaired.localizedDescription
            desktopHistory.insert(DesktopCommandEntry(command: command, response: msg, succeeded: false), at: 0)
            return nil
        }

        isSendingDesktopCommand = true
        syncLiveActivity(
            phaseOverride: .waitingPC,
            headline: "Sending to PC",
            detail: command,
            requiresApproval: true
        )
        defer { isSendingDesktopCommand = false }

        do {
            let response = try await client.sendDesktopCommand(command)
            desktopHistory.insert(DesktopCommandEntry(command: command, response: response, succeeded: true), at: 0)
            if rawCommand == nil {
                desktopCommandText = ""
            }
            syncLiveActivity(
                phaseOverride: .waitingPC,
                headline: "Confirm on PC",
                detail: response,
                requiresApproval: true
            )
            return response
        } catch {
            handleBackendError(error)
            desktopHistory.insert(
                DesktopCommandEntry(command: command, response: error.localizedDescription, succeeded: false),
                at: 0
            )
            liveActivity.end()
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
            headline: headline,
            detail: detail,
            connectionLabel: connectionBadgeTitle,
            stepIndex: stepIndex,
            totalSteps: totalSteps,
            requiresApproval: requiresApproval
        )
    }
}
