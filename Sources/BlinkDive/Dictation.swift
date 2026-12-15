import Accelerate
@preconcurrency import AVFoundation
import DiveCore
import Speech

private final class EarTap: @unchecked Sendable {
    let lock = NSLock()
    var request: SFSpeechAudioBufferRecognitionRequest?
}

@MainActor
final class Dictation {
    private let engine = AVAudioEngine()
    private let tap = EarTap()
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var hasTap = false
    private var session = UUID()
    private var utterance = UUID()
    private var continuous = false
    private(set) var pause = SpeechPause()
    var onLevel: ((Float, TimeInterval) -> Void)?

    enum Failure: LocalizedError {
        case permission, offline, input
        var errorDescription: String? {
            switch self {
            case .permission: return "Allow microphone and speech access in System Settings."
            case .offline: return "On-device English dictation is unavailable. Use the keyboard."
            case .input: return "No microphone input available."
            }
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
        if engine.isRunning { engine.stop() }
        if hasTap { engine.inputNode.removeTap(onBus: 0) }
        hasTap = false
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
        guard continuous, hasTap, engine.isRunning, recognizer != nil else { throw Failure.input }
        finishUtterance()
        try listen(update: update, failure: failure)
    }

    func start(continuous live: Bool = false, update: @escaping (String, Bool, Bool) -> Void,
               failure: @escaping (String) -> Void) async throws {
        stop()
        continuous = live
        pause = SpeechPause()
        let id = session
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        try Task.checkCancellation()
        guard id == session else { throw CancellationError() }
        guard allowed else { throw Failure.permission }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        guard id == session else { throw CancellationError() }
        guard status == .authorized else { throw Failure.permission }
        guard let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              speechRecognizer.isAvailable,
              speechRecognizer.supportsOnDeviceRecognition else { throw Failure.offline }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw Failure.input }
        recognizer = speechRecognizer
        let ear = tap
        do {
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                ear.lock.lock()
                let request = ear.request
                ear.lock.unlock()
                request?.append(buffer)
                guard let samples = buffer.floatChannelData, buffer.frameLength > 0 else { return }
                var level: Float = 0
                for channel in 0..<Int(buffer.format.channelCount) {
                    var rms: Float = 0
                    vDSP_rmsqv(samples[channel], buffer.stride, &rms, vDSP_Length(buffer.frameLength))
                    level = max(level, rms)
                }
                let time = ProcessInfo.processInfo.systemUptime
                Task { @MainActor [level] in
                    guard let self, self.session == id else { return }
                    self.pause.sample(rms: level, at: time)
                    self.onLevel?(level, time)
                }
            }
            hasTap = true
            try listen(update: update, failure: failure)
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw Failure.input
        }
    }

    func stop() {
        session = UUID()
        utterance = UUID()
        continuous = false
        if engine.isRunning { engine.stop() }
        if hasTap { engine.inputNode.removeTap(onBus: 0) }
        hasTap = false
        engine.reset()
        tap.lock.lock()
        let request = tap.request
        tap.request = nil
        tap.lock.unlock()
        request?.endAudio()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
    }

    private func listen(update: @escaping (String, Bool, Bool) -> Void,
                        failure: @escaping (String) -> Void) throws {
        guard let recognizer else { throw Failure.input }
        let id = session
        let turn = UUID()
        utterance = turn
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
