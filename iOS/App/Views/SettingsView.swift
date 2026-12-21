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
    @State private var onboarding = false
    @State private var deviceSetup = false

    var body: some View {
        NavigationStack {
            Form {
                // Account-style Dual-Mode Switcher
                Section {
                    ForEach(BlinkDiveAppMode.allCases, id: \.self) { mode in
                        ModeAccountRow(
                            mode: mode,
                            selected: appState.appMode == mode,
                            badgeText: modeBadge(for: mode)
                        ) {
                            withAnimation(.smooth(duration: 0.24)) {
                                appState.switchAppMode(mode)
                            }
                        }
                    }
                } header: {
                    Text("Mode · Switch like an account")
                } footer: {
                    Text("Standalone iPhone runs without a PC using on-device Apple AI or InstaBox GPU. Remote Computer mirrors and controls 1 paired Windows PC over Wi-Fi.")
                }

                // Assistant & InstaBox GPU Models
                Section {
                    Picker("Assistant", selection: $appState.connectionMode) {
                        ForEach(ConnectionMode.allCases, id: \.self) { mode in
                            Text(LocalizedStringKey(mode.title)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if appState.connectionMode == .onDevice {
                        if appState.onDeviceAvailable {
                            Label("Apple Intelligence · On-Device", systemImage: "apple.intelligence")
                                .foregroundStyle(.primary)
                        } else {
                            Text("Apple Intelligence is unavailable on this device. On-device Apple Speech, Maps, web search, and InstaBox GPU still work.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if appState.connectionMode == .directAPI {
                        instaBoxPresetPicker
                        apiFields
                    }

                    if appState.connectionMode == .pairedPC {
                        if let payload = appState.pairedPayload, appState.isPaired {
                            Label("Using paired Windows PC (\(payload.host))", systemImage: "desktopcomputer")
                                .font(.subheadline)
                        } else {
                            Text("Pair a Windows PC below to route assistant questions through it.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("AI Model & InstaBox GPU")
                } footer: {
                    Text("Connect directly to your InstaBox GPU server (RTX 5090 Qwen3-VL) or any OpenAI-compatible HTTPS endpoint. Keys are stored only in iOS Keychain.")
                }

                // Windows PC Pairing (Strictly 1 PC at a time)
                Section {
                    ComputerConnection { scanning = true }
                } header: {
                    Text("Paired Windows PC (1 device)")
                } footer: {
                    Text("Both devices need the same Wi-Fi. Only one Windows PC can be paired at a time — scanning a new QR code replaces the previous connection.")
                }

                // BlinkDive Live & Apple Speech AI
                Section {
                    Toggle("BlinkDive Live", isOn: $appState.blinkLive)
                    Toggle("Use on-device Apple Speech AI", isOn: $appState.preferAppleSpeech)
                    LiveLanguagePicker()
                    Toggle("Keep listening after replies", isOn: $appState.continuousListening)
                    Toggle("Speak replies", isOn: $appState.speakReplies)
                } header: {
                    Text("Voice")
                } footer: {
                    Text("BlinkDive Live defaults to on-device Apple AI speech recognition on iPhone. Audio stays private on your device.")
                }

                // General, Appearance, Icon Color & Christmas DIY
                Section("General & Holiday DIY") {
                    Picker("Appearance", selection: $appearance) {
                        Text("Follow System").tag(Appearance.system)
                        Text("Light").tag(Appearance.light)
                        Text("Dark").tag(Appearance.dark)
                    }
                    LanguagePicker()
                    HStack {
                        Text("Icon & orb color")
                        Spacer()
                        let swatches: [Color] = [
                            Color(red: 0.05, green: 0.05, blue: 0.07),
                            Color(red: 0.94, green: 0.94, blue: 0.96),
                            Color(red: 0.86, green: 0.15, blue: 0.15),
                            Color(red: 0.08, green: 0.50, blue: 0.24),
                            Color(red: 0.01, green: 0.52, blue: 0.78),
                            Color(red: 0.85, green: 0.47, blue: 0.02)
                        ]
                        HStack(spacing: 8) {
                            ForEach(0..<swatches.count, id: \.self) { idx in
                                Button {
                                    appState.iconColorIndex = idx
                                } label: {
                                    Circle()
                                        .fill(swatches[idx])
                                        .frame(width: 22, height: 22)
                                        .overlay(
                                            Circle().strokeBorder(
                                                appState.iconColorIndex == idx ? Color.accentColor : Color.gray.opacity(0.4),
                                                lineWidth: appState.iconColorIndex == idx ? 2.2 : 1
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Toggle("Merry Christmas · Snowfall ❄️", isOn: $appState.christmasSnow)
                    Picker("Voice orb topper", selection: $appState.orbTopperIndex) {
                        Text("None").tag(0)
                        Text("Snowman ⛄").tag(1)
                        Text("Santa Hat 🎅").tag(2)
                        Text("Pine Tree 🎄").tag(3)
                    }
                    Button("Device setup") { deviceSetup = true }
                        .disabled(appState.phone.busy || appState.voiceTaskActive || appState.isSendingDesktopCommand)
                        .sheet(isPresented: $deviceSetup) { DeviceSetup(device: DeviceControl.shared) }
                    Button("Replay introduction") { onboarding = true }
                    NavigationLink("Signing & renewal") { RenewalView() }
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
            .fullScreenCover(isPresented: $onboarding) { Welcome { onboarding = false } }
            .sheet(isPresented: $scanning) { QRScannerSheet() }
        }
    }

    private func modeBadge(for mode: BlinkDiveAppMode) -> String {
        switch mode {
        case .standalonePhone:
            if appState.connectionMode == .directAPI {
                let short = appState.directConfig.model.split(separator: "/").last.map(String.init) ?? "API"
                return short
            }
            return appState.onDeviceAvailable ? "Apple AI" : "On iPhone"
        case .remoteComputer:
            if let payload = appState.pairedPayload, appState.isPaired {
                return payload.host
            }
            return "Not paired"
        }
    }

    private var instaBoxPresetPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("InstaBox GPU Presets")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(InstaBoxModelPreset.recommended) { preset in
                        let selected = appState.directConfig.model == preset.modelID
                        Button {
                            appState.applyInstaBoxPreset(preset)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.displayName)
                                    .font(.caption.weight(.semibold))
                                Text("\(preset.vramHint) · \(preset.latencyHint)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                selected ? Color.accentColor.opacity(0.16) : Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var apiFields: some View {
        TextField("HTTPS endpoint (e.g. InstaBox / OpenAI)", text: $appState.directConfig.endpoint)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
        TextField("Model ID", text: $appState.directConfig.model)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        SecureField("Bearer token / API key", text: $appState.directAPIKey)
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

private struct ModeAccountRow: View {
    let mode: BlinkDiveAppMode
    let selected: Bool
    let badgeText: String
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                Image(systemName: mode.iconName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(selected ? .white : .primary)
                    .frame(width: 40, height: 40)
                    .background(
                        selected
                            ? Color(red: 0.24, green: 0.81, blue: 0.56)
                            : Color.primary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(mode.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(badgeText)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    Text(mode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color(red: 0.24, green: 0.81, blue: 0.56))
                } else {
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.20), lineWidth: 1.4)
                        .frame(width: 20, height: 20)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ComputerConnection: View {
    @EnvironmentObject private var app: AppState
    let scan: () -> Void

    var body: some View {
        if let payload = app.pairedPayload {
            LabeledContent(app.isPaired ? "Connected PC" : "Offline", value: payload.displayAddress)
            if !app.remoteMachineName.isEmpty {
                LabeledContent("Computer", value: app.remoteMachineName)
            }
            if app.offline {
                Button(app.checking ? "Connecting…" : "Reconnect") {
                    Task { await app.refreshConnection() }
                }
                .disabled(app.checking)
            }
            Button(action: scan) {
                Label("Replace with another PC", systemImage: "qrcode.viewfinder")
            }
            Button("Disconnect PC", role: .destructive) {
                app.disconnectPC()
            }
        } else {
            Button(action: scan) {
                Label("Pair Windows PC", systemImage: "qrcode.viewfinder")
            }
        }
        if let banner = app.pairingStatusBanner {
            Text(banner).font(.footnote).foregroundStyle(.secondary)
        }
    }
}
