import BlinkDiveMobileCore
import SwiftUI

// MARK: - iOS 26/27 Liquid Glass Primitives

struct LiquidGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                content
                    .glassEffect(
                        interactive ? .regular.tint(tint).interactive() : .regular.tint(tint),
                        in: shape
                    )
            } else {
                content
                    .glassEffect(
                        interactive ? .regular.interactive() : .regular,
                        in: shape
                    )
            }
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint {
                            shape.fill(tint.opacity(scheme == .dark ? 0.18 : 0.14))
                        } else {
                            shape.fill(
                                LinearGradient(
                                    colors: scheme == .dark
                                        ? [Color.white.opacity(0.10), Color.white.opacity(0.02)]
                                        : [Color.white.opacity(0.58), Color.white.opacity(0.22)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        }
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: scheme == .dark
                                ? [Color.white.opacity(0.32), Color.white.opacity(0.06)]
                                : [Color.white.opacity(0.85), Color.white.opacity(0.22)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
                }
                .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.10), radius: 14, y: 6)
        }
    }
}

extension View {
    func blinkGlass<S: InsettableShape>(_ shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(LiquidGlassSurface(shape: shape, interactive: interactive, tint: tint))
    }
}

// MARK: - Account-Style Dual-Mode Switcher Pill

struct ModeAccountPill: View {
    @EnvironmentObject private var app: AppState
    var compact: Bool = false

    var body: some View {
        Menu {
            Section("Workspace Mode") {
                ForEach(BlinkDiveAppMode.allCases, id: \.self) { mode in
                    Button {
                        withAnimation(.smooth(duration: 0.28)) {
                            app.switchAppMode(mode)
                        }
                    } label: {
                        if app.appMode == mode {
                            Label("\(mode.title) (Active)", systemImage: "checkmark")
                        } else {
                            Label(mode.title, systemImage: mode.iconName)
                        }
                    }
                }
            }
            Divider()
            if app.appMode == .remoteComputer {
                Button {
                    app.showQRScanner = true
                } label: {
                    Label(app.isPaired ? "Switch Windows PC…" : "Pair Windows PC…", systemImage: "qrcode.viewfinder")
                }
            }
            Button {
                app.showSettings = true
            } label: {
                Label("Mode & AI Settings…", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                Image(systemName: app.appMode.iconName)
                    .font(.caption.weight(.semibold))
                if !compact {
                    Text(app.appMode.shortBadge)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .frame(height: 34)
            .blinkGlass(Capsule(), interactive: true)
        }
        .accessibilityLabel("Switch mode, currently \(app.appMode.title)")
    }

    private var statusDotColor: Color {
        switch app.appMode {
        case .standalonePhone:
            return app.connectionMode == .directAPI ? .cyan : Color(red: 0.24, green: 0.81, blue: 0.56)
        case .remoteComputer:
            return app.isPaired ? Color(red: 0.24, green: 0.81, blue: 0.56) : .orange
        }
    }
}

// MARK: - Obsidian Live Voice HUD Capsule (Unified Across Windows, macOS & iOS)

struct ObsidianVoiceCapsule: View {
    let statusText: String
    let audioLevel: CGFloat
    let isListening: Bool
    let onStop: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 11) {
            if isListening {
                HStack(spacing: 3) {
                    ForEach(0..<4, id: \.self) { idx in
                        let weight: CGFloat = idx == 1 || idx == 2 ? 1.0 : 0.72
                        let h = reduceMotion ? 8 : max(4, min(16, 4 + audioLevel * 14 * weight + CGFloat((idx % 2) * 2)))
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 3, height: h)
                            .animation(.smooth(duration: 0.1), value: audioLevel)
                    }
                }
                .frame(width: 22, height: 16)
            } else {
                Circle()
                    .fill(Color(red: 0.24, green: 0.81, blue: 0.56))
                    .frame(width: 8, height: 8)
            }

            Text(statusText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.14), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop")
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Color(red: 0.03, green: 0.035, blue: 0.05).opacity(0.94), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
    }
}

// MARK: - BlinkDiveBloom Luminous Liquid Glass Orb

struct BlinkDiveBloom: View {
    let level: CGFloat
    let listening: Bool
    let activeTint: Color
    let onTap: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @State private var breathe = false

