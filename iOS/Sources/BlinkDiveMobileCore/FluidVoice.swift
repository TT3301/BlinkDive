import AVFoundation
import FluidAudio

/// On-device streaming recognition through Parakeet EOU on the Neural Engine.
/// The model warms in the background; audio fed from the capture tap is
/// buffered thread-safely and drained in capture order onto the actor, so the
/// audio thread never waits on inference. English only: callers gate on locale.
public actor FluidVoice {
    public static let shared = FluidVoice()

    /// Buffers captured on the real-time audio thread, in arrival order.
    private final class Tap: @unchecked Sendable {
        private let lock = NSLock()
        private var buffers: [AVAudioPCMBuffer] = []

        func push(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            buffers.append(buffer)
            lock.unlock()
        }

        func pop() -> AVAudioPCMBuffer? {
            lock.lock()
            defer { lock.unlock() }
            return buffers.isEmpty ? nil : buffers.removeFirst()
        }

        var isEmpty: Bool {
            lock.lock()
            defer { lock.unlock() }
            return buffers.isEmpty
        }

        func clear() {
            lock.lock()
            buffers.removeAll()
            lock.unlock()
        }
    }

    nonisolated private let tap = Tap()

    private var manager: StreamingEouAsrManager?
    private var loading = false
    private var draining = false

    public private(set) var ready = false

    private init() {}

    public func warm() {
        guard manager == nil, !loading else { return }
        loading = true
        Task {
            defer { self.loading = false }
            do {
                let streaming = StreamingEouAsrManager(chunkSize: .ms160, eouDebounceMs: 600)
                try await streaming.loadModels()
                self.manager = streaming
                self.ready = true
            } catch {
                self.manager = nil
            }
        }
    }

    /// Thread-safe feed callable synchronously from the audio tap.
    nonisolated public func feed(_ buffer: AVAudioPCMBuffer) {
        tap.push(buffer)
        Task { await self.drain() }
    }

    private func drain() async {
        guard !draining else { return }
        draining = true
        while let next = tap.pop() {
            do {
                try await manager?.appendAudio(next)
                try await manager?.processBufferedAudio()
            } catch {
                ready = false
                manager = nil
                tap.clear()
                draining = false
                return
            }
        }
        draining = false
        // A buffer that arrived during the final pop must not be stranded
        // when the speaker stops talking right after it.
        if !tap.isEmpty { await drain() }
    }

    public func begin(partial: @escaping @Sendable (String) -> Void,
                      final: @escaping @Sendable (String) -> Void) async -> Bool {
        guard let manager else { return false }
        await manager.setPartialCallback(partial)
        await manager.setEouCallback(final)
        await manager.reset()
        return true
    }

    public func finish() async {
        _ = try? await manager?.finish()
    }

    public func reset() async {
        tap.clear()
        await manager?.reset()
    }
}
