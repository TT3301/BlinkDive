import ActivityKit
import BlinkDiveMobileCore
import SwiftUI
import WidgetKit

@available(iOS 17.0, *)
struct BlinkDiveLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BlinkDiveActivityAttributes.self) { context in
            lockScreenView(context: context)
                .widgetURL(destination(for: context.state))
                .activityBackgroundTint(Color(.systemBackground).opacity(0.92))
                .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: iconName(for: context.state.phase))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(tintColor(for: context.state.phase))
                        Text(context.state.headline == "BlinkDive Live" ? "BlinkDive" : context.state.headline)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let start = context.state.startedAt {
                        Text(start, style: .timer)
                            .monospacedDigit().font(.caption.weight(.semibold))
                            .foregroundStyle(.mint).multilineTextAlignment(.trailing)
                            .frame(width: 68)
                    } else {
                        Text(context.state.connectionLabel)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(context.state.detail)
                            .privacySensitive()
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(2)

                        if context.state.totalSteps > 0 {
                            ProgressView(
                                value: Double(context.state.stepIndex),
                                total: Double(max(context.state.totalSteps, 1))
                            )
                            .tint(tintColor(for: context.state.phase))
                        }

                        HStack(spacing: 10) {
                            Link(destination: destination(for: context.state)) {
                                Label(context.state.openLabel ?? "Open", systemImage: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                                .background(tintColor(for: context.state.phase).opacity(0.2), in: Capsule())
                            }

                            if context.state.voiceActive == true,
                               let token = context.state.turnToken, let label = context.state.interruptLabel {
                                Button(intent: InterruptLiveIntent(activityID: context.activityID, turn: token)) {
                                    Label(label, systemImage: context.state.phase == .listening ? "checkmark" : "mic.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.mint)
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .background(Color.mint.opacity(0.18), in: Capsule())
                                }
                            }
                            Button(intent: StopTaskIntent(activityID: context.activityID)) {
                                Label(context.state.stopLabel ?? "Stop", systemImage: stopIcon(context.state))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 44)
                                    .background(Color.red.opacity(0.16), in: Capsule())
                            }
                        }
                        .buttonStyle(.plain)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: context.state.voiceActive == true ? "bird.fill" : iconName(for: context.state.phase))
                    .foregroundStyle(tintColor(for: context.state.phase))
                    .accessibilityLabel(Text(context.state.headline))
            } compactTrailing: {
                if context.state.totalSteps > 0 {
                    Text("\(context.state.stepIndex)/\(context.state.totalSteps)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .contentTransition(.numericText())
                } else if context.state.voiceActive == true {
                    Image(systemName: context.state.phase == .speaking ? "speaker.wave.2.fill" :
                            context.state.phase == .thinking ? "ellipsis" : "waveform")
                        .foregroundStyle(tintColor(for: context.state.phase))
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Image(systemName: context.state.requiresApproval ? "checkmark.shield" : "ellipsis")
                        .accessibilityLabel(Text(context.state.headline))
                        .foregroundStyle(tintColor(for: context.state.phase))
                }
            } minimal: {
                Image(systemName: iconName(for: context.state.phase))
                    .foregroundStyle(tintColor(for: context.state.phase))
                    .accessibilityLabel(Text(context.state.headline))
            }
            .widgetURL(destination(for: context.state))
        }
    }

    @ViewBuilder
    private func lockScreenView(context: ActivityViewContext<BlinkDiveActivityAttributes>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: iconName(for: context.state.phase))
                    .foregroundStyle(tintColor(for: context.state.phase))
                Text(context.state.headline)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(context.state.connectionLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text(context.state.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .privacySensitive()
                Spacer()
                Button(intent: StopTaskIntent(activityID: context.activityID)) {
                    Label(context.state.stopLabel ?? "Stop", systemImage: stopIcon(context.state))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .tint(.red)
            }

            if context.state.totalSteps > 0 {
                HStack {
                    ProgressView(
                        value: Double(context.state.stepIndex),
                        total: Double(max(context.state.totalSteps, 1))
                    )
                    .tint(tintColor(for: context.state.phase))
                    Text("\(context.state.stepIndex)/\(context.state.totalSteps)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
    }

    private func destination(for state: BlinkDiveActivityAttributes.ContentState) -> URL {
        if let surface = state.surface { return surface.destination }
        return URL(string: state.phase == .waitingPC ? "blinkdive://desktop" : "blinkdive://task")!
    }

    private func stopIcon(_ state: BlinkDiveActivityAttributes.ContentState) -> String {
        state.phase == .waitingPC ? "xmark" : "stop.fill"
    }

    private func iconName(for phase: VoicePhase) -> String {
        switch phase {
        case .listening: return "waveform"
        case .thinking: return "sparkles"
        case .speaking: return "speaker.wave.2.fill"
        case .reviewing: return "checkmark.shield.fill"
        case .running: return "hand.tap.fill"
        case .waitingPC: return "desktopcomputer"
        case .idle: return "mic.fill"
        }
    }

    private func tintColor(for phase: VoicePhase) -> Color {
        switch phase {
        case .listening: return .mint
        case .thinking: return .cyan
        case .speaking: return .orange
        case .reviewing: return .blue
        case .running: return .green
        case .waitingPC: return .purple
        case .idle: return .blue
        }
    }
}
