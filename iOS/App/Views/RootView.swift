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
        .environment(\.locale, appState.language.locale())
        .environmentObject(appState.phone)
        .onChange(of: scene) { _, phase in
            if phase == .active {
                Task { await appState.refreshConnection() }
                if appState.appMode == .remoteComputer && appState.isPaired {
                    appState.startRemoteScreenStream()
                }
            }
            if phase == .background {
                appState.releasePreparedSession()
                appState.enterBackground()
            }
        }
    }

    private var workspace: some View {
        Group {
            switch appState.appMode {
            case .remoteComputer:
                DesktopRemoteView()
            case .standalonePhone:
                standaloneWorkspace
            }
        }
        .tint(Color.accentColor)
        .overlay { IOSSnowOverlay(enabled: appState.christmasSnow) }
        .sheet(isPresented: $appState.showTaskSetup) { TaskSetup() }
        .sheet(isPresented: $appState.showSettings) {
            SettingsView()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showQRScanner) {
            QRScannerSheet()
        }
    }

    private var standaloneWorkspace: some View {
        TabView(selection: $appState.selectedTab) {
            TalkView().toolbar(.hidden, for: .tabBar).tag(AppTab.talk)
            BrowserControlView(browserController: appState.browserController)
                .toolbar(.hidden, for: .tabBar).tag(AppTab.browser)
            SavedRequests().toolbar(.hidden, for: .tabBar).tag(AppTab.skills)
            PhoneDesk().toolbar(.hidden, for: .tabBar).tag(AppTab.phone)
        }
        // Keep one animated Liquid Glass dock overlay across tabs in Standalone iPhone mode.
        .overlay(alignment: .bottom) { TideDock(tab: $appState.selectedTab) }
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
