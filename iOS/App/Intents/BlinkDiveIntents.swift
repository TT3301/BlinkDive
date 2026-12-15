import AppIntents
import BlinkDiveMobileCore
import Foundation

@available(iOS 17.0, *)
struct AskBlinkDiveIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask BlinkDive"
    static var description = IntentDescription(
        "Ask BlinkDive a question using your paired computer or Direct OpenAI-compatible HTTPS API."
    )

    @Parameter(title: "Question")
    var question: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let answer = try await AppState.shared.askBackend(question: question, previous: nil)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

@available(iOS 17.0, *)
struct SendDesktopCommandIntent: AppIntent {
    static var title: LocalizedStringResource = "Send Command to Computer"
    static var description = IntentDescription(
        "Send a desktop command to your paired Windows PC via BlinkDive Pairing v1. The PC requires local confirmation."
    )

    @Parameter(title: "Command")
    var command: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let response = await AppState.shared.sendDesktopCommand(command) else {
            let message = "BlinkDive is not paired with a computer. Open BlinkDive and scan the desktop QR code."
            return .result(value: message, dialog: IntentDialog(stringLiteral: message))
        }
        return .result(value: response, dialog: IntentDialog(stringLiteral: response))
    }
}

@available(iOS 17.0, *)
struct OpenBlinkDiveVoiceIntent: AppIntent {
    static var title: LocalizedStringResource = "Talk to BlinkDive"
    static var description = IntentDescription(
        "Open BlinkDive directly into continuous, interruptible voice conversation mode."
    )
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppState.shared.selectedTab = .talk
        AppState.shared.toggleOrInterruptVoice()
        return .result()
    }
}

@available(iOS 17.0, *)
struct BlinkDiveShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenBlinkDiveVoiceIntent(),
            phrases: [
                "Talk to \(.applicationName)",
                "Start voice in \(.applicationName)"
            ],
            shortTitle: "Talk to BlinkDive",
            systemImageName: "waveform.circle.fill"
        )
        AppShortcut(
            intent: AskBlinkDiveIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) a question"
            ],
            shortTitle: "Ask BlinkDive",
            systemImageName: "bubble.left.and.text.bubble.right.fill"
        )
        AppShortcut(
            intent: SendDesktopCommandIntent(),
            phrases: [
                "Send a desktop command with \(.applicationName)"
            ],
            shortTitle: "Desktop Command",
            systemImageName: "desktopcomputer"
        )
    }
}
