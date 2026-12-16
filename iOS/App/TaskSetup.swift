import ActivityKit
import AVFoundation
import BlinkDiveMobileCore
import Speech
import SwiftUI

struct TaskSetup: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var mic = AVAudioApplication.shared.recordPermission
    @State private var speech = SpeechCheck.checking
    @State private var activities = ActivityAuthorizationInfo().areActivitiesEnabled
    @State private var settings = false
    @State private var deviceSetup = false
    @ObservedObject private var device = DeviceControl.shared
    @State private var returnedFromSettings = false

    private var inBrowser: Bool { app.selectedTab == .browser }

    private enum SpeechCheck {
        case checking, ready, download, permission, blocked, unavailable

        var label: LocalizedStringKey {
            switch self {
            case .checking: "Checking…"
            case .ready: "Ready"
            case .download: "Download on start"
            case .permission: "Ask on start"
            case .blocked: "Off"
            case .unavailable: "Unavailable"
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let error = app.setupError, !returnedFromSettings {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    LiveLanguagePicker()
                    if !inBrowser { Toggle("BlinkDive Live", isOn: $app.blinkLive) }
                    LabeledContent("Microphone") {
                        switch mic {
                        case .denied: Text("Off")
                        case .granted: Text("Ready")
                        default: Text("Ask on start")
                        }
                    }
                    LabeledContent("On-device speech") { Text(speech.label) }
                    if speech == .unavailable {
                        Text("Try another language or type your request.").font(.subheadline)
                    }
                    LabeledContent("Live Activities") { Text(activities ? "On" : "Off") }
                    if mic == .denied || speech == .blocked || !activities {
                        Link("Open iPhone Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                    }
                } footer: {
                    if inBrowser {
                        Text("Keep this page open while you speak. Check the steps before you run them.")
                    } else {
                        Text("Once you see Listening, swipe up to go Home. The mic stays on during the task. Tap Stop in BlinkDive or the Live Activity to end it.")
                    }
                }
                Section {
                    if !inBrowser {
                        if app.blinkLive {
                            Toggle("Keep listening", isOn: $app.continuousListening)
                            Toggle("Speak replies", isOn: $app.speakReplies)
                            Toggle("Hands-free navigation", isOn: $app.handsFreeNavigation)
                            Button { deviceSetup = true } label: {
                                Label(device.canNavigate ? "Control verified" : "Device setup",
                                      systemImage: device.canNavigate ? "checkmark.seal.fill" : "iphone.gen3")
                            }
                        }
                        Label("Maps, web searches and Shortcuts", systemImage: "iphone")
                    }
                    Label("Review steps in the browser", systemImage: "safari")
                } header: {
                    Text("On this iPhone")
                } footer: {
                    if inBrowser {
                        Text("For custom steps, your assistant receives the page title, address and visible control labels.")
                    } else {
                        Text("After device verification, say “Open Settings”, “General”, then “About”. Live can speak the serial number aloud. Other actions require review.")
                    }
                }
                Section {
                    switch app.connectionMode {
                    case .onDevice:
                        LabeledContent("Apple Intelligence") { Text(app.onDeviceAvailable ? "Ready" : "Unavailable") }
                    case .directAPI:
                        LabeledContent("API") { Text(app.isReadyForQuestions ? "Configured" : "Setup needed") }
                    case .pairedPC:
                        LabeledContent("Computer") { Text(app.isPaired ? "Connected" : "Offline") }
                    }
                    Button("Assistant settings") { settings = true }
                } header: {
                    Text("For questions")
                } footer: {
                    if app.connectionMode == .directAPI && app.directAPIKey.isEmpty {
                        Text("Check the connection in Settings if your provider needs an API key.")
                    } else if !inBrowser && !app.isReadyForQuestions {
                        Text("You can still use the phone commands above.")
                    }
                }
            }
            .navigationTitle("Voice task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
            .safeAreaInset(edge: .bottom) {
                Button {
                    app.startVoiceTask(inBrowser: inBrowser)
                } label: {
                    Label("Start listening", systemImage: "mic.fill")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(mic == .denied || [.checking, .unavailable, .blocked].contains(speech))
                .padding()
                .background(.bar)
            }
            .sheet(isPresented: $deviceSetup) { DeviceSetup(device: device) }
            .sheet(isPresented: $settings) { SettingsView() }
            .task(id: app.voiceLocale.identifier) { await refresh() }
            .onChange(of: scene) { _, phase in
                if phase == .background { returnedFromSettings = true }
                if phase == .active { Task { await refresh() } }
            }
        }
    }

    private func refresh() async {
        mic = AVAudioApplication.shared.recordPermission
        activities = ActivityAuthorizationInfo().areActivitiesEnabled
        speech = .checking
        let locale = app.voiceLocale
        let result = await checkSpeech(locale)
        if !Task.isCancelled, locale == app.voiceLocale { speech = result }
    }

    private func checkSpeech(_ locale: Locale) async -> SpeechCheck {
        if #available(iOS 26.0, *), SpeechTranscriber.isAvailable,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let module = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
            switch await AssetInventory.status(forModules: [module]) {
            case .installed: return .ready
            case .supported, .downloading: return .download
            default: break
            }
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.supportsOnDeviceRecognition else { return .unavailable }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return recognizer.isAvailable ? .ready : .unavailable
        case .notDetermined: return .permission
        default: return .blocked
        }
    }
}

struct LanguagePicker: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        Picker("Language", selection: $app.language) {
            Text("Follow System").tag(AppLanguage.system)
            Text("English").tag(AppLanguage.english)
            Text("简体中文").tag(AppLanguage.simplified)
            Text("繁體中文").tag(AppLanguage.traditional)
        }
    }
}

struct LiveLanguagePicker: View {
    @EnvironmentObject private var app: AppState
    var body: some View {
        Picker("Voice language", selection: $app.liveLanguage) {
            ForEach(LiveLanguage.allCases, id: \.self) { locale in
                Text(LocalizedStringKey(locale.title)).tag(locale)
            }
        }
    }
}
