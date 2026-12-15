import BlinkDiveMobileCore
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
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

            DesktopRemoteView()
                .tabItem {
                    Label("Desktop", systemImage: "desktopcomputer")
                }
                .tag(AppTab.desktop)
        }
        .tint(Color.accentColor)
        .sheet(isPresented: $appState.showSettings) {
            SettingsView()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showQRScanner) {
            QRScannerSheet { scanned in
                appState.pairWithQRString(scanned)
            }
        }
    }
}

struct ConnectionStatusPill: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Button {
            appState.showSettings = true
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(appState.isReadyForQuestions ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Image(systemName: appState.connectionMode == .pairedPC ? "lock.shield.fill" : "network")
                    .font(.caption2.weight(.semibold))
                Text(appState.connectionBadgeTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Connection mode: \(appState.connectionBadgeTitle)")
    }
}
