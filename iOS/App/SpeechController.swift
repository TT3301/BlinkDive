@preconcurrency import AVFoundation
import BlinkDiveMobileCore
import Speech
import UIKit
import os

/// Converts serialized audio-tap buffers to 16 kHz mono Int16 for Earlybird's
/// lock-free feed. State is confined to the single real-time tap thread.
nonisolated private final class EarlybirdAudioTap: @unchecked Sendable {
    var converter: AVAudioConverter?
    var scratch: AVAudioPCMBuffer?
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)!
    var feed: (@Sendable ([Int16]) -> Void)?
    var active = false

    init() {}

    func process(_ buffer: AVAudioPCMBuffer) {
        guard active, let feed, buffer.frameLength > 0 else { return }
        if converter == nil
            || converter?.inputFormat.sampleRate != buffer.format.sampleRate
            || converter?.inputFormat.channelCount != buffer.format.channelCount {
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        guard let converter else { return }
        let ratio = 16000.0 / max(1.0, buffer.format.sampleRate)
        let frames = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64
        if scratch == nil || (scratch?.frameCapacity ?? 0) < frames {
            scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(4096, frames))
        }
        guard let scratch else { return }
        scratch.frameLength = scratch.frameCapacity
        var provided = false
        var error: NSError?
        let status = converter.convert(to: scratch, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, scratch.frameLength > 0,
              let ptr = scratch.int16ChannelData?[0] else { return }
        feed(Array(UnsafeBufferPointer(start: ptr, count: Int(scratch.frameLength))))
    }
}

@MainActor
final class SpeechController: NSObject, ObservableObject {
    @Published private(set) var normalizedAudioLevel: CGFloat = 0
    @Published private(set) var preparation: String?
    var onPartialTranscript: ((String) -> Void)?
    var onFinalUtterance: ((String) -> Void)?
    var onSpokenStop: (() -> Void)?
    var onFinishedSpeaking: ((UInt64) -> Void)?
    var onFailure: ((String) -> Void)?
    var onListening: (() -> Void)?

    var liveEnabled = true
    /// Defaults to on-device Apple Speech (`SpeechTranscriber` / on-device `SFSpeechRecognizer`)
    /// so BlinkDive Live runs natively on Apple AI without requiring third-party speech downloads.
    var preferAppleSpeech = true
    var onBargeIn: (() -> Void)?
    // Compile the same gate and acoustic pause estimator as BlinkDive on macOS.
    private var liveGate = LiveGate()
    private var pause = SpeechPause()
    private var onset = LiveOnset()
    private var turn = 0
    private var bufferingInterruption = false
    private var monitorID: UUID?
    private var echoProcessed = false
    private var prefix: [AVAudioPCMBuffer] = []
    private var keepPrefix = false

