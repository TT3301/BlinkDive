import SwiftUI

/// One continuous sea. Dragging changes the light, not the clock or wave phase.
struct Welcome: View {
    let finish: () -> Void
    @State private var page = 0
    @GestureState(resetTransaction: Transaction(animation: .smooth(duration: 0.65))) private var drag: CGFloat = 0
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 40
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private let pages: [(LocalizedStringKey, LocalizedStringKey, LocalizedStringKey)] = [
        ("BlinkDive Live", "Begin with\nyour voice.", "No PC required. BlinkDive Live uses on-device Apple AI speech recognition and Apple Intelligence right on iPhone."),
        ("Dual Mode", "Solo iPhone, or\ncontrol Windows.", "Switch modes anytime in Settings like switching accounts — view your live Windows desktop, tap directly, and speak commands."),
        ("InstaBox & Models", "Local AI or\ncloud GPU.", "Run privately on Apple Intelligence, or connect your InstaBox RTX 5090 (Qwen3-VL) and OpenAI-compatible models."),
        ("Pinned LAN", "Direct Wi-Fi.\nZero cloud relay.", "Pair 1 Windows PC at a time with SHA-256 TLS certificate pinning. Your API keys stay encrypted in iOS Keychain.")
    ]

    var body: some View {
        GeometryReader { proxy in
            let compact = typeSize.isAccessibilitySize || proxy.size.height < 560
            let progress = CGFloat(page) - (reduceMotion ? 0 : drag / max(1, proxy.size.width))
            let last = page == pages.count - 1
            let ink = last ? Color.white : Color(red: 0.035, green: 0.079, blue: 0.13)
            VStack(alignment: .leading, spacing: compact ? 10 : 18) {
                HStack {
                    Text(pages[page].0)
                        .textCase(.uppercase)
                        .font(.caption.weight(.semibold)).tracking(2.1)
                        .opacity(0.8).id(page)
                        .transition(.opacity)
                    Spacer()
                    Button(action: finish) {
                        Text("Skip").font(.subheadline.weight(.medium))
                            .padding(.horizontal, 17).frame(minHeight: 36)
                            .background(.white.opacity(0.30), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.35)))
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("intro.skip")
                    .disabled(last).accessibilityHidden(last).opacity(last ? 0 : 1)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(pages[page].1)
                            .font(.system(size: titleSize, weight: .bold))
                            .tracking(-1.35).lineSpacing(-1)
                            .accessibilityAddTraits(.isHeader)
                        Text(pages[page].2)
                            .font(.body).lineSpacing(3)
                            .frame(maxWidth: 330, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 18)
                    .offset(x: reduceMotion ? 0 : drag * 0.4)
                    .opacity(reduceMotion ? 1 : max(0.45, 1 - abs(drag) / max(1, proxy.size.width)))
                    .id(page)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 14)))
                }
                .scrollBounceBehavior(.basedOnSize)
                HStack {
                    HStack(spacing: 6) {
                        ForEach(pages.indices, id: \.self) { index in
                            Capsule().fill(.white.opacity(page == index ? 0.96 : 0.48))
                                .frame(width: page == index ? 26 : 7, height: 7)
                        }
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement()
                    .accessibilityLabel("Page \(page + 1) of \(pages.count)")
                    .accessibilityAdjustableAction { direction in
                        move(direction == .increment ? 1 : -1)
                    }
                    Spacer()
                    Button {
                        if last { finish() } else { move(1) }
                    } label: {
                        Text(last ? "Let’s go" : "Next")
                            .font(.body.weight(.semibold))
                            .padding(.horizontal, 27)
                            .frame(minHeight: 50)
                            .foregroundStyle(Color(red: 0.035, green: 0.079, blue: 0.13))
                            .background(.white.opacity(0.84), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.52)))
                    }
                    .accessibilityIdentifier("intro.next.\(page)")
                }
            }
            .foregroundStyle(ink).buttonStyle(.plain)
            .padding(.horizontal, 26).padding(.vertical, 16)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background {
                Shore(phase: max(0, min(3, progress)), paused: reduceMotion)
                    .animation(reduceMotion ? nil : .smooth(duration: 1.15), value: page)
                    .overlay {
                        if compact { (last ? Color.black : Color.white).opacity(0.74) }
                    }
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.46)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 136)
                    }
                    .ignoresSafeArea()
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .updating($drag) { value, offset, _ in
                        let x = value.translation.width
                        if abs(x) > abs(value.translation.height) {
                            let edge = (page == 0 && x > 0) || (last && x < 0)
                            offset = max(-proxy.size.width, min(proxy.size.width, x)) * (edge ? 0.12 : 1)
                        }
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        guard abs(dx) > abs(value.translation.height) else { return }
                        if abs(dx) > 45 || abs(value.predictedEndTranslation.width) > 100 { move(dx < 0 ? 1 : -1) }
                    }
            )
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.45), trigger: page) { _, _ in !reduceMotion }
        }
        .preferredColorScheme(page == 3 ? .dark : .light)
    }

    private func move(_ step: Int) {
        guard pages.indices.contains(page + step) else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.48)) { page += step }
    }
}

struct Shore: View, Animatable {
    var phase: CGFloat
    let paused: Bool
    var level: CGFloat = 0
    @Environment(\.scenePhase) private var scene
    @State private var start = Date()
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    var body: some View {
        let still = paused || scene != .active || lowPower
        GeometryReader { proxy in
            // The ocean is intentionally soft. Shade a small backing surface and
            // upscale it instead of evaluating the procedural waves at native
            // retina resolution; motion stays fluid while avoiding a full-screen
            // GPU cost in the conversation surface.
            let scale: CGFloat = 0.32
            let shaded = CGSize(width: max(1, proxy.size.width * scale),
                                height: max(1, proxy.size.height * scale))
            TimelineView(.animation(minimumInterval: 1.0 / 15, paused: still)) { clock in
                let time = still ? 0 : max(0, clock.date.timeIntervalSince(start))
                Rectangle()
                    .fill(.white)
                    .frame(width: shaded.width, height: shaded.height)
                    .colorEffect(ShaderLibrary.blinkOcean(
                        .float2(shaded), .float(time), .float(phase), .float(still ? 0 : level)
                    ))
                    .scaleEffect(1 / scale, anchor: .topLeading)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .clipped()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}

struct TalkOcean: View {
    @ObservedObject var speech: SpeechController
    let listening: Bool
    let paused: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Shore(phase: scheme == .dark ? 3 : (listening ? 0 : 1), paused: paused,
              level: listening ? speech.normalizedAudioLevel : 0)
            .animation(.smooth(duration: 1.1), value: listening)
            .animation(.smooth(duration: 0.16), value: speech.normalizedAudioLevel)
    }
}
