import Accelerate
import AVFoundation
import DiveCore
import Speech

@MainActor
final class Dictation {
    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var hasTap = false
    private var session = UUID()
    private(set) var pause = SpeechPause()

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

    // End the input stream without cancelling the pending final transcription.
    func finishAudio() {
        if engine.isRunning { engine.stop() }
        if hasTap { engine.inputNode.removeTap(onBus: 0) }
        hasTap = false
        request?.endAudio()
        request = nil
    }

    func start(update: @escaping (String, Bool, Bool) -> Void, failure: @escaping (String) -> Void) async throws {
        stop()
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
        let stream = SFSpeechAudioBufferRecognitionRequest()
        stream.requiresOnDeviceRecognition = true
        stream.shouldReportPartialResults = true
        stream.contextualStrings = ["Ask", "Follow up", "Point to", "Click", "Scroll down", "Scroll up"]

        recognizer = speechRecognizer
        request = stream
        do {
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                stream.append(buffer)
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
                }
            }
            hasTap = true
            recognition = speechRecognizer.recognitionTask(with: stream) { [weak self] result, error in
                let words = result?.bestTranscription.formattedString
                let final = result?.isFinal ?? false
                let failed = error != nil
                let needsReview = final && SpeechTurn.requiresReview(words ?? "",
                    confidences: result?.bestTranscription.segments.map(\.confidence) ?? [],
                    alternatives: result?.transcriptions.dropFirst().map(\.formattedString) ?? [])
                Task { @MainActor in
                    guard let self, self.session == id else { return }
                    if failed && !final {
                        self.stop()
                        failure("Dictation stopped. Try speaking again.")
                    } else if let words {
                        if final { self.stop() }
                        update(words, final, needsReview)
                    } else if final {
                        self.stop()
                        failure("No speech detected. Try again.")
                    }
                }
            }
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw Failure.input
        }
    }

    func stop() {
        session = UUID()
        if engine.isRunning { engine.stop() }
        if hasTap { engine.inputNode.removeTap(onBus: 0) }
        hasTap = false
        engine.reset()
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
        recognizer = nil
    }
}