    private lazy var audioEngine = AVAudioEngine()
    private lazy var synthesizer: AVSpeechSynthesizer = {
        let voice = AVSpeechSynthesizer()
        voice.delegate = self
        return voice
    }()
    private var audioSessionActive = false
    private var spokenTurn: (utterance: AVSpeechUtterance, generation: UInt64)?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var listeningTask: Task<Void, Never>?
    private var finishStream: (() -> Void)?
    private var speechTurn = SpokenRequest()
    private var silenceTask: Task<Void, Never>?
    private var renewDictation: Task<Void, Never>?
    private var latestCommandText = ""
    private var sessionID = UUID()
    private var hasTap = false
    private var locale = Locale.current
    private let earlybirdTap = EarlybirdAudioTap()
    private var earlybirdActive = false
    private var earlybirdForwarded = ""
    // Keep a single audio route for a hands-free task. No samples go to the
    // recognizer while the assistant thinks or speaks.
    private typealias Consumer = (AVAudioPCMBuffer) -> Void
    private let receiver = OSAllocatedUnfairLock<Consumer?>(uncheckedState: nil)
    var hasActiveInput: Bool { hasTap && audioEngine.isRunning }
    var onInterruption: (() -> Void)?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(audioInterrupted(_:)),
            name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted),
            name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(routeChanged),
            name: AVAudioSession.routeChangeNotification, object: nil)
    }

    @objc nonisolated private func routeChanged(_ notice: Notification) {
        let reason = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { interrupted() }
    }

    @objc nonisolated private func audioInterrupted(_ notice: Notification) {
        let type = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        if type == AVAudioSession.InterruptionType.began.rawValue { interrupted() }
    }

    @objc nonisolated private func interrupted() {
        Task { @MainActor [weak self] in
            guard let self, self.audioSessionActive else { return }
            self.onInterruption?()
        }
    }

    func startListening(locale: Locale) {
        stopSpeaking()
        stopListening(keepingInput: hasActiveInput)
        pause = SpeechPause()
        turn &+= 1
        self.locale = locale
        speechTurn = SpokenRequest()
        preparation = "Preparing microphone…"
        let id = sessionID
        listeningTask = Task {
            guard await AVAudioApplication.requestRecordPermission() else {
                fail("Allow microphone access in Settings to use voice.", id: id)
                return
            }
            guard id == sessionID else { return }
            do {
                // When preferAppleSpeech is off, English voice can opt into Earlybird / Parakeet EOU.
                // By default BlinkDive Live prioritizes on-device Apple Speech AI first.
                if !preferAppleSpeech && locale.language.languageCode?.identifier.hasPrefix("en") == true {
                    if EarlybirdLocalSTT.isAvailableOnDisk() {
                        do {
                            try await transcribeEarlybird(id: id)
                            return
                        } catch {
                            guard id == sessionID else { return }
                            if preparation == nil || UIApplication.shared.applicationState != .active { throw error }
                            finishStream?()
                            finishStream = nil
                        }
                    }
                    Task { await FluidVoice.shared.warm() }
                    if await FluidVoice.shared.ready {
                        do {
                            try await transcribeFluid(id: id)
                            return
                        } catch {
                            guard id == sessionID else { return }
                            if preparation == nil || UIApplication.shared.applicationState != .active { throw error }
                            finishStream?()
                            finishStream = nil
                        }
                    }
                }
                if #available(iOS 26.0, *), SpeechTranscriber.isAvailable,
                   let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                    try Task.checkCancellation()
                    do {
                        try await transcribe(locale: supported, id: id)
                        return
                    } catch {
                        // Only fall back before capturing. Never submit a partial turn on failure.
                        guard id == sessionID else { return }
                        if preparation == nil || UIApplication.shared.applicationState != .active { throw error }
                        finishStream?()
                        finishStream = nil
                    }
                }
                try Task.checkCancellation()
                try await startDictation(locale: locale, id: id)
            } catch {
                fail(error.localizedDescription, id: id)
            }
        }
    }

    private func transcribeEarlybird(id: UUID) async throws {
        preparation = "Preparing voice…"
        let input = try microphoneFormat()
        let controller = EarlybirdLocalSTT.shared
        earlybirdTap.feed = controller.makeAudioFeedHandler()
        earlybirdTap.active = false
        let started = await controller.startStreaming { [weak self] update in
            guard let self, self.sessionID == id else { return }
            let words = update.text
            guard !words.isEmpty else { return }
            // Trailing punctuation oscillates as silence settles; forwarding
            // every flicker would endlessly re-arm the pause commit timer.
            let folding = words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:"))
            guard folding != self.earlybirdForwarded else { return }
            self.earlybirdForwarded = folding
            self.handleTranscript(words, isFinal: false)
        }
        guard started else { throw VoiceError.unsupported }
        await controller.setCommandActive(true)
        earlybirdActive = true
        try capture(format: input, id: id) { [earlybirdTap] buffer in
            earlybirdTap.process(buffer)
            return true
        }
        earlybirdTap.active = true
        finishStream = { [weak self] in
            guard let self else { return }
            self.earlybirdTap.active = false
        }
    }

    private func transcribeFluid(id: UUID) async throws {
        preparation = "Preparing voice…"
        let input = try microphoneFormat()
        let installed = await FluidVoice.shared.begin(
            partial: { text in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == id else { return }
                    self.handleTranscript(text, isFinal: false)
                }
            },
            final: { text in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == id else { return }
                    self.handleTranscript(text, isFinal: true)
                    // The stream survives utterances in continuous listening:
                    // rearm recognition without rebinding the callbacks.
                    if self.liveEnabled, self.sessionID == id {
                        Task { await FluidVoice.shared.reset() }
                    }
                }
            })
        guard installed else { throw VoiceError.unsupported }
        try capture(format: input, id: id) { buffer in
            FluidVoice.shared.feed(buffer)
            return true
        }
        finishStream = {
            Task { await FluidVoice.shared.finish() }
        }
    }

    @available(iOS 26.0, *)
    private func transcribe(locale: Locale, id: UUID) async throws {
        let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try Task.checkCancellation()
            preparation = "Downloading Apple speech model…"
            try await install.downloadAndInstall()
        }
        try Task.checkCancellation()
        preparation = "Preparing voice…"
        let input = try microphoneFormat()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: input),
              let converter = AVAudioConverter(from: input, to: format) else {
            throw VoiceError.unsupported
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [module])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(64))
        finishStream = {
            continuation.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
        try await analyzer.start(inputSequence: stream)
        try Task.checkCancellation()
        try capture(format: input, id: id) { buffer in
            let frames = ceil(Double(buffer.frameLength) * format.sampleRate / input.sampleRate)
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
                return false
            }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            guard status != .error else { return false }
            if output.frameLength > 0 {
                if case .dropped = continuation.yield(AnalyzerInput(buffer: output)) { return false }
            }
            return true
        }
        var finalized = ""
        for try await result in module.results {
            guard sessionID == id else { return }
            let transcript = finalized + String(result.text.characters)
            if result.isFinal { finalized = transcript }
            handleTranscript(transcript, isFinal: false)
        }
        fail("Voice input ended. Tap the microphone to try again.", id: id)
    }

    private func startDictation(locale: Locale, id: UUID) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw VoiceError.unsupported
        }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        guard status == .authorized else {
            fail("Allow Speech Recognition in Settings to use voice.", id: id)
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        finishStream = { request.endAudio() }
        try capture(format: microphoneFormat(), id: id) { buffer in
            request.append(buffer)
            return true
        }
        // Legacy on-device recognition limits each individual request.
        // Rotate only at a silent boundary and keep the existing audio tap.
        if liveEnabled {
            renewDictation = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(48)) } catch { return }
                guard let self, self.sessionID == id, self.hasActiveInput,
                      self.latestCommandText.isEmpty,
                      self.pause.isQuiet(at: ProcessInfo.processInfo.systemUptime) else { return }
                self.renewDictation = nil
                self.startListening(locale: self.locale)
            }
        }
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.sessionID == id else { return }
                if let error {
                    self.fail(error.localizedDescription, id: id)
                } else if let result {
                    self.handleTranscript(result.bestTranscription.formattedString, isFinal: result.isFinal)
                }
            }
        }
    }

    private func microphoneFormat() throws -> AVAudioFormat {
        if hasActiveInput { return audioEngine.inputNode.outputFormat(forBus: 0) }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        audioSessionActive = true
        if audioEngine.inputNode.isVoiceProcessingEnabled != liveEnabled {
            try? audioEngine.inputNode.setVoiceProcessingEnabled(liveEnabled)
        }
        echoProcessed = audioEngine.inputNode.isVoiceProcessingEnabled
        let format = audioEngine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceError.noAudio }
        return format
    }

    private func capture(format: AVAudioFormat, id: UUID, consume: @escaping (AVAudioPCMBuffer) -> Bool) throws {
        let node = audioEngine.inputNode
        guard node.outputFormat(forBus: 0) == format else { throw VoiceError.noAudio }
        let process: Consumer = { [weak self] buffer in
            let time = ProcessInfo.processInfo.systemUptime
            let valid = consume(buffer)
            let level = Self.computeLevel(buffer: buffer)
            Task { @MainActor in
                guard let self, id == self.sessionID else { return }
                guard valid else {
                    self.fail(VoiceError.noAudio.localizedDescription, id: id)
                    return
                }
                self.pause.sample(rms: Float(level) / 8, at: time)
                self.normalizedAudioLevel = level
            }
        }
        // Replay only the short onset captured during a real interruption. The mic
        // tap owns its backing store, so monitor buffers are copied before dispatch.
        monitorID = nil
        bufferingInterruption = false
        for sample in prefix where sample.format == format {
            guard consume(sample) else { throw VoiceError.noAudio }
        }
        prefix.removeAll()
        receiver.withLockUnchecked { $0 = process }
        if !hasTap {
            let receiver = self.receiver
            node.installTap(onBus: 0, bufferSize: 512, format: format) { buffer, _ in
                let consume = receiver.withLockUnchecked { $0 }
                consume?(buffer)
            }
            hasTap = true
            audioEngine.prepare()
        }
        if !audioEngine.isRunning {
            do {
                try audioEngine.start()
            } catch {
                receiver.withLockUnchecked { $0 = nil }
                node.removeTap(onBus: 0)
                hasTap = false
                throw error
            }
        }
        preparation = nil
        onListening?()
    }

    private func fail(_ message: String, id: UUID) {
        guard id == sessionID else { return }
        stopListening()
        onFailure?(message)
    }

    private func monitorSpeech(request: String) {
        guard liveEnabled, echoProcessed, hasActiveInput else { return }
        let id = UUID()
        monitorID = id
        liveGate.beginCommand(window: 0, turn: turn, revision: 0, request: request)
        onset = LiveOnset()
        receiver.withLockUnchecked { receiver in
            receiver = { [weak self] buffer in
                let level = Self.computeLevel(buffer: buffer)
                guard !buffer.format.isInterleaved, buffer.frameLength > 0,
                      let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
                      let from = buffer.floatChannelData, let to = copy.floatChannelData else { return }
                copy.frameLength = buffer.frameLength
                for channel in 0..<Int(buffer.format.channelCount) {
                    to[channel].update(from: from[channel], count: Int(buffer.frameLength))
                }
                Task { @MainActor in
                    guard let self, self.monitorID == id else { return }
                    self.prefix.append(copy)
                    let dt = Double(copy.frameLength) / copy.format.sampleRate
                    // Keep sampling across recognizer startup after an interruption.
                    let seconds = self.bufferingInterruption ? 1.2 : 0.32
                    let limit = min(56, max(2, Int(seconds / max(dt, 0.001))))
                    if self.prefix.count > limit { self.prefix.removeFirst() }
                    guard !self.bufferingInterruption else { return }
                    // Echo-processed audio can still have speaker tails. Feed quiet
                    // and sustained events, never the initial playback transient.
                    let sustained = self.onset.sample(level: Double(level), duration: dt)
                    guard level < 0.04 || sustained else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if self.liveGate.sample(rms: Float(level) / 8, at: now) == .onset {
                        self.bufferingInterruption = true
                        self.keepPrefix = true
                        self.onBargeIn?()
                        self.keepPrefix = false
                    }
                }
            }
        }
    }

    func stopListening(keepingInput: Bool = false) {
        earlybirdActive = false
        earlybirdTap.active = false
        earlybirdForwarded = ""
        let request = latestCommandText
        if !keepingInput || !keepPrefix {
            monitorID = nil
            bufferingInterruption = false
            prefix.removeAll()
            receiver.withLockUnchecked { $0 = nil }
        }
        liveGate.reset()
        sessionID = UUID()
        preparation = nil
        renewDictation?.cancel()
        renewDictation = nil
        silenceTask?.cancel()
        listeningTask?.cancel()
        listeningTask = nil
        if hasTap && !keepingInput {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        recognitionTask?.cancel()
        recognitionTask = nil
        finishStream?()
        finishStream = nil
        normalizedAudioLevel = 0
        latestCommandText = ""
        if keepingInput && !keepPrefix && !request.isEmpty { monitorSpeech(request: request) }
        deactivateAudioSessionIfIdle()
    }

    func speak(_ text: String, generation: UInt64) {
        stopSpeaking()
        if !hasActiveInput {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try? session.setActive(true)
            audioSessionActive = true
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: locale.identifier.replacingOccurrences(of: "_", with: "-"))
        spokenTurn = (utterance, generation)
        liveGate.playback(true)
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        guard spokenTurn != nil else { return }
        spokenTurn = nil
        liveGate.playback(false)
        synthesizer.stopSpeaking(at: .immediate)
        deactivateAudioSessionIfIdle()
    }

    private func deactivateAudioSessionIfIdle() {
        guard audioSessionActive, !hasTap, spokenTurn == nil else { return }
        audioSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func handleTranscript(_ transcript: String, isFinal: Bool) {
        if !isFinal && transcript == latestCommandText { return }
        // Noise-artifact transcript updates arrive faster than any endpoint
        // pause; cancelling and re-arming for each one starves the endpoint.
        // Once the level gate proves the room quiet keep the existing task —
        // it re-checks quiet every 60ms and commit stays gated on quiet at
        // fire time. A speaker who resumes breaks the level gate within a
        // couple of audio chunks, long before their next transcript arrives.
        let quietNow = !isFinal && pause.isQuiet(at: ProcessInfo.processInfo.systemUptime)
        if !quietNow {
            silenceTask?.cancel()
            silenceTask = nil
        }
        switch speechTurn.receive(transcript) {
        case .stop:
            stopListening()
            onSpokenStop?()
        case .waiting:
            latestCommandText = ""
            onPartialTranscript?("")
            if isFinal { fail("Try saying the full request again.", id: sessionID) }
        case .command(let revised):
            latestCommandText = revised
            onPartialTranscript?(revised)
            if isFinal {
                commitCurrentUtterance()
            } else {
                guard silenceTask == nil else { return }
                let delay = quietNow ? .milliseconds(100) : SpokenRequest.pause(after: revised)
                let id = sessionID
                silenceTask = Task { [weak self] in
                    do { try await Task.sleep(for: delay) } catch { return }
                    while !Task.isCancelled, let self, id == self.sessionID {
                        // Silence overlaps recognition time. Do not send a stale
                        // partial while the speaker is still finishing a sentence.
                        if !self.liveEnabled || self.pause.isQuiet(at: ProcessInfo.processInfo.systemUptime) {
                            self.commitCurrentUtterance()
                            return
                        }
                        do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                    }
                }
            }
        }
    }

    private func commitCurrentUtterance() {
        onFinalUtterance?(latestCommandText)
        if earlybirdActive {
            earlybirdForwarded = ""
            let controller = EarlybirdLocalSTT.shared
            Task { await controller.resetStream() }
        }
    }

    nonisolated private static func computeLevel(buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<frameLength {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(frameLength))
        let scaled = min(max(CGFloat(rms) * 8.0, 0), 1)
        return scaled
    }
}

extension SpeechController: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.spokenTurn?.utterance === utterance else { return }
            self.onInterruption?()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, let turn = self.spokenTurn, turn.utterance === utterance else { return }
            self.spokenTurn = nil
            self.deactivateAudioSessionIfIdle()
            self.onFinishedSpeaking?(turn.generation)
        }
    }
}

private enum VoiceError: LocalizedError {
    case unsupported, noAudio
    var errorDescription: String? {
        switch self {
        case .unsupported: return "On-device speech is unavailable for this language. Try typing instead."
        case .noAudio: return "Check your microphone and try again."
        }
    }
}
