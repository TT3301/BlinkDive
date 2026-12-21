import XCTest
@testable import DiveCore

final class CodexPrivacyTests: XCTestCase {
    func testCredentialStatementDisclosesLocalReadAndNoUpload() {
        let text = CodexPrivacy.credentialStatement.lowercased()
        XCTAssertTrue(text.contains(".codex/auth.json"))
        XCTAssertTrue(text.contains("never uploads"))
        XCTAssertTrue(text.contains("keychain"))
        XCTAssertFalse(CodexPrivacy.hasCredentialConsent(defaults: isolatedDefaults()))
    }

    func testConsentRoundTrip() {
        let defaults = isolatedDefaults()
        XCTAssertFalse(CodexPrivacy.hasCredentialConsent(defaults: defaults))
        CodexPrivacy.grantCredentialConsent(defaults: defaults)
        XCTAssertTrue(CodexPrivacy.hasCredentialConsent(defaults: defaults))
        CodexPrivacy.revokeCredentialConsent(defaults: defaults)
        XCTAssertFalse(CodexPrivacy.hasCredentialConsent(defaults: defaults))
    }

    func testVoiceStatementMentionsChatGPTAudio() {
        XCTAssertTrue(CodexPrivacy.voiceStatement.lowercased().contains("chatgpt"))
        XCTAssertTrue(CodexPrivacy.voiceStatement.lowercased().contains("microphone"))
    }

    private func isolatedDefaults() -> UserDefaults {
        let name = "blinkdive.privacy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}
