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
        if AudioInjection.path != nil { return true }
        return !session.devices.isEmpty
    }
}

/// Test support: when BLINKDIVE_AUDIO_INJECT names a 16-bit mono WAV file,
/// capture reads it instead of the microphone, paced in real time, followed
/// by silence. This exercises the full voice pipeline — recognition,
/// endpointing, confidence gating — on machines with no audio input device.
enum AudioInjection {
    static var path: String? {
        guard let value = ProcessInfo.processInfo.environment["BLINKDIVE_AUDIO_INJECT"],
              !value.isEmpty, FileManager.default.fileExists(atPath: value) else { return nil }
        return value
    }

    static func loadWav(_ path: String) -> (samples: [Float], rate: Double)? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count > 44 else { return nil }
        var offset = 12
        var rate: Double = 16000
        while offset + 8 <= data.count {
            let chunkID = data[offset..<offset + 4]
            let size = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self) })
            if chunkID == Data("fmt ".utf8), offset + 8 + size <= data.count {
                let rateBits = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 12, as: UInt32.self) }
                rate = Double(rateBits)
            }
            if chunkID == Data("data".utf8) {
                let start = offset + 8
                let count = min(size, data.count - start) / 2
                var floats = [Float]()
                floats.reserveCapacity(count)
                data.withUnsafeBytes { ptr in
                    for i in 0..<count {
                        floats.append(Float(ptr.loadUnaligned(fromByteOffset: start + i * 2, as: Int16.self)) / 32768)
                    }
                }
                return (floats, rate)
            }
            offset += 8 + size + (size % 2)
        }
        return nil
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
    private var injecting = false
    private var session = UUID()
    private(set) var usesVoiceProcessing = false
    var onLevel: ((Float, TimeInterval) -> Void)?

    var isRunning: Bool { injecting || (hasTap && engine.isRunning) }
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
        if let path = AudioInjection.path {
            try startInjected(path: path, onBuffer: onBuffer)
            return
        }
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
        injecting = false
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

    private func startInjected(path: String, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        guard let (samples, rate) = AudioInjection.loadWav(path),
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { throw Failure.input }
        injecting = true
        let id = session
        let chunkFrames = 512
        let pace = Double(chunkFrames) / rate
        Timings.event("audio_injected")
        Thread.detachNewThread { [weak self] in
            var offset = 0
            var announcedEnd = false
            let startedAt = ProcessInfo.processInfo.systemUptime
            while true {
                let atEnd = offset >= samples.count
                let frames = atEnd ? chunkFrames : min(chunkFrames, samples.count - offset)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
                buffer.frameLength = AVAudioFrameCount(frames)
                if let channel = buffer.floatChannelData?[0] {
                    for i in 0..<frames {
                        channel[i] = atEnd ? 0 : samples[offset + i]
                    }
                }
                let time = ProcessInfo.processInfo.systemUptime
                if let level = AudioCapture.level(of: buffer) {
                    Task { @MainActor [level] in
                        guard let self, self.session == id else { return }
                        self.onLevel?(level, time)
                    }
                }
                onBuffer(buffer)
                offset += frames
                if !announcedEnd, offset >= samples.count {
                    announcedEnd = true
                    Task { @MainActor in Timings.event("inject_end") }
                }
                // Pace against the absolute clock: per-chunk sleeps overshoot
                // and the drift would masquerade as endpointing latency.
                let deadline = startedAt + Double(offset) / rate
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
                // Liveness is checked against the main actor only once a
                // second: synchronizing every chunk would couple injection
                // pacing to main-thread load, which real capture never has.
                if offset % (chunkFrames * 32) < chunkFrames {
                    var stillActive = true
                    let semaphore = DispatchSemaphore(value: 0)
                    Task { @MainActor in
                        stillActive = self?.injecting == true && self?.session == id
                        semaphore.signal()
                    }
                    semaphore.wait()
                    if !stillActive { return }
                }
            }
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
