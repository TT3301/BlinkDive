import Foundation

/// Messages from a Gemini Live session. A transcript is only a proposal.
/// The desktop gate still decides whether anything is pressed.
public struct GeminiLiveMessage: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case setupComplete
        case inputTranscript(String)
        case outputTranscript(String)
        case audio
        case interrupted
        case turnComplete
        case goAway
        case toolCall(id: String, name: String)
    }

    public let kind: Kind
    public init(_ kind: Kind) { self.kind = kind }
}

public enum GeminiLiveDecision: Equatable, Sendable {
    case ignore
    case partial(String)
    case final(String)
    case hold
    case freeze
    case duplicate
}

public struct GeminiLiveTurn: Sendable {
    public private(set) var transcript = ""
    private var tools = Set<String>()

    public init() {}

    public mutating func receive(_ message: GeminiLiveMessage) -> GeminiLiveDecision {
        switch message.kind {
        case .setupComplete, .audio, .outputTranscript:
            return .ignore
        case .inputTranscript(let text):
            transcript = text
            return text.isEmpty ? .ignore : .partial(text)
        case .turnComplete:
            guard !transcript.isEmpty else { return .ignore }
            return .final(transcript)
        case .interrupted:
            return .hold
        case .goAway:
            return .freeze
        case .toolCall(let id, _):
            return tools.insert(id).inserted ? .ignore : .duplicate
        }
    }
}

public enum GeminiLive {
    public static let model = "models/gemini-4-live"
    public static let inputRate = 16_000

    public static func setup() -> Data {
        let body: [String: Any] = [
            "setup": [
                "model": model,
                "generationConfig": ["responseModalities": ["AUDIO"]],
                "inputAudioTranscription": [String: String](),
                "outputAudioTranscription": [String: String]()
            ]
        ]
        return json(body)
    }

    public static func audioFrame(_ pcm: Data) -> Data {
        json([
            "realtimeInput": [
                "audio": [
                    "mimeType": "audio/pcm;rate=16000",
                    "data": pcm.base64EncodedString()
                ]
            ]
        ])
    }

    /// One server event can carry several parts. Every part is returned.
    public static func decode(_ data: Data) -> [GeminiLiveMessage] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var messages = [GeminiLiveMessage]()
        if object["setupComplete"] != nil { messages.append(GeminiLiveMessage(.setupComplete)) }
        if object["goAway"] != nil { messages.append(GeminiLiveMessage(.goAway)) }
        if let calls = (object["toolCall"] as? [String: Any])?["functionCalls"] as? [[String: Any]] {
            for call in calls {
                guard let id = call["id"] as? String, let name = call["name"] as? String else { continue }
                messages.append(GeminiLiveMessage(.toolCall(id: id, name: name)))
            }
        }
        if let content = object["serverContent"] as? [String: Any] {
            if let text = (content["inputTranscription"] as? [String: Any])?["text"] as? String {
                messages.append(GeminiLiveMessage(.inputTranscript(text)))
            }
            if let text = (content["outputTranscription"] as? [String: Any])?["text"] as? String {
                messages.append(GeminiLiveMessage(.outputTranscript(text)))
            }
            let parts = ((content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            for part in parts {
                if part["inlineData"] != nil { messages.append(GeminiLiveMessage(.audio)) }
                if let text = part["text"] as? String, !text.isEmpty {
                    messages.append(GeminiLiveMessage(.outputTranscript(text)))
                }
            }
            if content["interrupted"] as? Bool == true { messages.append(GeminiLiveMessage(.interrupted)) }
            if content["turnComplete"] as? Bool == true { messages.append(GeminiLiveMessage(.turnComplete)) }
        }
        return messages
    }

    private static func json(_ body: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }
}
