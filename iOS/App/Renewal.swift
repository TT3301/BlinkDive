import AppIntents
import BlinkDiveMobileCore
import SwiftUI

struct ProfileExpirationIntent: AppIntent {
    static var title: LocalizedStringResource = "Get BlinkDive Profile Expiration"

    func perform() async throws -> some IntentResult & ReturnsValue<Date> {
        guard let date = ProvisioningProfile.installedExpiration() else {
            throw ProfileError.unavailable
        }
        return .result(value: date)
    }

    private enum ProfileError: Error, CustomLocalizedStringResourceConvertible {
        case unavailable
        var localizedStringResource: LocalizedStringResource { "Profile date unavailable. Check your installer." }
    }
}

struct RenewalView: View {
    @Environment(\.scenePhase) private var scene
    @Environment(\.openURL) private var openURL
    @State private var expiration = ProvisioningProfile.installedExpiration()
    @State private var openFailed = false
    @AppStorage("blinkdive.refreshShortcut") private var name = "Refresh BlinkDive"

    var body: some View {
        Form {
            Section("Embedded profile") {
                if let expiration {
                    LabeledContent("Expires") {
                        Text(expiration, format: .dateTime.year().month().day().hour().minute())
                    }
                } else {
                    Text("Profile date unavailable. Check your installer.")
                }
                Text("For Xcode installs, rebuild in Xcode before expiry. App Store installs renew automatically.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("Installed with SideStore") {
                Text("Sign in with your Apple Account in SideStore. Check that BlinkDive appears in My Apps and refresh it once on Wi-Fi.")
                Link("SideStore setup", destination: URL(string: "https://docs.sidestore.io/docs/installation/install")!)
            }
            Section("Create your shortcut") {
                Text("In Shortcuts, create a shortcut with the name below. Connect the local VPN you set up for SideStore, wait a few seconds, then add SideStore’s Refresh All Apps action.")
                TextField("Shortcut name", text: $name).autocorrectionDisabled()
                Link("Open Shortcuts", destination: URL(string: "shortcuts://")!)
                Button("Run shortcut") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let url = PhoneAction.shortcut(trimmed).url else { return }
                    openFailed = false
                    openURL(url) { opened in openFailed = !opened }
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if openFailed { Text("Couldn’t open Shortcuts.") }
            }
            Section("Daily automation") {
                Text("In Shortcuts, choose Automation, then Time of Day. Pick Daily and Run Immediately. Select your shortcut and confirm.")
                Text("Check My Apps in SideStore after the first run. Refresh All Apps renews every app it manages.")
                Link("Apple automation guide", destination: URL(string: "https://support.apple.com/guide/shortcuts/add-automations-apdfbdbd7123/ios")!)
            }
        }
        .navigationTitle("Signing & renewal")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scene) { _, phase in
            if phase == .active { expiration = ProvisioningProfile.installedExpiration() }
        }
    }
}
