@preconcurrency import AVFoundation
import DiveCore
import Foundation

/// One microphone tap for Gemini Live. The tap only measures level and queues
/// PCM. It never waits on the socket.
@MainActor
final class GeminiEar {
    private let capture = AudioCapture()
    private let queue = DataQueue(capacity: 8)
    private let videoQueue = DataQueue(capacity: 2)
    private let controlQueue = DataQueue()
    private let state = EarState()
    private var socket: URLSessionWebSocketTask?
    private var converter: AVAudioConverter?
    private var session = UUID()
    private var apiKey: String?
    private var eventHandler: (([GeminiLiveMessage]) -> Void)?
    private var failureHandler: ((String) -> Void)?
    private var resumptionHandle: String?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempts = 0

    func start(apiKey: String, onLevel: @escaping (Float, TimeInterval) -> Void,
               onEvent: @escaping ([GeminiLiveMessage]) -> Void,
               failure: @escaping (String) -> Void) async throws {
        stop()
        state.begin()
        let id = session
        guard !apiKey.isEmpty else { throw Failure.key }
        self.apiKey = apiKey
        eventHandler = onEvent
        failureHandler = failure
        reconnectAttempts = 0
        do { try capture.prepareInput() } catch { throw Failure.input }
        let format = capture.inputFormat
        guard format.channelCount > 0, format.sampleRate > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                         channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: output)
        else { throw Failure.input }
        self.converter = converter
        capture.onLevel = onLevel
        do {
            try capture.start { [queue, state] buffer in
                guard !state.isStopped else { return }
                if let pcm = Self.pcm(buffer, converter: converter, target: output) {
                    queue.push(pcm)
                }
            }
        } catch {
            throw Failure.input
        }

