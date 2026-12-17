import Foundation

/// A Live Activity belongs to one surface. Routing by phase alone is ambiguous:
/// Talk, a phone plan and a web plan can all be waiting for approval.
public enum ActivitySurface: String, Codable, Sendable {
    case talk = "voice", phone, browser, desktop

    public var destination: URL {
        URL(string: "blinkdive://" + rawValue)!
    }

    /// Never put a URL, typed value or model-generated plan on the lock screen.
    /// This strips them before constructing the ActivityKit payload.
    public func publicDetail(_ detail: String, phase: VoicePhase) -> String {
        guard self == .browser else { return detail }
        switch phase {
        case .reviewing: return "Open BlinkDive to confirm."
        case .running: return "Running approved steps…"
        case .listening: return detail == "Preparing microphone…" ? detail : "Speak now"
        default: return "Working on your request"
        }
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

/// Shared Live Activity attributes for Dynamic Island and Lock Screen.
@available(iOS 17.0, *)
public struct BlinkDiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var surface: ActivitySurface?
        public var openLabel: String?
        public var stopLabel: String?
        public var voiceActive: Bool?
        public var interruptLabel: String?
        public var turnToken: String?
        public var startedAt: Date?
        public var phase: VoicePhase
        public var headline: String
        public var detail: String
        public var connectionLabel: String
        public var stepIndex: Int
        public var totalSteps: Int
        public var requiresApproval: Bool

        public init(
            phase: VoicePhase,
            headline: String,
            detail: String,
            connectionLabel: String,
            stepIndex: Int = 0,
            totalSteps: Int = 0,
            requiresApproval: Bool = false
        ) {
            self.phase = phase
            self.headline = headline
            self.detail = detail
            self.connectionLabel = connectionLabel
            self.stepIndex = stepIndex
            self.totalSteps = totalSteps
            self.requiresApproval = requiresApproval
        }
    }

    public var sessionTitle: String

    public init(sessionTitle: String = "BlinkDive") {
        self.sessionTitle = sessionTitle
    }
}
#endif
