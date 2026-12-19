import SwiftUI

@main
struct BlinkDiveApp: App {
    @StateObject private var appState = AppState.shared

    init() {
        // UI tests exercise the introduction repeatedly on a simulator whose
        // container persists between runs. An explicit test argument restores
        // the first-launch state; production launches never receive it.
        if ProcessInfo.processInfo.arguments.contains("-blinkdive.reset") {
            UserDefaults.standard.removeObject(forKey: "blinkdive.welcomed")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .onOpenURL { url in
                    appState.handleDeepLink(url)
                }
        }
    }
}
