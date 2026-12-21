import Foundation

/// Top-level workspace mode switchable in Settings like switching accounts.
public enum BlinkDiveAppMode: String, Codable, CaseIterable, Sendable {
    case standalonePhone = "standalone_phone"
    case remoteComputer = "remote_computer"

    public var title: String {
        switch self {
        case .standalonePhone: return "Standalone iPhone"
        case .remoteComputer: return "Remote Computer"
        }
    }

    public var subtitle: String {
        switch self {
        case .standalonePhone: return "No PC needed · Apple AI & InstaBox"
        case .remoteComputer: return "Live Windows screen & voice control"
        }
    }

    public var shortBadge: String {
        switch self {
        case .standalonePhone: return "iPhone"
        case .remoteComputer: return "Windows PC"
        }
    }

    public var iconName: String {
        switch self {
        case .standalonePhone: return "iphone.gen3"
        case .remoteComputer: return "desktopcomputer"
        }
    }
}

/// Curated GPU model presets for connecting iPhone directly to an InstaBox GPU server.
public struct InstaBoxModelPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let modelID: String
    public let displayName: String
    public let vramHint: String
    public let latencyHint: String

    public init(id: String, modelID: String, displayName: String, vramHint: String, latencyHint: String) {
        self.id = id
        self.modelID = modelID
        self.displayName = displayName
        self.vramHint = vramHint
        self.latencyHint = latencyHint
    }

    public static let recommended: [InstaBoxModelPreset] = [
        InstaBoxModelPreset(
            id: "qwen3-vl-8b-fp8",
            modelID: "Qwen/Qwen3-VL-8B-Instruct-FP8",
            displayName: "Qwen3-VL 8B FP8 (Recommended)",
            vramHint: "~14 GB VRAM",
            latencyHint: "~120–320 ms on RTX 5090"
        ),
        InstaBoxModelPreset(
            id: "qwen3-vl-32b-awq",
            modelID: "Qwen/Qwen3-VL-32B-AWQ",
            displayName: "Qwen3-VL 32B AWQ",
            vramHint: "~22 GB VRAM",
            latencyHint: "~300–650 ms on RTX 5090"
        ),
        InstaBoxModelPreset(
            id: "qwen3-vl-4b",
            modelID: "Qwen/Qwen3-VL-4B",
            displayName: "Qwen3-VL 4B Fast",
            vramHint: "~9 GB VRAM",
            latencyHint: "~80–180 ms"
        )
    ]
}

public enum ConnectionMode: String, Codable, CaseIterable, Sendable {
    case onDevice = "on_device"
    case pairedPC = "paired_pc"
    case directAPI = "direct_api"

    public var title: String {
        switch self {
        case .onDevice: return "Apple AI"
        case .pairedPC: return "Computer"
        case .directAPI: return "InstaBox / API"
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
