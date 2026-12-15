import Foundation

/// Decides whether the next desktop action may be sent.
/// A full-duplex voice session does not cancel backend work when the caller
/// speaks. This gate is the application cancelling that work itself.
/// Quiet time never resumes a held action.
public struct LiveGate {
    public enum Source: Equatable, Sendable {
        case user, echo, cough, background
    }

    public enum Sample: Equatable, Sendable {
        case ignore, onset
    }

    public private(set) var armed = false
    public private(set) var held = false
    public private(set) var stopped = false
    public private(set) var frozen = false
    public private(set) var confirmed = false
    public private(set) var settled = false
    public private(set) var playing = false
    public private(set) var falsePauses = 0
    public private(set) var window: UInt64 = 0
    public private(set) var turn = 0
    public private(set) var revision = 0
    public private(set) var request = ""
    private var voiced = false
    private var tools = Set<String>()

    public init() {}

    /// Unarmed clicks stay available for typed commands. A hold, stop or
    /// disconnect blocks the next press even before a command is armed.
    public var allowsDispatch: Bool {
        if stopped || frozen || held { return false }
        if !armed { return true }
        return confirmed
    }

    public mutating func reset() { self = LiveGate() }

    public mutating func beginCommand(window: UInt64, turn: Int, revision: Int, request: String) {
        armed = true
        held = false
        stopped = false
        frozen = false
        confirmed = true
        settled = false
        voiced = false
        self.window = window
        self.turn = turn
        self.revision = revision
        self.request = request
    }

    /// Close dispatch without forgetting tool ids already completed.
    public mutating func suspend() {
        confirmed = false
        held = false
        stopped = false
        frozen = false
        voiced = false
    }

    public mutating func playback(_ on: Bool) { playing = on }

    /// Linear microphone RMS. Clear speech pauses immediately. Moderate sound
    /// waits until the input has been quiet once, so the utterance that just
    /// finished does not cancel the command it started.
    public mutating func sample(rms: Float, at time: TimeInterval) -> Sample {
        guard armed, rms.isFinite, rms >= 0, time.isFinite else { return .ignore }
        let decibels = 20 * log10(max(rms, 0.00001))
        if decibels > -28 { return engage(.user) }
        if !settled {
            if decibels < -45 { settled = true }
            return .ignore
        }
        if decibels > -40 { return engage(playing ? .background : .user) }
        voiced = false
        return .ignore
    }

    public mutating func activity(_ source: Source) -> Sample {
        switch source {
        case .echo, .cough:
            return .ignore
        case .background, .user:
            return engage(source)
        }
    }

    public mutating func stop() {
        stopped = true
        held = true
        confirmed = false
    }

    public mutating func disconnect() {
        frozen = true
        confirmed = false
    }

    public mutating func switchWindow(_ id: UInt64) {
        if id != window {
            confirmed = false
            held = true
        }
        window = id
    }

    /// One successful claim per id. A retry after success does not run again.
    /// A failed attempt must `forget` the id so the caller can try again.
    public mutating func claim(_ id: String) -> Bool { tools.insert(id).inserted }

    public mutating func forget(_ id: String) { tools.remove(id) }

    public func seen(_ id: String) -> Bool { tools.contains(id) }

    public mutating func acceptTool(id: String, window: UInt64, turn: Int, revision: Int,
                                    request: String) -> Bool {
        guard armed, confirmed, !held, !stopped, !frozen else { return false }
        guard window == self.window, turn == self.turn, revision == self.revision,
              request == self.request else { return false }
        return claim(id)
    }

    private mutating func engage(_ source: Source) -> Sample {
        if held { return .ignore }
        if source == .background { falsePauses += 1 }
        held = true
        confirmed = false
        voiced = true
        return .onset
    }
}
