import Accelerate
@preconcurrency import AVFoundation
import Foundation

enum AudioInput {
    static var hasAvailableDevice: Bool {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return !session.devices.isEmpty
    }
}

/// Owns the single AVAudioEngine input tap used by a live voice session.
/// Keeping capture separate from recognition and network streaming gives both
/// live backends the same device validation, tap format and level timestamps.
@MainActor
final class AudioCapture {
    enum Failure: LocalizedError {
        case input
        var errorDescription: String? { "No microphone input available. Connect or enable a microphone." }
    }

    private static let tapBufferSize: AVAudioFrameCount = 512
    private let engine = AVAudioEngine()
    private var hasTap = false
    private var session = UUID()
    private(set) var usesVoiceProcessing = false
    var onLevel: ((Float, TimeInterval) -> Void)?

    var isRunning: Bool { hasTap && engine.isRunning }
    var inputFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    /// Configure input before a client reads `inputFormat`. Voice processing
    /// supplies echo cancellation, noise suppression and gain control when the
    /// audio device supports it. It can only be changed while the engine is stopped.
    func prepareInput() throws {
        guard AudioInput.hasAvailableDevice else { throw Failure.input }
        if !usesVoiceProcessing {
            usesVoiceProcessing = (try? engine.inputNode.setVoiceProcessingEnabled(true)) != nil
        }
        let format = inputFormat
        guard format.channelCount > 0, format.sampleRate > 0 else { throw Failure.input }
    }

    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        stopCapture(resetVoiceProcessing: false)
        try prepareInput()
        let input = engine.inputNode
        let id = session
        input.installTap(onBus: 0, bufferSize: Self.tapBufferSize, format: nil) { [weak self] buffer, _ in
            let time = ProcessInfo.processInfo.systemUptime
            if let level = Self.level(of: buffer) {
                Task { @MainActor [level] in
                    guard let self, self.session == id else { return }
                    self.onLevel?(level, time)
                }
            }
            onBuffer(buffer)
        }
        hasTap = true
        do {
            engine.prepare()
            try engine.start()
            Timings.event(usesVoiceProcessing ? "voice_processing_on" : "voice_processing_off")
            guard id == session else { throw CancellationError() }
        } catch {
            stop()
            throw Failure.input
        }
    }

    func stop() {
        stopCapture(resetVoiceProcessing: true)
    }

    private func stopCapture(resetVoiceProcessing: Bool) {
        session = UUID()
        if engine.isRunning { engine.stop() }
        if hasTap { engine.inputNode.removeTap(onBus: 0) }
        hasTap = false
        if resetVoiceProcessing, usesVoiceProcessing {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
            usesVoiceProcessing = false
        }
        engine.reset()
        if !resetVoiceProcessing, usesVoiceProcessing {
            usesVoiceProcessing = (try? engine.inputNode.setVoiceProcessingEnabled(true)) != nil
        }
    }

    private static func level(of buffer: AVAudioPCMBuffer) -> Float? {
        guard buffer.frameLength > 0 else { return nil }
        if let samples = buffer.floatChannelData {
            var level: Float = 0
            let interleaved = buffer.format.isInterleaved
            for channel in 0..<Int(buffer.format.channelCount) {
                var rms: Float = 0
                let pointer = interleaved ? samples[0] + channel : samples[channel]
                let stride = interleaved ? Int(buffer.format.channelCount) : buffer.stride
                vDSP_rmsqv(pointer, stride, &rms, vDSP_Length(buffer.frameLength))
                level = max(level, rms)
            }
            return level
        }
        guard let samples = buffer.int16ChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        let interleaved = buffer.format.isInterleaved
        var level: Float = 0
        for channel in 0..<channels {
            var sum: Float = 0
            let pointer = interleaved ? samples[0] : samples[channel]
            for frame in 0..<frames {
                let index = interleaved ? frame * channels + channel : frame
                let value = Float(pointer[index]) / 32768
                sum += value * value
            }
            level = max(level, (sum / Float(frames)).squareRoot())
        }
        return level
    }
}
