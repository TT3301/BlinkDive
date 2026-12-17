import ActivityKit
import BlinkDiveMobileCore
import Foundation

@MainActor
final class LiveActivityManager: ObservableObject {
    @Published private(set) var isActive: Bool = false
    private(set) var surface: ActivitySurface?
    var isDesktop: Bool { surface == .desktop }
    var currentID: String? { currentActivity?.id }
    private var start: Date?
    private var pending: Task<Void, Never>?
    private var queued: BlinkDiveActivityAttributes.ContentState?
    private var latest: BlinkDiveActivityAttributes.ContentState?
    private var currentActivity: Activity<BlinkDiveActivityAttributes>?

    init() {
        for activity in Activity<BlinkDiveActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func update(
        surface: ActivitySurface,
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

        state.surface = surface
        state.stopLabel = stopLabel
        state.openLabel = openLabel
        if self.surface != surface { end() }
        if let activity = currentActivity, activity.activityState == .dismissed || activity.activityState == .ended {
            end()
        }
        self.surface = surface
        if !voiceActive { start = nil }
        if voiceActive && start == nil { start = Date() }
        state.voiceActive = voiceActive
        state.interruptLabel = interruptLabel
        state.turnToken = turnToken
        state.startedAt = voiceActive ? start : nil
        guard state != latest else { return }
        latest = state
        if let activity = currentActivity {
            // Coalesce frequent progress events. Serially awaiting every old
            // snapshot can leave the Island showing obsolete controls.
            queued = state
            guard pending == nil else { return }
            pending = Task {
                while !Task.isCancelled, self.currentID == activity.id, let next = self.queued {
                    self.queued = nil
                    await activity.update(ActivityContent(state: next, staleDate: nil))
                }
                if self.currentID == activity.id { self.pending = nil }
            }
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
                end()
            }
        }
    }

    func end(only owner: ActivitySurface? = nil) {
        if let owner, surface != owner { return }
        pending?.cancel()
        pending = nil
        queued = nil
        latest = nil
        start = nil
        surface = nil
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
