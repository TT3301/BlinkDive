import BlinkDiveMobileCore
import SwiftUI

enum Appearance: String {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct RootView: View {
    @AppStorage("blinkdive.appearance") private var appearance = Appearance.system
    @EnvironmentObject private var appState: AppState

    @AppStorage("blinkdive.welcomed") private var welcomed = false
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if welcomed {
                workspace
            } else {
                Welcome {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) { welcomed = true }
                }
            }
        }
        .preferredColorScheme(appearance.scheme)
        .environment(\.locale, appState.voiceLocale)
        .onChange(of: appState.selectedTab) { previous, current in
            if previous == .browser, current != .browser, appState.isListeningForBrowser {
                appState.stopAllVoiceAndActions()
            }
        }
        .onChange(of: scene) { _, phase in
            if phase == .active { Task { await appState.refreshConnection() } }
            if phase == .background {
                appState.releasePreparedSession()
                appState.enterBackground()
            }
        }
    }

    private var workspace: some View {
        TabView(selection: $appState.selectedTab) {
            TalkView()
                .tabItem {
                    Label("Talk", systemImage: "waveform.circle.fill")
                }
                .tag(AppTab.talk)

            BrowserControlView(browserController: appState.browserController)
                .tabItem {
                    Label("Browser", systemImage: "safari.fill")
                }
                .tag(AppTab.browser)

            if appState.pairedPayload != nil || appState.selectedTab == .desktop {
                DesktopRemoteView()
                    .tabItem { Label("Computer", systemImage: "desktopcomputer") }
                    .tag(AppTab.desktop)
            }
        }
        .tint(Color.accentColor)
        .sheet(isPresented: $appState.showTaskSetup) { TaskSetup() }
        .sheet(isPresented: $appState.showSettings) {
            SettingsView()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showQRScanner) {
            QRScannerSheet()
        }
    }
}

struct ConnectionStatusPill: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Button {
            appState.showSettings = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .foregroundStyle(.primary)
        }
        .accessibilityLabel("Settings, \(appState.connectionBadgeTitle)")
    }
}
