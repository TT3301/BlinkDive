import Foundation

/// Privacy copy and consent gates for Codex / ChatGPT credentials.
/// BlinkDive may read a local Codex login so the user does not have to sign in
/// twice. Those tokens stay on this device and are never uploaded to BlinkDive
/// servers or any third party other than OpenAI endpoints required to use the
/// signed-in ChatGPT / Codex account.
public enum CodexPrivacy {
    public static let consentKey = "CodexCredentialConsent"
    public static let voiceConsentKey = "CodexVoiceAudioConsent"
    public static let declinedKey = "CodexCredentialDeclined"

    public static let credentialTitle = "Codex credentials stay on this Mac"

    public static let credentialStatement = """
    BlinkDive can read the Codex login already stored on this computer \
    (~/.codex/auth.json) or a ChatGPT session you create in Settings. \
    Reading the file is only so BlinkDive can reuse that sign-in for \
    ChatGPT login (multi-step planning) and Codex voice transcription.

    Access tokens and refresh tokens stay in the local Keychain. BlinkDive \
    never uploads Codex credentials to BlinkDive servers, analytics, or any \
    other third party. Tokens are sent only as Authorization headers to \
    OpenAI / ChatGPT endpoints when you ask BlinkDive to use that account.

    You can refuse this and keep BlinkDive fully local or sign in with \
    the browser instead. Disconnect clears the local session BlinkDive stored.
    """

    public static let voiceStatement = """
    Codex voice inside BlinkDive Live sends microphone audio to ChatGPT for \
    transcription after you opt in. Local commands still start from on-device \
    recognition while you are speaking. Audio is not stored by BlinkDive and \
    is not sent anywhere except ChatGPT for that transcription request.
    """

    public static func hasCredentialConsent(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: consentKey)
    }

    public static func hasDeclinedCredentials(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: declinedKey)
    }

    public static func grantCredentialConsent(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: consentKey)
        defaults.set(false, forKey: declinedKey)
    }

    public static func revokeCredentialConsent(defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: consentKey)
    }

    public static func declineCredentials(defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: consentKey)
        defaults.set(true, forKey: declinedKey)
    }

    public static func hasVoiceConsent(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: voiceConsentKey)
    }

    public static func grantVoiceConsent(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: voiceConsentKey)
    }

    public static func revokeVoiceConsent(defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: voiceConsentKey)
    }

    /// True when a Codex auth file is present. Does not read token values.
    public static func codexAuthFileExists(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/auth.json").path)
    }
}