        do {
            try await connect(id: id, apiKey: apiKey)
        } catch {
            stop()
            throw Failure.unavailable
        }
    }

    func stop() {
        session = UUID()
        state.stop()
        reconnectTask?.cancel()
        reconnectTask = nil
        queue.clear()
        videoQueue.clear()
        controlQueue.clear()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        capture.stop()
        converter = nil
        apiKey = nil
        eventHandler = nil
        failureHandler = nil
        resumptionHandle = nil
        reconnectAttempts = 0
    }

    private func connect(id: UUID, apiKey: String) async throws {
        guard let onEvent = eventHandler, let failure = failureHandler else { throw Failure.unavailable }
        var parts = URLComponents()
        parts.scheme = "wss"
        parts.host = "generativelanguage.googleapis.com"
        parts.path = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        guard let url = parts.url else { throw Failure.input }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        let task = URLSession.shared.webSocketTask(with: request)
        socket = task
        task.resume()
        try await task.send(Self.message(GeminiLive.setup(resume: resumptionHandle)))
        let send = Task.detached(priority: .userInitiated) { [state, queue, videoQueue, controlQueue] in
            await Self.sendLoop(task, state: state, audioQueue: queue,
                                videoQueue: videoQueue, controlQueue: controlQueue)
        }
        let receive = Task.detached(priority: .userInitiated) { [state] in
            await Self.receiveLoop(task, id: id, state: state, owner: self, onEvent: onEvent, failure: failure)
        }
        state.track([send, receive])
    }

    private func scheduleReconnect(from id: UUID) {
        guard session == id, !state.isStopped, apiKey != nil, resumptionHandle != nil else { return }
        guard reconnectTask == nil else { return }
        guard reconnectAttempts < 3 else {
            failureHandler?("Gemini Live disconnected. Check the window before trying again.")
            return
        }
        reconnectAttempts += 1
        let milliseconds = [250, 500, 1000][min(reconnectAttempts - 1, 2)]
        reconnectTask = Task {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard !Task.isCancelled else { return }
            await reconnect(from: id)
        }
    }

    private func reconnect(from id: UUID) async {
        reconnectTask = nil
        guard session == id, !state.isStopped, let apiKey else { return }
        let newID = UUID()
        session = newID
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        state.reconnect()
        queue.clear()
        videoQueue.clear()
        do {
            try await connect(id: newID, apiKey: apiKey)
        } catch {
            scheduleReconnect(from: newID)
        }
    }

    func sendVideoFrame(_ jpeg: Data) {
        guard socket != nil else { return }
        videoQueue.push(GeminiLive.videoFrame(jpeg))
    }

    func sendToolResponse(id: String, name: String, status: String, detail: String,
                          scene: [GeminiSceneItem]? = nil) {
        guard socket != nil else { return }
        controlQueue.push(GeminiLive.toolResponse(id: id, name: name, status: status,
                                                  detail: detail, scene: scene))
    }

    func sendContext(_ text: String) {
        guard socket != nil else { return }
        controlQueue.push(GeminiLive.clientContent(text))
    }

    func sendUserText(_ text: String) {
        guard socket != nil else { return }
        controlQueue.push(GeminiLive.clientContent(text))
    }

    private nonisolated static func sendLoop(
        _ task: URLSessionWebSocketTask,
        state: EarState,
        audioQueue: DataQueue,
        videoQueue: DataQueue,
        controlQueue: DataQueue
    ) async {
        while !Task.isCancelled, !state.isStopped {
            var outbound: Data?
            if state.isReady {
                if let control = controlQueue.pop() {
                    outbound = control
                } else if let chunk = audioQueue.pop() {
                    outbound = GeminiLive.audioFrame(chunk)
                } else if let video = videoQueue.pop() {
                    outbound = video
                }
            }
            if let outbound {
                do { try await task.send(Self.message(outbound)) }
                catch { return }
            } else {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    private nonisolated static func message(_ data: Data) -> URLSessionWebSocketTask.Message {
        .string(String(decoding: data, as: UTF8.self))
    }

    private nonisolated static func receiveLoop(
        _ task: URLSessionWebSocketTask,
        id: UUID,
        state: EarState,
        owner: GeminiEar,
        onEvent: @escaping ([GeminiLiveMessage]) -> Void,
        failure: @escaping (String) -> Void
    ) async {
        while !Task.isCancelled, !state.isStopped {
            do {
                let message = try await task.receive()
                let data: Data
                switch message {
                case .data(let value): data = value
                case .string(let value): data = Data(value.utf8)
                @unknown default: continue
                }
                let decoded = GeminiLive.decode(data)
                await owner.handleGeminiMessages(decoded, connection: id, onEvent: onEvent)
            } catch {
                await owner.handleGeminiDisconnection(connection: id, failure: failure)
                return
            }
        }
    }

    private func handleGeminiMessages(
        _ decoded: [GeminiLiveMessage],
        connection id: UUID,
        onEvent: ([GeminiLiveMessage]) -> Void
    ) {
        guard session == id, !state.isStopped else { return }
        var events = [GeminiLiveMessage]()
        var sawGoAway = false
        for message in decoded {
            switch message.kind {
            case .sessionResumption(let handle, _):
                if let handle { resumptionHandle = handle }
            case .goAway:
                sawGoAway = true
            default:
                events.append(message)
            }
        }
        if decoded.contains(where: { $0.kind == .setupComplete }) {
            state.markReady()
            reconnectAttempts = 0
        }
        if !events.isEmpty { onEvent(events) }
        if sawGoAway {
            if resumptionHandle != nil {
                scheduleReconnect(from: id)
            } else {
                onEvent([GeminiLiveMessage(.goAway)])
            }
        }
    }

    private func handleGeminiDisconnection(connection id: UUID, failure: (String) -> Void) {
        guard session == id else { return }
        if resumptionHandle != nil {
            scheduleReconnect(from: id)
        } else {
            failure("Gemini Live disconnected. Check the window before trying again.")
        }
    }

    private static func pcm(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter,
                            target: AVAudioFormat) -> Data? {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate /
                                          max(buffer.format.sampleRate, 1)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var consumed = false
        converter.convert(to: output, error: nil) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if output.frameLength == 0 { return nil }
        guard let samples = output.int16ChannelData else { return nil }
        let count = Int(output.frameLength)
        return Data(bytes: samples[0], count: count * MemoryLayout<Int16>.size)
    }

    enum Failure: LocalizedError {
        case key, input, unavailable
        var errorDescription: String? {
            switch self {
            case .key: return "Enter a Gemini API key in Settings, or choose BlinkDive Live."
            case .input: return "No microphone input available."
            case .unavailable: return "Gemini Live is unavailable. Choose BlinkDive Live to continue on this Mac."
            }
        }
    }
}

private final class DataQueue: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int?
    private var items = [Data]()

    init(capacity: Int? = nil) {
        self.capacity = capacity
    }

    func push(_ data: Data) {
        lock.lock()
        if let capacity, items.count >= capacity { items.removeFirst() }
        items.append(data)
        lock.unlock()
    }

    func pop() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !items.isEmpty else { return nil }
        return items.removeFirst()
    }

    func clear() {
        lock.lock()
        items.removeAll()
        lock.unlock()
    }
}

private final class EarState: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var ready = false
    private var workers = [Task<Void, Never>]()

    func track(_ tasks: [Task<Void, Never>]) {
        lock.lock()
        workers = tasks
        lock.unlock()
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ready && !stopped
    }

    func markReady() {
        lock.lock()
        ready = true
        lock.unlock()
    }

    func begin() {
        lock.lock()
        stopped = false
        ready = false
        workers = []
        lock.unlock()
    }

    func reconnect() {
        lock.lock()
        ready = false
        let pending = workers
        workers = []
        lock.unlock()
        pending.forEach { $0.cancel() }
    }

    func stop() {
        lock.lock()
        stopped = true
        let pending = workers
        workers = []
        lock.unlock()
        pending.forEach { $0.cancel() }
    }
}
