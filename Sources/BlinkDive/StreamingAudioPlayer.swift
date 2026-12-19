@preconcurrency import AVFoundation
import Foundation

private final class PCMStreamConverter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "BlinkDive.GeminiPCM", qos: .userInteractive)
    private let format: AVAudioFormat
    private var remainder = Data()

    init(format: AVAudioFormat) {
        self.format = format
    }

    func enqueue(_ data: Data, generation: UUID,
                 completion: @escaping (UUID, AVAudioPCMBuffer) -> Void) {
        queue.async {
            self.remainder.append(data)
            let frameCount = self.remainder.count / MemoryLayout<Int16>.size
            let byteCount = frameCount * MemoryLayout<Int16>.size
            guard frameCount > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: self.format,
                                                frameCapacity: AVAudioFrameCount(frameCount)),
                  let channel = buffer.floatChannelData?[0] else { return }
            let bytes = self.remainder.prefix(byteCount)
            self.remainder = Data(self.remainder.dropFirst(byteCount))
            bytes.withUnsafeBytes { raw in
                guard let input = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for frame in 0..<frameCount {
                    let low = UInt16(input[frame * 2])
                    let high = UInt16(input[frame * 2 + 1]) << 8
                    channel[frame] = Float(Int16(bitPattern: low | high)) / 32768
                }
            }
            buffer.frameLength = AVAudioFrameCount(frameCount)
            completion(generation, buffer)
        }
    }

    func reset() {
        queue.async { self.remainder.removeAll() }
    }
}

/// Low-latency 24 kHz PCM output for a realtime voice session.
/// PCM conversion stays on a serial realtime queue; the main actor only starts
/// the engine, schedules already-converted buffers and updates playback state.
@MainActor
final class StreamingAudioPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private var configured = false
    private var unsupportedFormat = false
    private var outputRetryAt: TimeInterval = 0
    private var nextOutputReportAt: TimeInterval = 0
    private var pending = 0
    private var generation = UUID()
    private lazy var converter = PCMStreamConverter(format: format)
    private var active = false
    private var preroll = [AVAudioPCMBuffer]()
    private var prerollFrames = 0
    private var prerollTask: Task<Void, Never>?
    private let prerollTargetFrames = 1_920

    var onActiveChange: ((Bool) -> Void)?
    var onFailure: ((String) -> Void)?

    init() {
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000,
                               channels: 1, interleaved: false)!
    }

    func enqueue(_ data: Data, mimeType: String) {
        guard !unsupportedFormat, !data.isEmpty else { return }
        guard Self.rate(in: mimeType) == 24_000 else {
            unsupportedFormat = true
            onFailure?("Unsupported Gemini audio format.")
            return
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        guard uptime >= outputRetryAt else { return }
        do { try start() } catch {
            outputRetryAt = uptime + 1
            if uptime >= nextOutputReportAt {
                nextOutputReportAt = uptime + 5
                onFailure?("No audio output available for Gemini Live.")
            }
            return
        }
        let id = generation
        converter.enqueue(data, generation: id) { [weak self] generation, buffer in
            Task { @MainActor in
                self?.schedule(buffer, generation: generation)
            }
        }
    }

    func interrupt() {
        generation = UUID()
        pending = 0
        preroll.removeAll()
        prerollFrames = 0
        prerollTask?.cancel()
        prerollTask = nil
        converter.reset()
        if player.isPlaying { player.stop() }
        if engine.isRunning { player.play() }
        updateActive()
    }

    func stop() {
        interrupt()
        engine.stop()
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, generation id: UUID) {
        guard generation == id, !unsupportedFormat else { return }
        if pending == 0 {
            preroll.append(buffer)
            prerollFrames += Int(buffer.frameLength)
            if prerollFrames >= prerollTargetFrames {
                flushPreroll(generation: id)
            } else {
                schedulePrerollFlush(generation: id)
            }
            return
        }
        scheduleNow(buffer, generation: id)
    }

    private func schedulePrerollFlush(generation id: UUID) {
        guard prerollTask == nil else { return }
        prerollTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            self?.flushPreroll(generation: id)
        }
    }

    private func flushPreroll(generation id: UUID) {
        guard generation == id else { return }
        prerollTask?.cancel()
        prerollTask = nil
        let buffers = preroll
        preroll.removeAll()
        prerollFrames = 0
        for buffer in buffers { scheduleNow(buffer, generation: id) }
    }

    private func scheduleNow(_ buffer: AVAudioPCMBuffer, generation id: UUID) {
        guard generation == id, !unsupportedFormat else { return }
        pending += 1
        updateActive()
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == id, self.pending > 0 else { return }
                self.pending -= 1
                self.updateActive()
            }
        }
    }

    private func start() throws {
        if !configured {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            configured = true
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        if !player.isPlaying { player.play() }
    }

    private func updateActive() {
        let playing = pending > 0
        guard playing != active else { return }
        active = playing
        onActiveChange?(playing)
    }

    private static func rate(in mimeType: String) -> Double? {
        guard let match = mimeType.range(of: #"(?:^|[;,\s])rate=([0-9]+(?:\.[0-9]+)?)"#,
                                         options: .regularExpression) else {
            return mimeType.hasPrefix("audio/pcm") ? 24_000 : nil
        }
        let value = mimeType[match].split(separator: "=").last.map(String.init)
        return value.flatMap(Double.init)
    }
}
