import AVFoundation
import Speech

@MainActor
final class Dictation {
    private let engine = AVAudioEngine()
    private var recognition: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var hasTap = false
    private var session = UUID()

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

    func start(update: @escaping (String, Bool) -> Void, failure: @escaping (String) -> Void) async throws {
        stop()
        let id = session
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard id == session else { throw CancellationError() }
        guard allowed else { throw Failure.permission }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard id == session else { throw CancellationError() }
        guard status == .authorized else { throw Failure.permission }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition else { throw Failure.offline }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw Failure.input }
        let stream = SFSpeechAudioBufferRecognitionRequest()
        stream.requiresOnDeviceRecognition = true
        stream.shouldReportPartialResults = true
        stream.contextualStrings = ["Ask", "Follow up", "Point to", "Click", "Scroll down", "Scroll up"]
        request = stream
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            stream.append(buffer)
        }
        hasTap = true
        recognition = recognizer.recognitionTask(with: stream) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            Task { @MainActor in
                guard self?.session == id else { return }
                if let words { update(words, final) }
                else if let error { failure(error.localizedDescription) }
            }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        session = UUID()
        if engine.isRunning { engine.stop() }
        if hasTap { engine.inputNode.removeTap(onBus: 0) }
        hasTap = false
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
    }
}
