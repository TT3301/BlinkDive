import Foundation

/// The installer caches weights separately from the models actually serving requests.
public struct InstaBoxCatalog: Sendable {
    public struct Model: Decodable, Identifiable, Sendable {
        public let id: String
        public let role: String
        public let status: String

        public var api: ModelAPI? {
            guard status.lowercased() == "loaded", !id.isEmpty else { return nil }
            switch role.lowercased() {
            case "vlm": return .chat
            case "laya": return .laya
            default: return nil
            }
        }

        public func endpoint(port: Int) -> String? {
            guard let api, (1...65535).contains(port) else { return nil }
            let path = api == .laya ? "systemone" : "chat/completions"
            return "http://127.0.0.1:\(port)/v1/\(path)"
        }
    }

    public let models: [Model]
    public let jobs: [String: String]
    public var hasSpeechModel: Bool {
        models.contains { $0.role.lowercased() == "asr" && $0.status.lowercased() == "loaded" && !$0.id.isEmpty }
    }

    public var preferredModel: Model? {
        models.first { $0.api == .chat } ?? models.first { $0.api == .laya }
    }

    public init(health: Data, list: Data? = nil) throws {
        struct Health: Decodable {
            let ok: Bool
            let vlm_model, laya_model, asr_model: String?
        }
        struct ListResponse: Decodable {
            struct Job: Decodable { let status: String }
            let models: [Model]
            let install_jobs: [String: Job]?
        }
        let decoder = JSONDecoder()
        let server = try decoder.decode(Health.self, from: health)
        guard server.ok else { throw URLError(.badServerResponse) }
        if let list {
            let response = try decoder.decode(ListResponse.self, from: list)
            models = response.models
            jobs = response.install_jobs?.mapValues(\.status) ?? [:]
        } else {
            // Older GPU servers expose only /health.
            let roles = [("VLM", server.vlm_model), ("Laya", server.laya_model), ("ASR", server.asr_model)]
            models = roles.compactMap { role, name in
                guard let id = name?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
                return Model(id: id, role: role, status: "loaded")
            }
            jobs = [:]
        }
    }
}
