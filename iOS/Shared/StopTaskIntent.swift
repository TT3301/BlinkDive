import AppIntents

struct StopTaskIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop BlinkDive"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Activity")
    var activityID: String

    init() {}

    init(activityID: String) {
        self.activityID = activityID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let app = AppState.shared
        if app.liveActivity.currentID == activityID {
            if app.liveActivity.isDesktop {
                app.liveActivity.end()
            } else {
                app.stopAllVoiceAndActions()
            }
        }
        #endif
        return .result()
    }
}
