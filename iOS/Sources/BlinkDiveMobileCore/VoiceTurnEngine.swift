import Foundation

public enum VoicePhase: String, Codable, Equatable, Sendable {
    case idle
    case listening
    case thinking
    case speaking
    case reviewing
    case running
    case waitingPC
}

public struct ChatMessage: Identifiable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
        case system
    }

    public let id: UUID
    public let role: Role
    public let text: String
    public let timestamp: Date
    public let modeBadge: String?

    public init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        timestamp: Date = Date(),
        modeBadge: String? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.modeBadge = modeBadge
    }
}

/// Deterministic state machine for interruptible continuous voice conversations.
/// Supports instant barge-in (interrupting TTS or an in-flight model call),
/// automatic turn-taking when `continuousListening` is enabled, and generation
/// tokens to drop stale results from cancelled turns.
public struct VoiceTurnEngine: Sendable {
    public private(set) var phase: VoicePhase = .idle {
        didSet {
            if phase == .idle { isVoiceTurn = false }
        }
    }
    public private(set) var isVoiceTurn = false
    public private(set) var continuousListening: Bool
    public private(set) var liveTranscript: String = ""
    public private(set) var failedQuestion: String?
    public private(set) var previousExchange: PairingExchange?
    public private(set) var activeGeneration: UInt64 = 0
    public private(set) var messages: [ChatMessage] = []

    public enum Action: Equatable, Sendable {
        case startListening
        case stopListening
        case stopSpeaking
        case cancelInFlightRequest
        case submitPrompt(text: String, previous: PairingExchange?, generation: UInt64)
        case speak(text: String, generation: UInt64)
    }

    public init(continuousListening: Bool = true) {
        self.continuousListening = continuousListening
    }

    public mutating func setContinuousListening(_ enabled: Bool) {
        continuousListening = enabled
    }

    public mutating func clearConversation(keepingHistory: Bool = false) -> [Action] {
        // An interrupted prompt is restored to the composer. Completed turns stay
        // visible on API edits but must never be sent to a different endpoint.
        if !keepingHistory {
            messages.removeAll()
        } else if phase == .thinking, messages.last?.role == .user {
            messages.removeLast()
        }
        let actions = stopAll()
        failedQuestion = nil
        previousExchange = nil
        return actions
    }