    var body: some View {
        Button(action: onTap) {
            ZStack {
                // Soft luminous radial halo
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                activeTint.opacity(listening ? 0.45 : 0.24),
                                Color.cyan.opacity(listening ? 0.20 : 0.09),
                                .clear
                            ],
                            center: .center,
                            startRadius: 24,
                            endRadius: 112
                        )
                    )
                    .frame(width: 220, height: 220)
                    .scaleEffect(reduceMotion ? 1 : (listening ? 1.0 + level * 0.18 : (breathe ? 1.05 : 0.96)))

                // Audio-reactive Liquid Glass concentric rings
                ForEach(1...3, id: \.self) { index in
                    let baseScale = 0.56 + CGFloat(index) * 0.15
                    let audioBoost = listening && !reduceMotion ? level * CGFloat(index) * 0.11 : 0
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(scheme == .dark ? 0.42 / Double(index) : 0.72 / Double(index)),
                                    activeTint.opacity(listening ? 0.55 / Double(index) : 0.24 / Double(index))
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: index == 1 ? 1.4 : 1.0
                        )
                        .frame(width: 196, height: 196)
                        .scaleEffect(baseScale + audioBoost)
                        .animation(
                            reduceMotion || scene != .active ? nil : .smooth(duration: 0.14 + Double(index) * 0.05),
                            value: level
                        )
                }

                // Core Liquid Glass orb with specular Fresnel sheen
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: scheme == .dark
                                    ? [Color(red: 0.10, green: 0.13, blue: 0.19), Color(red: 0.03, green: 0.04, blue: 0.06)]
                                    : [Color.white.opacity(0.95), Color(red: 0.87, green: 0.93, blue: 1.0)],
                                center: .topLeading,
                                startRadius: 8,
                                endRadius: 68
                            )
                        )
                        .frame(width: 108, height: 108)
                        .blinkGlass(Circle(), interactive: true, tint: listening ? activeTint : nil)
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(scheme == .dark ? 0.52 : 0.95),
                                            activeTint.opacity(listening ? 0.65 : 0.22),
                                            Color.white.opacity(0.08)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1.4
                                )
                        }
                        .shadow(
                            color: activeTint.opacity(listening ? 0.48 : 0.20),
                            radius: listening ? 24 : 14,
                            y: 8
                        )

                    Image("Bird")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .foregroundStyle(scheme == .dark ? Color.white : Color(red: 0.06, green: 0.11, blue: 0.18))
                        .scaleEffect(reduceMotion ? 1 : (listening ? 1.0 + level * 0.12 : 1.0))
                }
            }
            .frame(width: 212, height: 212)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(listening ? "BlinkDive Live is listening" : "Start BlinkDive Live")
        .accessibilityIdentifier("live.orb")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
    }
}

// MARK: - Standalone iPhone Home (Liquid Glass, Zero PC Required)

