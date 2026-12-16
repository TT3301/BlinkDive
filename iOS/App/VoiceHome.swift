import SwiftUI

struct VoiceHome: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var speech: SpeechController
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 42

    private var listening: Bool { app.voiceEngine.phase == .listening }
    private var title: LocalizedStringKey {
        if !listening { return "What’s first?" }
        return speech.preparation == nil ? "Listening…" : "One moment…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                Text(app.blinkLive ? "BlinkDive Live" : "BlinkDive")
                if app.connectionMode == .onDevice && app.onDeviceAvailable {
                    Text("·")
                    Text("Apple Intelligence")
                }
            }
            .font(.caption.weight(.semibold)).tracking(0.5)
            Text(title)
                .font(.system(size: size, weight: .bold))
                .tracking(-1.35)
                .accessibilityAddTraits(.isHeader)
                .contentTransition(.opacity)
            if listening {
                if let preparation = speech.preparation {
                    Text(LocalizedStringKey(preparation))
                } else {
                    Text(app.voiceEngine.liveTranscript.isEmpty
                         ? app.localized("You can swipe up to go Home.")
                         : app.voiceEngine.liveTranscript)
                        .font(.title3)
                    VoiceRipples(level: speech.normalizedAudioLevel)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 54)
                }
            } else {
                Button {
                    app.startFromHome()
                } label: {
                    Label("Start a task", systemImage: "waveform")
                        .font(.headline)
                        .padding(.horizontal, 24)
                        .frame(minHeight: 54)
                        .background(Color(.label), in: Capsule())
                        .foregroundStyle(Color(.systemBackground))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("live.start")
                Button { app.showTaskSetup = true } label: {
                    Label("Voice and device setup", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.plain)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: listening)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.top, 24)
    }
}

struct VoiceRipples: View {
    let level: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene

    var body: some View {
        ZStack {
            ForEach(1...3, id: \.self) { index in
                Circle()
                    .stroke(.white.opacity(0.8 / Double(index)), lineWidth: 1.25)
                    .scaleEffect(CGFloat(index) * 0.36 + (reduceMotion ? 0 : level * 0.55))
                    .animation(reduceMotion || scene != .active ? nil :
                        .smooth(duration: 0.12 + Double(index) * 0.06), value: level)
            }
            Image("Bird")
                .renderingMode(.template)
                .resizable().scaledToFit()
                .frame(width: 42, height: 42)
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .background(.black.opacity(0.77), in: Circle())
        }
        .frame(width: 172, height: 172)
        .accessibilityHidden(true)
    }
}
