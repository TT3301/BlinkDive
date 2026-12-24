import Foundation

/// Runtime knobs that change with the connected model so BlinkDive stays fast
/// without using one prompt, timeout, or step budget for every backend.
public struct ModelRuntimeProfile: Equatable, Sendable {
    public enum Family: String, Sendable {
        case laya
        case jev
        case qwenVision
        case lfmVision
        case generative
    }

    public let family: Family
    public let maxTokens: Int
    public let temperature: Double
    public let requestTimeout: TimeInterval
    public let maxAutonomousSteps: Int
    public let sendsScreenshot: Bool
    public let usesTypedChoice: Bool
    public let supportsConversation: Bool

    /// Compact screenshot/control protocol, not a claim of support for every multimodal API.
    public var usesGroundedWindowImage: Bool {
        family == .qwenVision || family == .lfmVision
    }

    public static func resolve(model: String, api: ModelAPI) -> ModelRuntimeProfile {
        let name = model.lowercased()
        if api == .laya || name.contains("laya") {
            return ModelRuntimeProfile(
                family: .laya,
                maxTokens: 0,
                temperature: 0,
                requestTimeout: 8,
                maxAutonomousSteps: 20,
                sendsScreenshot: false,
                usesTypedChoice: true,
                supportsConversation: false
            )
        }
        if api == .jev || name.contains("jev") {
            return ModelRuntimeProfile(
                family: .jev,
                maxTokens: 0,
                temperature: 0,
                requestTimeout: 12,
                maxAutonomousSteps: 1,
                sendsScreenshot: false,
                usesTypedChoice: true,
                supportsConversation: false
            )
        }
        if name.contains("qwen3") && (name.contains("vl") || name.contains("vision")) {
            let compact = name.contains("4b")
            let large = name.contains("32b")
            return ModelRuntimeProfile(
                family: .qwenVision,
                maxTokens: compact ? 192 : (large ? 384 : 256),
                temperature: 0,
                requestTimeout: large ? 24 : 16,
                maxAutonomousSteps: compact ? 18 : 16,
                sendsScreenshot: true,
                usesTypedChoice: false,
                supportsConversation: true
            )
        }
        if name.contains("lfm3") && (name.contains("-vl") || name.contains("vision")),
           api == .chat || api == .ollama {
            return ModelRuntimeProfile(
                family: .lfmVision,
                maxTokens: 192,
                temperature: 0,
                requestTimeout: 30,
                maxAutonomousSteps: 18,
                sendsScreenshot: true,
                usesTypedChoice: false,
                supportsConversation: true
            )
        }
        return ModelRuntimeProfile(
            family: .generative,
            maxTokens: 256,
            temperature: 0,
            requestTimeout: 60,
            maxAutonomousSteps: 16,
            sendsScreenshot: true,
            usesTypedChoice: false,
            supportsConversation: true
        )
    }
}
