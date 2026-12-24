import Foundation
import Security
import DiveCore

/// Persists optional model API keys in the macOS Keychain.
/// Keys never go into UserDefaults or the repository.
enum KeychainStore {
    private static let service = "com.byte271.blinkdive.macos"

    static func loadPlannerKey(endpoint: String) -> String {
        if !CodexPrivacy.hasCredentialConsent(),
           UserDefaults.standard.string(forKey: "ExplicitPlannerEndpointConsent") != endpoint { return "" }
        return load(account: plannerAccount(endpoint))
    }

    static func resetAllAppKeys() -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        let result = SecItemDelete(query as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }

    @discardableResult
    static func savePlannerKey(_ key: String, endpoint: String) -> Bool {
        save(key, account: plannerAccount(endpoint))
    }

    static func saveExplicitPlannerKey(_ key: String, endpoint: String) -> Bool {
        let account = plannerAccount(endpoint)
        guard !key.isEmpty, save(key, account: account) else { return false }
        UserDefaults.standard.set(account, forKey: "ExplicitPlannerKeyConsent")
        UserDefaults.standard.set(endpoint, forKey: "ExplicitPlannerEndpointConsent")
        return load(account: account) == key
    }

    static func deletePlannerKey(endpoint: String) {
        delete(account: plannerAccount(endpoint))
    }

    static func loadGeminiKey() -> String {
        load(account: "gemini-live")
    }

    @discardableResult
    static func saveGeminiKey(_ key: String) -> Bool {
        save(key, account: "gemini-live")
    }

    static func loadInstaBoxKey() -> String {
        load(account: "instabox-api")
    }

    @discardableResult
    static func saveInstaBoxKey(_ key: String) -> Bool {
        save(key, account: "instabox-api")
    }

    static func deleteInstaBoxKey() {
        delete(account: "instabox-api")
    }

    static func loadChatGPTSession() -> Data? {
        let raw = load(account: "chatgpt-oauth-session")
        return raw.isEmpty ? nil : Data(raw.utf8)
    }

    @discardableResult
    static func saveChatGPTSession(_ data: Data) -> Bool {
        guard let str = String(data: data, encoding: .utf8) else { return false }
        return save(str, account: "chatgpt-oauth-session")
    }

    static func deleteChatGPTSession() {
        delete(account: "chatgpt-oauth-session")
    }

    private static func plannerAccount(_ endpoint: String) -> String {
        "planner:\(endpoint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    private static func load(account: String) -> String {
        guard CodexPrivacy.hasCredentialConsent() ||
            (account.hasPrefix("planner:") && UserDefaults.standard.string(forKey: "ExplicitPlannerKeyConsent") == account)
            else { return "" }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            return ""
        }
        return key
    }

    @discardableResult
    private static func save(_ key: String, account: String) -> Bool {
        delete(account: account)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return true
        }
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    private static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
