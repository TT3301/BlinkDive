@preconcurrency import AVFoundation
import DiveCore
import FluidAudio
import Speech

private final class EarTap: @unchecked Sendable {
    let lock = NSLock()
    var request: SFSpeechAudioBufferRecognitionRequest?
}

/// Buffers captured on the real-time audio thread until the main actor drains
/// them into the streaming recognizer. Mirrors EarTap's locking pattern.
private final class FluidTap: @unchecked Sendable {
    let lock = NSLock()
    var buffers: [AVAudioPCMBuffer] = []
}

/// Converts tap buffers to 16 kHz mono Int16 on the serialized audio thread
/// and feeds Earlybird's lock-free sink. All state is confined to that one
/// thread, matching how CoreAudio serializes tap callbacks.
private final class EarlybirdTap: @unchecked Sendable {
    var converter: AVAudioConverter?
    var scratch: AVAudioPCMBuffer?
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)!
    var feed: (@Sendable ([Int16]) -> Void)?
    var active = false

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

/// Forwards transcript events out of the recognizer's @Sendable callbacks
/// without capturing actor state in them. Installed once per utterance; the
/// main actor replaces or clears the handler.
private final class TranscriptSink: @unchecked Sendable {
    let lock = NSLock()
    var handler: ((String, Bool) -> Void)?

    func send(_ text: String, final: Bool) {
        lock.lock()
        let handler = self.handler
        lock.unlock()
        handler?(text, final)
    }
}

@MainActor
final class Dictation {
    struct InstaBoxVoice {
        let process: Process
        let port: Int
        let bearer: String
    }
    private var remoteVoice: InstaBoxVoice?
    private var remoteGate = InstaBoxSpeech()
    private var transcription: Task<Void, Never>?
    private let capture = AudioCapture()
    private let tap = EarTap()
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var session = UUID()
    private var utterance = UUID()
    private var continuous = false
    private var levelHandler: ((Float, TimeInterval) -> Void)?
    private var voiced = false
    private var voiceBegan: TimeInterval?
    private var lastVoice: TimeInterval?
    private var reportedPartial = false
    private var fluid: StreamingEouAsrManager?
    private var fluidPartial = ""
    private var fluidProcessing = false
    private let fluidBox = FluidTap()
    private let sink = TranscriptSink()
    private let earlybirdTap = EarlybirdTap()
    private var levelTrace: FileHandle?
    private var earlybird = false
    private var updateHandler: ((String, Bool, Bool) -> Void)?
    private var earlybirdForwarded = ""
    private(set) var pause = SpeechPause()
    private let pcmLock = NSLock()
    private var pcmRing: [Int16] = []
    private let pcmLimit = 16000 * 20
    var usesVoiceProcessing: Bool { capture.usesVoiceProcessing }

    /// Recent 16 kHz mono PCM for opt-in Codex refinement or InstaBox ASR.
    func snapshotWav(lastSeconds: TimeInterval? = nil) -> Data? {
        pcmLock.lock()
        let samples = lastSeconds.map { Array(pcmRing.suffix(Int($0 * 16_000))) } ?? pcmRing
        pcmLock.unlock()
        guard samples.count >= 3200 else { return nil }
        return Self.wav(from: samples)
    }

    func resetCapturedAudio() {
        pcmLock.lock()
        pcmRing.removeAll(keepingCapacity: true)
        pcmLock.unlock()
    }

