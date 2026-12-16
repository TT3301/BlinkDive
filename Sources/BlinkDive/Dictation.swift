@preconcurrency import AVFoundation
import DiveCore
import Speech

private final class EarTap: @unchecked Sendable {
    let lock = NSLock()
    var request: SFSpeechAudioBufferRecognitionRequest?
}

@MainActor
final class Dictation {
    private let capture = AudioCapture()
    private let tap = EarTap()
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var session = UUID()
    private var utterance = UUID()
    private var continuous = false
    private var levelHandler: ((Float, TimeInterval) -> Void)?
    private var voiced = false
    private var voiceBegan: TimeInterval?
    private var lastVoice: TimeInterval?
    private var reportedPartial = false
    private(set) var pause = SpeechPause()
    var usesVoiceProcessing: Bool { capture.usesVoiceProcessing }

    var onLevel: ((Float, TimeInterval) -> Void)? {
        get { levelHandler }
        set { levelHandler = newValue }
    }

    enum Failure: LocalizedError {
        case permission, offline, input
        var errorDescription: String? {
            switch self {
            case .permission: return "Allow microphone and speech access in System Settings."
            case .offline: return "On-device English dictation is unavailable. Use the keyboard."
            case .input: return "No microphone input available. Connect or enable a microphone."
            }
        }
    }

    static var authorizationIsSettled: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) != .notDetermined &&
            SFSpeechRecognizer.authorizationStatus() != .notDetermined
    }

    private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// Close the current request so the recognizer can deliver its final text.
    /// Do not cancel the task: that drops the final result. A continuous session
    /// keeps the microphone tap installed.
    func finishAudio() {
        tap.lock.lock()
        let request = tap.request
        tap.request = nil
        tap.lock.unlock()
        request?.endAudio()
        guard !continuous else { return }
        capture.stop()
    }

    // End one recognition pass. The audio tap stays installed for the next one.
    func finishUtterance() {
        utterance = UUID()
        recognition?.cancel()
        recognition = nil
        tap.lock.lock()
        let request = tap.request
        tap.request = nil
        tap.lock.unlock()
        request?.endAudio()
    }

    func renew(update: @escaping (String, Bool, Bool) -> Void, failure: @escaping (String) -> Void) throws {
        guard continuous, capture.isRunning, recognizer != nil else { throw Failure.input }
        finishUtterance()
        try listen(update: update, failure: failure)
    }

    func start(continuous live: Bool = false, update: @escaping (String, Bool, Bool) -> Void,
               failure: @escaping (String) -> Void) async throws {
        stop()
        continuous = live
        pause = SpeechPause()
        guard AudioInput.hasAvailableDevice else { throw Failure.input }
        let id = session
        let allowed: Bool
        let status: SFSpeechRecognizerAuthorizationStatus
        if Self.authorizationIsSettled {
            async let microphone = AVCaptureDevice.requestAccess(for: .audio)
            async let speech = Self.requestSpeechAuthorization()
            (allowed, status) = await (microphone, speech)
        } else {
            allowed = await AVCaptureDevice.requestAccess(for: .audio)
            status = await Self.requestSpeechAuthorization()
        }
        try Task.checkCancellation()
        guard id == session else { throw CancellationError() }
        guard allowed, status == .authorized else { throw Failure.permission }
        guard let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              speechRecognizer.isAvailable,
              speechRecognizer.supportsOnDeviceRecognition else { throw Failure.offline }
        guard AudioInput.hasAvailableDevice else { throw Failure.input }

        recognizer = speechRecognizer
        capture.onLevel = { [weak self] level, time in
            guard let self, self.session == id else { return }
            self.pause.sample(rms: level, at: time)
            self.observeVoice(rms: level, at: time)
            self.levelHandler?(level, time)
        }
        let ear = tap
        do {
            try listen(update: update, failure: failure)
            try capture.start { buffer in
                ear.lock.lock()
                let request = ear.request
                ear.lock.unlock()
                request?.append(buffer)
            }
        } catch {
            stop()
            throw Failure.input
        }
    }

    func stop() {
        session = UUID()
        utterance = UUID()
        continuous = false
        capture.stop()
        tap.lock.lock()
        let request = tap.request
        tap.request = nil
        tap.lock.unlock()
        request?.endAudio()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
    }

    private func observeVoice(rms: Float, at time: TimeInterval) {
        guard rms.isFinite, rms >= 0 else { return }
        let decibels = 20 * log10(max(rms, 0.00001))
        if decibels > -35 {
            if !voiced || voiceBegan == nil { voiceBegan = time }
            voiced = true
            lastVoice = time
        } else if voiced, time - (lastVoice ?? time) > 0.25 {
            voiced = false
        }
    }

    private func listen(update: @escaping (String, Bool, Bool) -> Void,
                        failure: @escaping (String) -> Void) throws {
        guard let recognizer else { throw Failure.input }
        let id = session
        let turn = UUID()
        utterance = turn
        reportedPartial = false
        let stream = SFSpeechAudioBufferRecognitionRequest()
        stream.requiresOnDeviceRecognition = true
        stream.shouldReportPartialResults = true
        stream.contextualStrings = ["Ask", "Follow up", "Point to", "Click", "Scroll down", "Scroll up"]
        tap.lock.lock()
        tap.request = stream
        tap.lock.unlock()
        recognition = recognizer.recognitionTask(with: stream) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let failed = error != nil
            let needsReview = final && SpeechTurn.requiresReview(words ?? "",
                confidences: result?.bestTranscription.segments.map(\.confidence) ?? [],
                alternatives: result?.transcriptions.dropFirst().map(\.formattedString) ?? [])
            Task { @MainActor in
                guard let self, self.session == id, self.utterance == turn else { return }
                if failed && !final {
                    if self.continuous { self.finishUtterance() }
                    else { self.stop() }
                    failure("Dictation stopped. Try speaking again.")
                } else if let words {
                    if !words.isEmpty {
                        let uptime = ProcessInfo.processInfo.systemUptime
                        if !self.reportedPartial, let began = self.voiceBegan {
                            Timings.metric("speech_first_partial", max(0, uptime - began) * 1000)
                            self.reportedPartial = true
                            self.voiceBegan = nil
                        }
                        if final, let lastVoice = self.lastVoice {
                            Timings.metric("speech_final_after_voice", max(0, uptime - lastVoice) * 1000)
                        }
                    }
                    if final {
                        if self.continuous { self.finishUtterance() }
                        else { self.stop() }
                    }
                    update(words, final, needsReview)
                } else if final {
                    self.stop()
                    failure("No speech detected. Try again.")
                }
            }
        }
    }
}
