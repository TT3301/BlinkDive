import Foundation

public enum ConnectionMode: String, Codable, CaseIterable, Sendable {
    case onDevice = "on_device"
    case pairedPC = "paired_pc"
    case directAPI = "direct_api"

    public var title: String {
        switch self {
        case .onDevice: return "On iPhone"
        case .pairedPC: return "Computer"
        case .directAPI: return "API"
        }
    }
}

/// Abstract assistant backend so Talk, Voice, Browser Planner, and App Intents
/// work seamlessly over either Paired PC (`/v1/ask`) or Direct OpenAI-compatible HTTPS API.
public protocol AssistantBackend: Sendable {
    func ask(question: String, previous: PairingExchange?) async throws -> String
}

extension PinnedDesktopClient: AssistantBackend {}

extension DirectOpenAIClient: AssistantBackend {
    public func ask(question: String, previous: PairingExchange?) async throws -> String {
        try await ask(question: question, previous: previous, systemOverride: nil)
    }
}
