import ActivityKit
import BlinkDiveMobileCore
import Foundation

@MainActor
final class LiveActivityManager: ObservableObject {
    @Published private(set) var isActive: Bool = false
    private var nextTranscriptUpdate = ContinuousClock.now
    private var currentActivity: Activity<BlinkDiveActivityAttributes>?

    func update(
        phase: VoicePhase,
        headline: String,
        detail: String,
        connectionLabel: String,
        stepIndex: Int = 0,
        totalSteps: Int = 0,
        requiresApproval: Bool = false
    ) {
        if phase == .listening, currentActivity != nil {
            guard ContinuousClock.now >= nextTranscriptUpdate else { return }
            nextTranscriptUpdate = .now + .milliseconds(300)
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            isActive = false
            return
        }

        let state = BlinkDiveActivityAttributes.ContentState(
            phase: phase,
            headline: headline,
            detail: detail,
            connectionLabel: connectionLabel,
            stepIndex: stepIndex,
            totalSteps: totalSteps,
            requiresApproval: requiresApproval
        )

        if let activity = currentActivity {
            Task {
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
                isActive = false
            }
        }
    }

    func end() {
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