    /// Starts listening or interrupts current speech/thinking immediately (barge-in).
    public mutating func startOrInterrupt() -> [Action] {
        failedQuestion = nil
        isVoiceTurn = true
        var actions: [Action] = []
        switch phase {
        case .speaking:
            activeGeneration &+= 1
            actions.append(.stopSpeaking)
            phase = .listening
            liveTranscript = ""
            actions.append(.startListening)
        case .thinking, .running:
            activeGeneration &+= 1
            actions.append(.cancelInFlightRequest)
            phase = .listening
            liveTranscript = ""
            actions.append(.startListening)
        case .listening:
            // Already listening; treat tap as finishing utterance if we have transcript, otherwise stop.
            if !liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return finishUtterance(liveTranscript)
            } else {
                phase = .idle
                actions.append(.stopListening)
            }
        case .idle, .reviewing, .waitingPC:
            activeGeneration &+= 1
            phase = .listening
            liveTranscript = ""
            actions.append(.startListening)
        }
        return actions
    }

    /// An acoustic event is not an explicit microphone tap. A late onset must
    /// neither restart a stopped microphone nor submit an unfinished transcript.
    public mutating func bargeIn() -> [Action] {
        guard phase == .speaking || phase == .thinking || phase == .running else { return [] }
        return startOrInterrupt()
    }

    /// Stops all voice activity immediately and returns to idle.
    public mutating func stopAll(partialAnswer: String = "", interruptedBadge: String = "") -> [Action] {
        activeGeneration &+= 1
        // Keep a user-stopped stream readable without ever using a fragment
        // as the previous successful exchange for the next model call.
        if phase == .thinking, messages.last?.role == .user,
           !partialAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.append(ChatMessage(role: .assistant, text: partialAnswer, modeBadge: interruptedBadge))
        }
        var actions: [Action] = []
        switch phase {
        case .listening:
            actions.append(.stopListening)
        case .thinking, .running:
            actions.append(.cancelInFlightRequest)
        case .speaking:
            actions.append(.stopSpeaking)
        case .idle, .reviewing, .waitingPC:
            break
        }
        phase = .idle
        liveTranscript = ""
        return actions
    }

    public mutating func updatePartialTranscript(_ text: String) {
        guard phase == .listening else { return }
        liveTranscript = text
    }

    public mutating func submitTyped(_ text: String, modeBadge: String? = nil) -> [Action] {
        isVoiceTurn = false
        return finishUtterance(text, modeBadge: modeBadge)
    }

    /// Finalizes a spoken or typed user utterance and dispatches it to the assistant backend.
    public mutating func finishUtterance(_ rawText: String, modeBadge: String? = nil) -> [Action] {
        failedQuestion = nil
        let input = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = PhoneAction.editableRequest(input, spoken: isVoiceTurn)
        var actions: [Action] = []
        if phase == .listening {
            actions.append(.stopListening)
        } else if phase == .speaking {
            actions.append(.stopSpeaking)
        } else if phase == .thinking || phase == .running {
            actions.append(.cancelInFlightRequest)
        }
        liveTranscript = ""
        guard !trimmed.isEmpty else {
            phase = .idle
            return actions
        }

        activeGeneration &+= 1
        let gen = activeGeneration
        phase = .thinking
        messages.append(ChatMessage(role: .user, text: trimmed, modeBadge: modeBadge))
        actions.append(.submitPrompt(text: trimmed, previous: previousExchange, generation: gen))
        return actions
    }

    public mutating func beginLocalRun(generation: UInt64) -> Bool {
        guard generation == activeGeneration, isVoiceTurn, phase == .thinking else { return false }
        phase = .running
        previousExchange = nil
        return true
    }

    public mutating func finishLocalRun(history: String, speech: String, generation: UInt64,
                                        speak: Bool, failed: Bool = false) -> [Action] {
        guard generation == activeGeneration, phase == .running, isVoiceTurn else { return [] }
        messages.append(ChatMessage(role: failed ? .system : .assistant, text: history, modeBadge: "BlinkDive Live"))
        if speak && !speech.isEmpty {
            phase = .speaking
            return [.speak(text: speech, generation: generation)]
        }
        if continuousListening {
            phase = .listening
            return [.startListening]
        }
        phase = .idle
        return []
    }

    /// Hand off to an explicit review button without carrying local requests into model history.
    public mutating func awaitLocalReview() {
        activeGeneration &+= 1
        phase = .idle
        liveTranscript = ""
    }

    /// A reviewed local action can finish after the owner switches tabs or clears
    /// the thread. Never attach a receipt to another turn or include it in model context.
    public mutating func recordLocalReceipt(for request: UUID, text: String, badge: String, failed: Bool) {
        guard phase == .idle, messages.last?.id == request, messages.last?.role == .user,
              !text.isEmpty else { return }
        messages.append(ChatMessage(role: failed ? .system : .assistant, text: text, modeBadge: badge))
    }

    /// Called when the assistant backend returns an answer. Drops stale responses if interrupted.
    public mutating func receiveAnswer(
        _ answer: String,
        forQuestion question: String,
        generation: UInt64,
        speakReplies: Bool,
        modeBadge: String? = nil
    ) -> [Action] {
        guard generation == activeGeneration, phase == .thinking else {
            return []
        }
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            phase = .idle
            return []
        }
        previousExchange = PairingExchange(question: question, answer: trimmed)
        messages.append(ChatMessage(role: .assistant, text: trimmed, modeBadge: modeBadge))

        if speakReplies {
            phase = .speaking
            return [.speak(text: trimmed, generation: generation)]
        } else if continuousListening && isVoiceTurn {
            phase = .listening
            liveTranscript = ""
            return [.startListening]
        } else {
            phase = .idle
            return []
        }
    }

    /// Called when TTS finishes speaking naturally (not interrupted).
    public mutating func didFinishSpeaking(generation: UInt64) -> [Action] {
        guard generation == activeGeneration, phase == .speaking else {
            return []
        }
        if continuousListening && isVoiceTurn {
            phase = .listening
            liveTranscript = ""
            return [.startListening]
        } else {
            phase = .idle
            return []
        }
    }

    /// A provider outage should not turn off the user's local controls.
    /// Preserve the previously completed exchange and do not repeat the request.
    public mutating func recoverLiveQuestion(generation: UInt64, message: String,
                                             speak: Bool) -> [Action] {
        guard generation == activeGeneration, phase == .thinking, isVoiceTurn,
              continuousListening else { return [] }
        messages.append(ChatMessage(role: .system, text: message))
        if speak {
            phase = .speaking
            return [.speak(text: message, generation: generation)]
        }
        phase = .listening
        return [.startListening]
    }

    /// Called when the backend fails. Records a system error message and returns to idle.
    public mutating func receiveError(_ message: String, generation: UInt64) {
        guard generation == activeGeneration else { return }
        failedQuestion = phase == .thinking && messages.last?.role == .user ? messages.last?.text : nil
        phase = .idle
        liveTranscript = ""
        messages.append(ChatMessage(role: .system, text: message))
    }

    /// Reuse the question bubble and last successful exchange. Retry is always text-only.
    public mutating func retryFailedQuestion() -> [Action] {
        guard phase == .idle, let question = failedQuestion, messages.last?.role == .system else { return [] }
        failedQuestion = nil
        messages.removeLast()
        activeGeneration &+= 1
        phase = .thinking
        return [.submitPrompt(text: question, previous: previousExchange, generation: activeGeneration)]
    }

    public mutating func setExternalPhase(_ newPhase: VoicePhase) {
        phase = newPhase
    }
}
