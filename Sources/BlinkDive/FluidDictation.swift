import AVFoundation
import FluidAudio

/// Streaming speech recognition on the Apple Neural Engine via FluidAudio's
/// Parakeet EOU model. It replaces silence-heuristic endpointing with
/// model-based end-of-utterance detection and streams partial transcripts at
/// chunk rate (160 ms), so commands resolve earlier than with the system
/// recognizer.
///
/// The engine is a progressive enhancement. The model downloads once in the
/// background; until it is resident, dictation keeps using Apple Speech. A
/// runtime failure marks the engine unavailable for the rest of the session
/// and the next utterance falls back to Apple Speech again.
@MainActor
final class FluidEngine {
    static let shared = FluidEngine()

    enum State: Equatable {
        case idle
        case loading
        case ready
        case unavailable
    }

    private(set) var state: State = .idle
    private var manager: StreamingEouAsrManager?
    private var loadTask: Task<Void, Never>?

    private init() {}

    /// Start downloading and loading the streaming model in the background.
    /// Idempotent; safe to call on every dictation start.
    func warm() {
        switch state {
        case .ready, .loading: return
        case .idle, .unavailable: break
        }
        guard loadTask == nil else { return }
        state = .loading
        loadTask = Task { [weak self] in
            do {
                let streaming = StreamingEouAsrManager(chunkSize: .ms160, eouDebounceMs: 600)
                try await streaming.loadModels()
                await MainActor.run {
                    guard let self else { return }
                    self.manager = streaming
                    self.state = .ready
                    self.loadTask = nil
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.state = .unavailable
                    self.loadTask = nil
                }
            }
        }
    }

    /// A resident manager ready for a new utterance, or nil while the model is
    /// still loading or unavailable. The caller feeds audio and consumes
    /// callbacks; ownership stays here so the model never reloads.
    func resident() -> StreamingEouAsrManager? {
        state == .ready ? manager : nil
    }

    func markUnavailable() {
        state = .unavailable
    }
}
