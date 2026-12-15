import AVFoundation
import BlinkDiveMobileCore
import DiveCore
import Foundation
import Speech

/// Handles real-time iOS speech recognition (AVAudioEngine + SFSpeechRecognizer)
/// and interruptible spoken replies (AVSpeechSynthesizer), reusing `SpeechTurn`
/// from the repository's `DiveCore` for spoken corrections ("actually...", "stop").
@MainActor
final class SpeechController: NSObject, ObservableObject {
    @Published private(set) var normalizedAudioLevel: CGFloat = 0
    @Published private(set) var permissionError: String?

    var onPartialTranscript: ((String) -> Void)?
    var onFinalUtterance: ((String) -> Void)?
    var onSpokenStop: (() -> Void)?
    var onFinishedSpeaking: ((UInt64) -> Void)?

    private let audioEngine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var speechTurn = SpeechTurn()
    private var silenceTimer: Timer?
    private var latestCommandText: String = ""
    private var speakingGeneration: UInt64 = 0
    private var isListening = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func requestPermissions() async -> Bool {
        let speechAuth: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard speechAuth == .authorized else {
            permissionError = "Enable Speech Recognition in iOS Settings to use voice."
            return false
        }

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            permissionError = "Enable Microphone access in iOS Settings to use voice."
            return false
        }

        permissionError = nil
        return true
    }

    @discardableResult
    func startListening(localeIdentifier: String = Locale.current.identifier) -> Bool {
        stopSpeaking()
        stopListeningInternal()

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            permissionError = "Speech recognizer is temporarily unavailable."
            return false
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            permissionError = "Audio session failed: \(error.localizedDescription)"
            return false
        }

        speechTurn = SpeechTurn()
        latestCommandText = ""

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            let level = Self.computeLevel(buffer: buffer)
            Task { @MainActor [weak self] in
                self?.normalizedAudioLevel = level
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isListening = true
            permissionError = nil
        } catch {
            permissionError = "Could not start microphone: \(error.localizedDescription)"
            stopListeningInternal()
            return false
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                if let result {
                    let transcript = result.bestTranscription.formattedString
                    self.handleTranscript(transcript, isFinal: result.isFinal)
                }
                if error != nil && !self.latestCommandText.isEmpty {
                    self.commitCurrentUtterance()
                }
            }
        }
        return true
    }

    func stopListening() {
        stopListeningInternal()
    }

    func speak(_ text: String, generation: UInt64, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        stopListeningInternal()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speakingGeneration = generation

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            // Continue with default route if activation fails in simulator.
        }

        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = rate
        utterance.prefersAssistiveTechnologySettings = false
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        deactivateAudioSessionIfIdle()
    }

    private func deactivateAudioSessionIfIdle() {
        guard !isListening && !synthesizer.isSpeaking else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func handleTranscript(_ transcript: String, isFinal: Bool) {
        let update = speechTurn.receive(transcript)
        switch update {
        case .stop:
            stopListeningInternal()
            onSpokenStop?()
            return
        case .waiting:
            latestCommandText = ""
            silenceTimer?.invalidate()
            silenceTimer = nil
            onPartialTranscript?(transcript)
        case .command(let revised):
            latestCommandText = revised
            onPartialTranscript?(revised)
            scheduleSilenceCommit()
        }

        if isFinal && !latestCommandText.isEmpty {
            commitCurrentUtterance()
        }
    }

    private func scheduleSilenceCommit() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.35, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.commitCurrentUtterance()
            }
        }
    }

    private func commitCurrentUtterance() {
        let text = latestCommandText.trimmingCharacters(in: .whitespacesAndNewlines)
        stopListeningInternal()
        guard !text.isEmpty else { return }
        onFinalUtterance?(text)
    }

    private func stopListeningInternal() {
        isListening = false
        silenceTimer?.invalidate()
        silenceTimer = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        normalizedAudioLevel = 0
        latestCommandText = ""
    }

    private static func computeLevel(buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<frameLength {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(frameLength))
        let scaled = min(max(CGFloat(rms) * 8.0, 0), 1)
        return scaled
    }
}

extension SpeechController: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.deactivateAudioSessionIfIdle()
            self.onFinishedSpeaking?(self.speakingGeneration)
        }
    }
}
