import ActivityKit
import BlinkDiveMobileCore
import Foundation

@MainActor
final class LiveActivityManager: ObservableObject {
    @Published private(set) var isActive: Bool = false
    private(set) var isDesktop = false
    var currentID: String? { currentActivity?.id }
    private var start: Date?
    private var pending: Task<Void, Never>?
    private var currentActivity: Activity<BlinkDiveActivityAttributes>?

    init() {
        for activity in Activity<BlinkDiveActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func update(
        phase: VoicePhase,
        headline: String,
        detail: String,
        connectionLabel: String,
        openLabel: String,
        stopLabel: String,
        stepIndex: Int = 0,
        totalSteps: Int = 0,
        requiresApproval: Bool = false,
        voiceActive: Bool = false,
        interruptLabel: String? = nil,
        turnToken: String? = nil
    ) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            end()
            return
        }

        var state = BlinkDiveActivityAttributes.ContentState(
            phase: phase,
            headline: headline,
            detail: detail,
            connectionLabel: connectionLabel,
            stepIndex: stepIndex,
            totalSteps: totalSteps,
            requiresApproval: requiresApproval
        )

        isDesktop = phase == .waitingPC
        state.stopLabel = stopLabel
        state.openLabel = openLabel
        if let activity = currentActivity, activity.activityState == .dismissed || activity.activityState == .ended {
            currentActivity = nil
            start = nil
        }
        if voiceActive && start == nil { start = Date() }
        state.voiceActive = voiceActive
        state.interruptLabel = interruptLabel
        state.turnToken = turnToken
        state.startedAt = voiceActive ? start : nil
        if let activity = currentActivity {
            let previous = pending
            pending = Task {
                await previous?.value
                guard !Task.isCancelled, self.currentID == activity.id else { return }
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
            isActive = true
        } else {
            let attributes = BlinkDiveActivityAttributes(sessionTitle: "BlinkDive")
            do {
                currentActivity = try Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                )
                isActive = true
            } catch {
                isDesktop = false
                isActive = false
            }
        }
    }

    func end() {
        pending?.cancel()
        pending = nil
        start = nil
        isDesktop = false
        guard let activity = currentActivity else {
            isActive = false
            return
        }
        currentActivity = nil
        isActive = false
        let finalState = BlinkDiveActivityAttributes.ContentState(
            phase: .idle,
            headline: "Ready",
            detail: "Session ended",
            connectionLabel: "BlinkDive"
        )
        Task {
            await activity.end(
                ActivityContent(state: finalState, staleDate: nil),
                dismissalPolicy: .immediate
            )
        }
    }
}