struct VoiceHome: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var speech: SpeechController
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 38

    private var listening: Bool { app.voiceEngine.phase == .listening }

    private var title: LocalizedStringKey {
        if !listening { return "Ready to dive?" }
        return speech.preparation == nil ? "Listening…" : "One moment…"
    }

    private var activeTint: Color {
        switch app.iconColorIndex {
        case 1: return Color(red: 0.78, green: 0.84, blue: 0.94)
        case 2: return Color(red: 0.86, green: 0.15, blue: 0.15)
        case 3: return Color(red: 0.08, green: 0.50, blue: 0.24)
        case 4: return Color(red: 0.01, green: 0.52, blue: 0.78)
        case 5: return Color(red: 0.85, green: 0.47, blue: 0.02)
        default:
            switch app.connectionMode {
            case .onDevice: return Color(red: 0.24, green: 0.81, blue: 0.56)
            case .directAPI: return Color(red: 0.25, green: 0.72, blue: 0.98)
            case .pairedPC: return Color(red: 0.58, green: 0.44, blue: 1.0)
            }
        }
    }

    private var engineBadgeText: String {
        switch app.connectionMode {
        case .onDevice:
            return app.onDeviceAvailable ? "Apple Intelligence · On-Device" : "On-Device Apple Speech"
        case .directAPI:
            let model = app.directConfig.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if model.isEmpty { return "InstaBox / Custom API" }
            let shortName = model.split(separator: "/").last.map(String.init) ?? model
            return "Cloud GPU · \(shortName)"
        case .pairedPC:
            return app.isPaired ? "Windows PC · \(app.pairedPayload?.host ?? "")" : "Windows PC"
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            // Engine status glass capsule
            HStack(spacing: 7) {
                Circle()
                    .fill(activeTint)
                    .frame(width: 7, height: 7)
                Text(app.blinkLive ? "BlinkDive Live" : "BlinkDive")
                    .fontWeight(.semibold)
                Text("·")
                    .foregroundStyle(.secondary)
                Text(engineBadgeText)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .blinkGlass(Capsule())

            // Centered luminous BlinkDiveBloom orb + optional Christmas DIY topper
            ZStack(alignment: .top) {
                BlinkDiveBloom(
                    level: speech.normalizedAudioLevel,
                    listening: listening,
                    activeTint: activeTint
                ) {
                    app.startFromHome()
                }
                if app.orbTopperIndex > 0 {
                    IOSHolidayTopper(style: app.orbTopperIndex)
                        .offset(y: 18)
                        .allowsHitTesting(false)
                }
            }
            .padding(.vertical, 4)

            // Editorial tracked headline
            Text(title)
                .font(.system(size: size, weight: .bold))
                .tracking(-1.1)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .contentTransition(.opacity)

            if listening {
                if let preparation = speech.preparation {
                    Text(LocalizedStringKey(preparation))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(
                        app.voiceEngine.liveTranscript.isEmpty
                            ? app.localized("Speak naturally — powered by on-device Apple Speech.")
                            : app.voiceEngine.liveTranscript
                    )
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 320)
                    .background(Color(red: 0.04, green: 0.045, blue: 0.06).opacity(0.92), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.9)
                    )
                }
            } else {
                Text("No computer needed. Ask anything with Apple AI, or connect InstaBox GPU in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)

                HStack(spacing: 12) {
                    Button {
                        app.startFromHome()
                    } label: {
                        Label("Start Live", systemImage: "waveform")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 22)
                            .frame(height: 48)
                            .background(Color(.label), in: Capsule())
                            .foregroundStyle(Color(.systemBackground))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("live.start")

                    Button {
                        app.showSettings = true
                    } label: {
                        Label("Models & Mode", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18)
                            .frame(height: 48)
                            .foregroundStyle(.primary)
                            .blinkGlass(Capsule(), interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)

                Button {
                    app.showTaskSetup = true
                } label: {
                    Label("Voice & Apple AI setup", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: listening)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.top, 12)
    }
}

struct VoiceRipples: View {
    let level: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene

    var body: some View {
        BlinkDiveBloom(
            level: level,
            listening: true,
            activeTint: Color(red: 0.24, green: 0.81, blue: 0.56),
            onTap: {}
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Crisp vector holiday topper perched above BlinkDiveBloom (unified with macOS & Windows).
struct IOSHolidayTopper: View {
    let style: Int

    var body: some View {
        switch style {
        case 1:
            Canvas { ctx, size in
                let w = size.width, h = size.height, cx = w * 0.5
                ctx.fill(Path(ellipseIn: CGRect(x: cx - w * 0.28, y: h * 0.50, width: w * 0.56, height: h * 0.48)), with: .color(.white))
                ctx.fill(Path(ellipseIn: CGRect(x: cx - w * 0.21, y: h * 0.22, width: w * 0.42, height: h * 0.36)), with: .color(.white))
                ctx.fill(Path(roundedRect: CGRect(x: cx - w * 0.20, y: h * 0.51, width: w * 0.40, height: h * 0.11), cornerRadius: 3), with: .color(Color(red: 0.86, green: 0.15, blue: 0.15)))
                ctx.fill(Path(ellipseIn: CGRect(x: cx - w * 0.09, y: h * 0.34, width: 3.2, height: 3.2)), with: .color(.black))
                ctx.fill(Path(ellipseIn: CGRect(x: cx + w * 0.03, y: h * 0.34, width: 3.2, height: 3.2)), with: .color(.black))
                var nose = Path()
                nose.move(to: CGPoint(x: cx, y: h * 0.38))
                nose.addLine(to: CGPoint(x: cx + w * 0.16, y: h * 0.415))
                nose.addLine(to: CGPoint(x: cx, y: h * 0.44))
                nose.closeSubpath()
                ctx.fill(nose, with: .color(.orange))
                ctx.fill(Path(roundedRect: CGRect(x: cx - w * 0.15, y: h * 0.04, width: w * 0.30, height: h * 0.18), cornerRadius: 3), with: .color(Color(red: 0.10, green: 0.10, blue: 0.12)))
                ctx.fill(Path(roundedRect: CGRect(x: cx - w * 0.23, y: h * 0.20, width: w * 0.46, height: h * 0.06), cornerRadius: 2), with: .color(Color(red: 0.10, green: 0.10, blue: 0.12)))
            }
            .frame(width: 44, height: 42)
            .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
        case 2:
            Canvas { ctx, size in
                let w = size.width, h = size.height
                var hat = Path()
                hat.move(to: CGPoint(x: w * 0.12, y: h * 0.78))
                hat.addQuadCurve(to: CGPoint(x: w * 0.62, y: h * 0.08), control: CGPoint(x: w * 0.24, y: h * 0.12))
                hat.addQuadCurve(to: CGPoint(x: w * 0.88, y: h * 0.42), control: CGPoint(x: w * 0.80, y: h * 0.10))
                hat.addQuadCurve(to: CGPoint(x: w * 0.72, y: h * 0.78), control: CGPoint(x: w * 0.74, y: h * 0.56))
                hat.closeSubpath()
                ctx.fill(hat, with: .color(Color(red: 0.86, green: 0.15, blue: 0.15)))
                ctx.fill(Path(roundedRect: CGRect(x: w * 0.06, y: h * 0.70, width: w * 0.74, height: h * 0.24), cornerRadius: h * 0.12), with: .color(.white))
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.77, y: h * 0.34, width: w * 0.20, height: w * 0.20)), with: .color(.white))
            }
            .frame(width: 42, height: 34)
            .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
        case 3:
            Canvas { ctx, size in
                let w = size.width, h = size.height, cx = w * 0.5
                ctx.fill(Path(roundedRect: CGRect(x: cx - w * 0.09, y: h * 0.82, width: w * 0.18, height: h * 0.18), cornerRadius: 2), with: .color(.brown))
                for (topY, botY, halfW) in [(0.46, 0.86, 0.42), (0.28, 0.66, 0.34), (0.14, 0.46, 0.24)] {
                    var tri = Path()
                    tri.move(to: CGPoint(x: cx, y: h * topY))
                    tri.addLine(to: CGPoint(x: cx + w * halfW, y: h * botY))
                    tri.addLine(to: CGPoint(x: cx - w * halfW, y: h * botY))
                    tri.closeSubpath()
                    ctx.fill(tri, with: .color(Color(red: 0.09, green: 0.54, blue: 0.27)))
                }
                ctx.fill(Path(ellipseIn: CGRect(x: cx - 4, y: h * 0.05, width: 8, height: 8)), with: .color(.yellow))
            }
            .frame(width: 40, height: 42)
            .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
        default:
            EmptyView()
        }
    }
}

struct IOSSnowOverlay: View {
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if enabled {
            TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
                let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    for i in 0..<26 {
                        let seed = Double(i * 73 + 11)
                        let xf = (seed * 0.6180339887).truncatingRemainder(dividingBy: 1.0)
                        let speed = 22.0 + Double((i * 17) % 24)
                        let sz = 2.2 + Double(i % 3) * 1.1
                        let y = (t * speed + Double(i) * 37).truncatingRemainder(dividingBy: max(1, size.height))
                        let x = xf * size.width + sin(t * 0.9 + Double(i)) * 10
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: sz, height: sz)), with: .color(.white.opacity(0.45)))
                    }
                }
            }
            .allowsHitTesting(false)
            .ignoresSafeArea()
        }
    }
}
