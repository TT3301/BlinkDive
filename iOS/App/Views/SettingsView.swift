import BlinkDiveMobileCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var testStatus: String?
    @State private var connectionTest: Task<Void, Never>?
    private var isTesting: Bool { connectionTest != nil }

    @AppStorage("blinkdive.appearance") private var appearance = Appearance.system
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Appearance", selection: $appearance) {
                        Text("Follow System").tag(Appearance.system)
                        Text("Light").tag(Appearance.light)
                        Text("Dark").tag(Appearance.dark)
                    }
                    LanguagePicker()
                    NavigationLink("Signing & renewal") { RenewalView() }
                }
                Section("Assistant") {
                    Picker("Assistant", selection: $appState.connectionMode) {
                        ForEach(ConnectionMode.allCases, id: \.self) { mode in
                            Text(LocalizedStringKey(mode.title)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    if appState.connectionMode == .onDevice {
                        if appState.onDeviceAvailable {
                            Label("Apple Intelligence", systemImage: "apple.intelligence")
                        } else {
                            Text("Apple Intelligence is unavailable. You can still search the web, open Maps and run shortcuts by name.")
                                .font(.subheadline)
                        }
                    }
                    if appState.connectionMode == .directAPI {
                        apiFields
                    }
                }

                Section {
                    Toggle("Keep listening after replies", isOn: $appState.continuousListening)
                    Toggle("Speak replies", isOn: $appState.speakReplies)
                } header: {
                    Text("Voice")
                } footer: {
                    Text("Apple transcribes speech on this iPhone. Only text goes to your selected assistant.")
                }

                Section {
                    ComputerConnection { scanning = true }
                } header: {
                    Text("Windows PC")
                } footer: {
                    Text("Both devices need the same Wi-Fi. Pairing lasts up to 24 hours and ends when either app quits.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .preferredColorScheme(appearance.scheme)
            .onChange(of: appState.directConfig) { invalidateTest() }
            .onChange(of: appState.directAPIKey) { invalidateTest() }
            .onChange(of: appState.connectionMode) { invalidateTest() }
            .onDisappear { invalidateTest() }
            .sheet(isPresented: $scanning) { QRScannerSheet() }
        }
    }

    @ViewBuilder
    private var apiFields: some View {
        TextField("HTTPS endpoint", text: $appState.directConfig.endpoint)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
        TextField("Model", text: $appState.directConfig.model)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        SecureField("API key", text: $appState.directAPIKey)
            .disabled((try? appState.directConfig.validatedURL()) == nil)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        Button(isTesting ? "Testing…" : "Test Connection") { runConnectionTest() }
            .disabled(isTesting)
        if let testStatus { Text(testStatus).font(.footnote) }
    }

    private func invalidateTest() {
        connectionTest?.cancel()
        connectionTest = nil
        testStatus = nil
    }

    private func runConnectionTest() {
        invalidateTest()
        connectionTest = Task {
            let result = await appState.testDirectAPIConnection()
            guard !Task.isCancelled else { return }
            connectionTest = nil
            switch result {
            case .success(let reply):
                testStatus = "Connected. Model replied: \(reply)"
            case .failure(let error):
                testStatus = "Failed: \(error.localizedDescription)"
            }
        }
    }
}

struct ComputerConnection: View {
    @EnvironmentObject private var app: AppState
    let scan: () -> Void

    var body: some View {
        if let payload = app.pairedPayload {
            LabeledContent(app.isPaired ? "Connected" : "Offline", value: payload.displayAddress)
            if app.offline {
                Button(app.checking ? "Connecting…" : "Reconnect") {
                    Task { await app.refreshConnection() }
                }
                .disabled(app.checking)
            }
            Button("Disconnect", role: .destructive) {
                app.disconnectPC()
                app.selectedTab = .talk
            }
        } else {
            Button(action: scan) {
                Label("Pair Computer", systemImage: "qrcode.viewfinder")
            }
        }
        if let banner = app.pairingStatusBanner {
            Text(banner).font(.footnote).foregroundStyle(.secondary)
        }
    }
}
