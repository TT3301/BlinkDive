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
                app.stopFromIsland()
            }
        }
        #endif
        return .result()
    }
}

/// Routes an interruption into the already active microphone session.
/// It cannot start the microphone from the lock screen or an old activity.
struct InterruptLiveIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Interrupt BlinkDive"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Activity") var activityID: String
    @Parameter(title: "Turn") var turn: String

    init() {}
    init(activityID: String, turn: String) {
        self.activityID = activityID
        self.turn = turn
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let app = AppState.shared
        if app.liveActivity.currentID == activityID { app.interruptFromIsland(turn) }
        #endif
        return .result()
    }
}
