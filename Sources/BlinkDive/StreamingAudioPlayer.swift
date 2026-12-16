@preconcurrency import AVFoundation
import Foundation

/// Low-latency 24 kHz PCM output for a realtime voice session.
/// Buffers are never copied through the main actor after conversion; completion
/// callbacks only update playback state.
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
    private var remainder = Data()
    private var active = false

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
        remainder.append(data)
        let frameCount = remainder.count / MemoryLayout<Int16>.size
        let byteCount = frameCount * MemoryLayout<Int16>.size
        guard frameCount > 0 else { return }
        let bytes = remainder.prefix(byteCount)
        remainder = Data(remainder.dropFirst(byteCount))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let channel = buffer.floatChannelData?[0] else { return }
        bytes.withUnsafeBytes { raw in
            guard let input = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for frame in 0..<frameCount {
                let low = UInt16(input[frame * 2])
                let high = UInt16(input[frame * 2 + 1]) << 8
                channel[frame] = Float(Int16(bitPattern: low | high)) / 32768
            }
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        pending += 1
        updateActive()
        let id = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == id, self.pending > 0 else { return }
                self.pending -= 1
                self.updateActive()
            }
        }
    }

    func interrupt() {
        generation = UUID()
        pending = 0
        remainder.removeAll()
        if player.isPlaying { player.stop() }
        if engine.isRunning { player.play() }
        updateActive()
    }

    func stop() {
        interrupt()
        engine.stop()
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