    private func appendPCM(from buffer: AVAudioPCMBuffer) {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { return }
        let ratio = 16000.0 / max(1.0, buffer.format.sampleRate)
        let frames = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 32
        guard let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(frames, 256)) else { return }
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
        guard status != .error, error == nil, let ptr = scratch.int16ChannelData?[0], scratch.frameLength > 0 else { return }
        let chunk = Array(UnsafeBufferPointer(start: ptr, count: Int(scratch.frameLength)))
        pcmLock.lock()
        pcmRing.append(contentsOf: chunk)
        if pcmRing.count > pcmLimit {
            pcmRing.removeFirst(pcmRing.count - pcmLimit)
        }
        pcmLock.unlock()
    }

    private static func wav(from samples: [Int16]) -> Data {
        var data = Data()
        func ascii(_ value: String) { data.append(contentsOf: value.utf8) }
        func u32(_ value: UInt32) {
            var next = value.littleEndian
            withUnsafeBytes(of: &next) { data.append(contentsOf: $0) }
        }
        func u16(_ value: UInt16) {
            var next = value.littleEndian
            withUnsafeBytes(of: &next) { data.append(contentsOf: $0) }
        }
        let payload = UInt32(samples.count * 2)
        ascii("RIFF"); u32(36 + payload); ascii("WAVE")
        ascii("fmt "); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        ascii("data"); u32(payload)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    var onLevel: ((Float, TimeInterval) -> Void)? {
        get { levelHandler }
        set { levelHandler = newValue }
    }

    enum Failure: LocalizedError {
        case permission, offline, input
        var errorDescription: String? {
            switch self {
            case .permission: return "Allow microphone and speech access in System Settings."
            case .offline: return "On-device English dictation is unavailable. Use the keyboard."
            case .input: return "No microphone input available. Connect or enable a microphone."
            }
        }
    }

    static var authorizationIsSettled: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) != .notDetermined &&
            SFSpeechRecognizer.authorizationStatus() != .notDetermined
    }

    private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// Close the current request so the recognizer can deliver its final text.
    /// Do not cancel the task: that drops the final result. A continuous session
    /// keeps the microphone tap installed.
    func finishAudio() {
        tap.lock.lock()
        let request = tap.request
        tap.request = nil
        tap.lock.unlock()
        request?.endAudio()
        if fluid != nil {
            // End-of-utterance normally delivers the final transcript. When
            // the user finishes manually mid-utterance, flush what remains.
            drainFluid()
        }
        if earlybird {
            // Endpointing decided the utterance is over; flush the predictive
            // stream. The controller rolls decoding state over for the next
            // utterance as part of the finish, so continuous listening
            // survives without rebinding anything.
            let controller = EarlybirdLocalSTT.shared
            let id = session
            let wasContinuous = continuous
            Task { [weak self] in
                guard let final = await controller.finishCurrentUtterance() else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.session == id, self.earlybird else { return }
                    self.earlybirdForwarded = ""
                    let words = final.text
                    guard !words.isEmpty else { return }
                    if let lastVoice = self.lastVoice {
                        let elapsed = ProcessInfo.processInfo.systemUptime - lastVoice
                        Timings.metric("speech_final_after_voice", max(0, elapsed) * 1000)
                    }
                    let review = final.minWordConfidence < EarlybirdLocalSTT.highConfidenceThreshold
                    // Capture before stop clears it: the final must still
                    // reach the consumer in single-shot dictation.
                    let handler = self.updateHandler
                    if !wasContinuous { self.stop() }
                    handler?(words, true, review)
                }
            }
        }
        guard !continuous else { return }
        capture.stop()
    }

    // End one recognition pass. The audio tap stays installed for the next one.
    func finishUtterance() {
        utterance = UUID()
        if remoteVoice != nil {
            transcription?.cancel()
            transcription = nil
            remoteGate = InstaBoxSpeech()
            resetCapturedAudio()
        }
        if earlybird {
            earlybirdForwarded = ""
            let controller = EarlybirdLocalSTT.shared
            Task { controller.resetStream() }
        }
        if let fluid {
            fluidPartial = ""
            Task { await fluid.reset() }
        }
        recognition?.cancel()
        recognition = nil
        tap.lock.lock()
        let request = tap.request
        tap.request = nil
        tap.lock.unlock()
        request?.endAudio()
    }

    /// Roll the predictive stream over after a submission that bypassed the
    /// finish-audio flush (the settled-phrase early path). Other backends
    /// segment utterances on their own finals and need nothing.
    func rotatePredictiveUtterance() {
        guard earlybird else { return }
        earlybirdForwarded = ""
        let controller = EarlybirdLocalSTT.shared
        Task { controller.resetStream() }
    }

    func renew(update: @escaping (String, Bool, Bool) -> Void, failure: @escaping (String) -> Void) throws {
        // The remote tap stays open and delivers separate final transcripts.
        if remoteVoice != nil, capture.isRunning { return }
        guard continuous, capture.isRunning, recognizer != nil || fluid != nil else { throw Failure.input }
        finishUtterance()
        try listen(update: update, failure: failure)
    }

    func start(continuous live: Bool = false, instaBox: InstaBoxVoice? = nil,
               update: @escaping (String, Bool, Bool) -> Void,
               failure: @escaping (String) -> Void) async throws {
        stop()
        continuous = live
        pause = SpeechPause()
        if !AudioInput.hasAvailableDevice { Timings.event("no_input_device") }
        guard AudioInput.hasAvailableDevice else { throw Failure.input }
        let id = session
        // Injected-audio test runs exercise the predictive path, which needs
        // neither the microphone nor Apple Speech; bypass both prompts.
        let injecting = AudioInjection.path != nil
        if let instaBox, !injecting {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Failure.permission }
            try Task.checkCancellation()
            guard session == id else { throw CancellationError() }
            guard instaBox.process.isRunning else { throw URLError(.cannotConnectToHost) }
            remoteVoice = instaBox
            capture.onLevel = { [weak self] level, time in
                guard let self, self.session == id else { return }
                self.levelHandler?(level, time)
                guard self.transcription == nil, let duration = self.remoteGate.sample(rms: level, at: time) else { return }
                guard duration <= 20 else {
                    failure("That command was too long. Try a shorter phrase.")
                    return
                }
                guard let wav = self.snapshotWav(lastSeconds: duration) else { return }
                self.resetCapturedAudio()
                let turn = self.utterance
                self.transcription = Task { [weak self] in
                    do {
                        guard instaBox.process.isRunning else { throw URLError(.cannotConnectToHost) }
                        let words = try await InstaBoxSpeech.transcribe(wav: wav, port: instaBox.port, bearer: instaBox.bearer)
                        guard let self, self.session == id, self.utterance == turn, !Task.isCancelled else { return }
                        guard instaBox.process.isRunning else { throw URLError(.cannotConnectToHost) }
                        self.transcription = nil
                        if !words.isEmpty { update(words, true, false) }
                    } catch {
                        guard let self, self.session == id, self.utterance == turn, !Task.isCancelled else { return }
                        self.transcription = nil
                        failure("InstaBox speech unavailable. Reconnect the machine or switch to local dictation.")
                    }
                }
            }
            do {
                try capture.start { [weak self] buffer in self?.appendPCM(from: buffer) }
            } catch {
                stop()
                throw Failure.input
            }
            return
        }
        let allowed: Bool
        let status: SFSpeechRecognizerAuthorizationStatus
        if injecting {
            (allowed, status) = (true, .authorized)
        } else if Self.authorizationIsSettled {
            async let microphone = AVCaptureDevice.requestAccess(for: .audio)
            async let speech = Self.requestSpeechAuthorization()
            (allowed, status) = await (microphone, speech)
        } else {
            allowed = await AVCaptureDevice.requestAccess(for: .audio)
            status = await Self.requestSpeechAuthorization()
        }
        try Task.checkCancellation()
        guard id == session else { throw CancellationError() }
        if !(allowed && status == .authorized) { Timings.event("speech_permission_denied") }
        guard allowed, status == .authorized else { throw Failure.permission }
        FluidEngine.shared.warm()
        let resident = FluidEngine.shared.resident()
        // Honor explicit SpeechLanguage preference ("auto", "en-US", "zh-Hant-TW", "zh-Hans-CN").
        // English-only predictive/Parakeet engines only run when English is active.
        let langPref = UserDefaults.standard.string(forKey: "SpeechLanguage") ?? "auto"
        let chosenLocale: Locale
        let useEnglishStreaming: Bool
        switch langPref {
        case "en-US":
            chosenLocale = Locale(identifier: "en-US")
            useEnglishStreaming = true
        case "zh-Hant-TW", "zh-Hans-CN":
            chosenLocale = Locale(identifier: langPref)
            useEnglishStreaming = false
        default:
            let sysEn = Locale.current.language.languageCode?.identifier.hasPrefix("en") ?? true
            chosenLocale = sysEn ? Locale(identifier: "en-US") : Locale.current
            useEnglishStreaming = sysEn
        }
        let speechRecognizer = SFSpeechRecognizer(locale: chosenLocale)
        earlybird = useEnglishStreaming && EarlybirdLocalSTT.isAvailableOnDisk()
        fluid = earlybird || !useEnglishStreaming ? nil : resident
        Timings.event(earlybird ? "backend_earlybird" : (fluid != nil ? "backend_fluid" : "backend_apple"))
        if fluid == nil, !earlybird {
            guard let speechRecognizer, speechRecognizer.isAvailable else { throw Failure.offline }
        }
        guard AudioInput.hasAvailableDevice else { throw Failure.input }

        recognizer = speechRecognizer
        fluidPartial = ""
        capture.onLevel = { [weak self] level, time in
            guard let self, self.session == id else { return }
            if let handle = self.levelTrace {
                let db = 20 * log10(max(level, 0.00001))
                let line = String(format: "%.4f,%.2f\n", time, db)
                handle.write(Data(line.utf8))
            }
            self.pause.sample(rms: level, at: time)
            self.observeVoice(rms: level, at: time)
            self.levelHandler?(level, time)
        }
        if AudioInjection.path != nil {
            // Harness diagnostics: the exact level series the pause tracker
            // sees, one line per chunk, only in injected runs.
            let tracePath = "/tmp/blinkdive-levels.csv"
            try? "".write(toFile: tracePath, atomically: true, encoding: .utf8)
            let handle = FileHandle(forWritingAtPath: tracePath)
            levelTrace = handle
        }
        let ear = tap
        let fluidBox = self.fluidBox
        do {
            try listen(update: update, failure: failure)
            let earlybirdTap = self.earlybirdTap
            try capture.start { [weak self] buffer in
                ear.lock.lock()
                let request = ear.request
                ear.lock.unlock()
                request?.append(buffer)
                earlybirdTap.process(buffer)
                self?.appendPCM(from: buffer)
                fluidBox.lock.lock()
                fluidBox.buffers.append(buffer)
                let pending = fluidBox.buffers.count
                fluidBox.lock.unlock()
                if pending >= 8 {
                    Task { @MainActor [weak self] in
                        self?.drainFluid()
                    }
                }
            }
        } catch {
            stop()
            throw Failure.input
        }
    }

    func stop() {
        session = UUID()
        transcription?.cancel()
        transcription = nil
        remoteGate = InstaBoxSpeech()
        remoteVoice = nil
        capture.onLevel = nil
        utterance = UUID()
        continuous = false
        fluid = nil
        fluidPartial = ""
        fluidProcessing = false
        if earlybird {
            let controller = EarlybirdLocalSTT.shared
            Task { controller.setCommandActive(false) }
        }
        earlybird = false
        earlybirdTap.active = false
        earlybirdTap.feed = nil
        earlybirdForwarded = ""
        updateHandler = nil
        sink.lock.lock()
        sink.handler = nil
        sink.lock.unlock()
        fluidBox.lock.lock()
        fluidBox.buffers.removeAll()
        fluidBox.lock.unlock()
        capture.stop()
        tap.lock.lock()
        let request = tap.request
        tap.request = nil
        tap.lock.unlock()
        request?.endAudio()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
        resetCapturedAudio()
    }

    private func observeVoice(rms: Float, at time: TimeInterval) {
        guard rms.isFinite, rms >= 0 else { return }
        let decibels = 20 * log10(max(rms, 0.00001))
        if decibels > -35 {
            if !voiced || voiceBegan == nil { voiceBegan = time }
            voiced = true
            lastVoice = time
        } else if voiced, time - (lastVoice ?? time) > 0.25 {
            voiced = false
        }
    }

    /// Feed buffered audio into the streaming recognizer, then process any
    /// complete chunks. Runs on the main actor; the heavy inference happens
    /// inside the manager actor off the main thread.
    private func drainFluid() {
        fluidBox.lock.lock()
        let pending = fluidBox.buffers
        fluidBox.buffers.removeAll()
        fluidBox.lock.unlock()
        guard !pending.isEmpty, let fluid, !fluidProcessing else { return }
        let id = session
        fluidProcessing = true
        Task { [weak self] in
            do {
                for buffer in pending { try await fluid.appendAudio(buffer) }
                try await fluid.processBufferedAudio()
            } catch {
                await MainActor.run { FluidEngine.shared.markUnavailable() }
            }
            await MainActor.run { [weak self] in
                guard let self, self.session == id else { return }
                self.fluidProcessing = false
                self.drainFluid()
            }
        }
    }

    private func listen(update: @escaping (String, Bool, Bool) -> Void,
                        failure: @escaping (String) -> Void) throws {
        let id = session
        let turn = UUID()
        utterance = turn
        reportedPartial = false
        updateHandler = update

        if earlybird {
            let controller = EarlybirdLocalSTT.shared
            earlybirdTap.feed = controller.makeAudioFeedHandler()
            earlybirdTap.active = false
            let tapRef = earlybirdTap
            Task { [weak self] in
                let started = await controller.startStreaming { [weak self] blip in
                    guard let self, self.session == id, self.utterance == turn else { return }
                    let words = blip.text
                    guard !words.isEmpty else { return }
                    // The stream oscillates trailing punctuation ("times" /
                    // "times.") as silence settles. Forwarding every flicker
                    // would endlessly re-arm endpointing downstream, so only
                    // meaningful edits leave this layer.
                    let folding = words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:"))
                    guard folding != self.earlybirdForwarded else { return }
                    self.earlybirdForwarded = folding
                    let now = ProcessInfo.processInfo.systemUptime
                    if !self.reportedPartial, let began = self.voiceBegan {
                        Timings.metric("speech_first_partial", max(0, now - began) * 1000)
                        self.reportedPartial = true
                        self.voiceBegan = nil
                    }
                    // Confidence-calibrated review: a transcript whose weakest
                    // word is uncertain must be eyeballed before it runs.
                    let review = blip.minWordConfidence < EarlybirdLocalSTT.highConfidenceThreshold
                    update(words, false, review)
                }
                guard started else {
                    Task { @MainActor [weak self] in
                        guard let self, self.session == id else { return }
                        // Weights missing or unloadable: fall back to the
                        // chunked Neural Engine stream or Apple Speech.
                        self.earlybird = false
                        self.earlybirdTap.active = false
                        self.earlybirdTap.feed = nil
                        self.fluid = FluidEngine.shared.resident()
                        try? self.listen(update: update, failure: failure)
                    }
                    return
                }
                Task { @MainActor in
                    tapRef.active = true
                }
                controller.setCommandActive(true)
            }
            return
        }

        if let fluid {
            // Model-based streaming: partials arrive at chunk rate and the
            // end-of-utterance callback produces the final transcript without
            // waiting for a silence timeout. The sink trampolines events back
            // to the main actor so the recognizer's @Sendable callbacks never
            // capture mutable state.
            sink.lock.lock()
            sink.handler = { [weak self] text, final in
                Task { @MainActor [weak self] in
                    guard let self, self.session == id, self.utterance == turn else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if !final {
                        guard !text.isEmpty else { return }
                        self.fluidPartial = text
                        if !self.reportedPartial, let began = self.voiceBegan {
                            Timings.metric("speech_first_partial", max(0, now - began) * 1000)
                            self.reportedPartial = true
                            self.voiceBegan = nil
                        }
                        update(text, false, false)
                        return
                    }
                    let words = text.isEmpty ? self.fluidPartial : text
                    guard !words.isEmpty else { return }
                    if let lastVoice = self.lastVoice {
                        Timings.metric("speech_final_after_voice", max(0, now - lastVoice) * 1000)
                    }
                    let engine = fluid
                    if self.continuous {
                        // The callbacks stay installed for the session; only
                        // the decoding state rolls over.
                        Task { await engine.reset() }
                    } else {
                        self.stop()
                    }
                    update(words, true, false)
                }
            }
            sink.lock.unlock()
            let sinkRef = sink
            Task {
                await fluid.setPartialCallback { text in sinkRef.send(text, final: false) }
                await fluid.setEouCallback { text in sinkRef.send(text, final: true) }
                await fluid.reset()
            }
            return
        }

        guard let recognizer else { throw Failure.input }
        let stream = SFSpeechAudioBufferRecognitionRequest()
        stream.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        stream.shouldReportPartialResults = true
        stream.addsPunctuation = true
        stream.contextualStrings = ["Ask", "Follow up", "Point to", "Click", "Scroll down", "Scroll up"]
        tap.lock.lock()
        tap.request = stream
        tap.lock.unlock()
        recognition = recognizer.recognitionTask(with: stream) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let failed = error != nil
            let needsReview = final && SpeechTurn.requiresReview(words ?? "",
                confidences: result?.bestTranscription.segments.map(\.confidence) ?? [],
                alternatives: result?.transcriptions.dropFirst().map(\.formattedString) ?? [])
            Task { @MainActor in
                guard let self, self.session == id, self.utterance == turn else { return }
                if failed && !final {
                    if self.continuous { self.finishUtterance() }
                    else { self.stop() }
                    failure("Dictation stopped. Try speaking again.")
                } else if let words {
                    if !words.isEmpty {
                        let uptime = ProcessInfo.processInfo.systemUptime
                        if !self.reportedPartial, let began = self.voiceBegan {
                            Timings.metric("speech_first_partial", max(0, uptime - began) * 1000)
                            self.reportedPartial = true
                            self.voiceBegan = nil
                        }
                        if final, let lastVoice = self.lastVoice {
                            Timings.metric("speech_final_after_voice", max(0, uptime - lastVoice) * 1000)
                        }
                    }
                    if final {
                        if self.continuous { self.finishUtterance() }
                        else { self.stop() }
                    }
                    update(words, final, needsReview)
                } else if final {
                    self.stop()
                    failure("No speech detected. Try again.")
                }
            }
        }
    }
}
