import Foundation
import Security

/// Stores only the user's optional Direct OpenAI-compatible API key in the iOS Keychain.
/// Paired PC session tokens are intentionally never persisted to Keychain or disk.
enum KeychainStore {
    private static let service = "com.byte271.blinkdive.ios"
    private static func account(for url: URL) -> String {
        "direct-api:\(url.host?.lowercased() ?? ""):\(url.port ?? 443)"
    }

    static func loadAPIKey(for url: URL?) -> String {
        guard let url else { return "" }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: url),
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
    static func saveAPIKey(_ key: String, for url: URL?) -> Bool {
        guard let url else { return false }
        deleteAPIKey(for: url)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return true
        }
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: url),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static private static func deleteAPIKey(for url: URL) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: url)
        ]
        SecItemDelete(query as CFDictionary)
    }
}
