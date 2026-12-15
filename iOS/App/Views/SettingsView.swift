import BlinkDiveMobileCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var testStatus: String?
    @State private var isTesting: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Assistant Connection") {
                    Picker("Mode", selection: $appState.connectionMode) {
                        ForEach(ConnectionMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if appState.connectionMode == .pairedPC {
                        if let payload = appState.pairedPayload, appState.isPaired {
                            LabeledContent("Paired Host", value: payload.displayAddress)
                            LabeledContent("TLS SHA-256", value: payload.shortFingerprint)
                            Button("Disconnect PC", role: .destructive) {
                                appState.disconnectPC()
                            }
                        } else {
                            Button {
                                dismiss()
                                appState.showQRScanner = true
                            } label: {
                                Label("Scan Desktop QR Code", systemImage: "qrcode.viewfinder")
                            }
                        }
                    }
                }

                Section {
                    TextField("https://api.openai.com/v1/chat/completions", text: $appState.directConfig.endpoint)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Model ID (e.g. gpt-4o-mini)", text: $appState.directConfig.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API Key (stored in iOS Keychain)", text: $appState.directAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        runConnectionTest()
                    } label: {
                        HStack {
                            Text("Test HTTPS API Connection")
                            Spacer()
                            if isTesting { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isTesting)

                    if let testStatus {
                        Text(testStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Direct OpenAI-Compatible HTTPS API")
                } footer: {
                    Text("Requires HTTPS with redirects disabled. Keys are stored only in this device's Keychain and are never sent to a paired PC.")
                }

                Section("Voice & Dynamic Island") {
                    Toggle("Continuous hands-free listening", isOn: $appState.continuousListening)
                    Toggle("Speak assistant replies", isOn: $appState.speakReplies)
                    Text("Tap the voice orb or Dynamic Island at any time to interrupt a spoken reply immediately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("iOS Screen Control & Cross-App Boundaries") {
                    VStack(alignment: .leading, spacing: 8) {
                        boundaryRow(
                            icon: "safari.fill",
                            title: "Built-in Browser (Full Reviewable Control)",
                            detail: "Inspects visible controls, highlights targets on screen, and executes confirmed tap, fill, scroll, and navigation steps using public WebKit APIs."
                        )
                        boundaryRow(
                            icon: "mic.badge.plus",
                            title: "Siri, Shortcuts & Action Button (App Intents)",
                            detail: "Trigger voice mode, ask BlinkDive, or send a desktop command via public App Intents."
                        )
                        boundaryRow(
                            icon: "lock.fill",
                            title: "Third-Party iOS Apps (Sandbox Boundary)",
                            detail: "Public iOS APIs do not allow reading or tapping inside unrelated third-party apps. BlinkDive never uses private APIs, system permission bypasses, or account token scraping."
                        )
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func boundaryRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.blue)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func runConnectionTest() {
        isTesting = true
        testStatus = nil
        Task {
            let result = await appState.testDirectAPIConnection()
            isTesting = false
            switch result {
            case .success(let reply):
                testStatus = "Connected. Model replied: \(reply)"
            case .failure(let error):
                testStatus = "Failed: \(error.localizedDescription)"
            }
        }
    }
}
