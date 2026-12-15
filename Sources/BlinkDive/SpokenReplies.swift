import AVFoundation

@MainActor
final class SpokenReplies: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?
    private var completion: (() -> Void)?
    private var timing: Timings?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func play(_ message: String, finished: @escaping () -> Void) {
        stop()
        let utterance = AVSpeechUtterance(string: message)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        current = utterance
        completion = finished
        timing = Timings()
        synthesizer.speak(utterance)
    }

    func stop() {
        guard current != nil else { return }
        current = nil
        completion = nil
        timing = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let current, ObjectIdentifier(current) == id else { return }
            timing?.record("speech_output_start")
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        complete(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        complete(ObjectIdentifier(utterance))
    }

    private nonisolated func complete(_ id: ObjectIdentifier) {
        Task { @MainActor in
            // A cancelled utterance can finish after the next reply has started.
            guard let current, ObjectIdentifier(current) == id else { return }
            self.current = nil
            timing = nil
            let finished = completion
            completion = nil
            finished?()
        }
    }
}
