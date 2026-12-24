import Foundation
import DiveCore

@MainActor
enum ModelSettings {
    static let preferenceKeys = [
        "PlannerModel", "PlannerAPI", "PlannerEndpoint", "PlannerPort",
        "PlannerRequiresKey", "PlanUnmatchedRequests"
    ]

    // Import once so disabling the planner also survives a relaunch.
    static func importPreviousSettings(into defaults: UserDefaults) {
        let marker = "ImportedPreviewSettings"
        guard !defaults.bool(forKey: marker) else { return }
        if preferenceKeys.allSatisfy({ defaults.object(forKey: $0) == nil }),
           let previous = defaults.persistentDomain(forName: "org.grounddive.app"),
           previous["PlannerModel"] is String {
            for key in preferenceKeys {
                if let value = previous[key] { defaults.set(value, forKey: key) }
            }
        }
        defaults.set(true, forKey: marker)
    }

    static func savedEndpoint(_ defaults: UserDefaults) -> String {
        if let url = defaults.string(forKey: "PlannerEndpoint") { return url }
        let port = defaults.integer(forKey: "PlannerPort")
        guard (1...65535).contains(port) else { return ModelAPI.chat.defaultEndpoint }
        return "http://127.0.0.1:\(port)/v1/chat/completions"
    }

    static func restoredKeylessLocal() -> Planner? {
        let defaults = UserDefaults.standard
        importPreviousSettings(into: defaults)
        let name = defaults.string(forKey: "PlannerModel")
        let apiName = defaults.string(forKey: "PlannerAPI")
        let endpoint = savedEndpoint(defaults)
        guard ModelAPI.canRestoreKeylessLocal(model: name, api: apiName, endpoint: endpoint,
            requiresKey: defaults.bool(forKey: "PlannerRequiresKey"),
            staleTunnelEndpoint: defaults.string(forKey: "InstaBoxPlannerEndpoint")),
            let name, let apiName, let api = ModelAPI(rawValue: apiName)
        else { return nil }
        return try? Planner(model: name, api: api, endpoint: endpoint, apiKey: "",
                            onTiming: Timings.network)
    }

    static func restoredExplicitProvider() -> Planner? {
        let defaults = UserDefaults.standard
        let endpoint = savedEndpoint(defaults)
        guard defaults.string(forKey: "SetupVerifiedEndpoint") == endpoint,
              let model = defaults.string(forKey: "PlannerModel"),
              let apiName = defaults.string(forKey: "PlannerAPI"),
              let api = ModelAPI(rawValue: apiName),
              defaults.string(forKey: "InstaBoxPlannerEndpoint") != endpoint else { return nil }
        let requiresKey = defaults.bool(forKey: "PlannerRequiresKey")
        let key = requiresKey ? KeychainStore.loadPlannerKey(endpoint: endpoint) : ""
        guard !requiresKey || !key.isEmpty else { return nil }
        return try? Planner(model: model, api: api, endpoint: endpoint, apiKey: key, onTiming: Timings.network)
    }

    static func restored(
        allowKeychain: Bool = true,
        allowCodexConsent: Bool = CodexPrivacy.hasCredentialConsent()
    ) -> Planner? {
        guard allowKeychain else { return nil }
        let defaults = UserDefaults.standard
        importPreviousSettings(into: defaults)
        if (defaults.string(forKey: "PlannerAPI") == "chatgpt-oauth" && !CodexPrivacy.hasDeclinedCredentials(defaults: defaults)) ||
            (allowCodexConsent && defaults.string(forKey: "PlannerModel") == nil) {
            if let data = KeychainStore.loadChatGPTSession(),
               let session = try? JSONDecoder().decode(ChatGPTSession.self, from: data) {
                let model = defaults.string(forKey: "ChatGPTModel") ?? ChatGPTClient.defaultModels[0]
                let client = ChatGPTClient(session: session) { updated in
                    if let encoded = try? JSONEncoder().encode(updated) {
                        KeychainStore.saveChatGPTSession(encoded)
                    }
                }
                return Planner(chatGPT: client, model: model)
            }
        }
        guard let name = defaults.string(forKey: "PlannerModel"),
              let api = ModelAPI(rawValue: defaults.string(forKey: "PlannerAPI") ?? ModelAPI.chat.rawValue)
        else { return nil }
        let endpoint = savedEndpoint(defaults)
        // A saved loopback address alone cannot identify a new tunnel after relaunch.
        if defaults.string(forKey: "InstaBoxPlannerEndpoint") == endpoint { return nil }
        let requiresKey = defaults.bool(forKey: "PlannerRequiresKey")
        let apiKey = requiresKey ? KeychainStore.loadPlannerKey(endpoint: endpoint) : ""
        if requiresKey && apiKey.isEmpty { return nil }
        return try? Planner(model: name, api: api, endpoint: endpoint, apiKey: apiKey,
                            onTiming: Timings.network)
    }
}
