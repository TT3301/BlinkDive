import AppKit
import DiveCore
import SwiftUI

final class CommandLayout: ObservableObject {
    @Published var focusRequest = 0
}

extension Notification.Name {
    static let blinkDiveAppearanceChanged = Notification.Name("BlinkDiveAppearanceChanged")
}

private enum BarTheme {
    static let liveEmerald = Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255) // #3ECF8E surgical live indicator only

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 5 / 255, green: 5 / 255, blue: 7 / 255).opacity(0.95)
            : Color.white.opacity(0.97)
    }

    static func border(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11)
    }

    static func divider(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
    }

    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255)
    }

    static func muted(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 163 / 255, green: 163 / 255, blue: 163 / 255)
            : Color(red: 92 / 255, green: 92 / 255, blue: 92 / 255)
    }

    static func primaryBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255)
    }

    static func primaryFg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255) : .white
    }

    static func secondaryBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 36 / 255, green: 36 / 255, blue: 36 / 255)
            : Color(red: 244 / 255, green: 244 / 255, blue: 245 / 255)
    }

    static func secondaryBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11)
    }

    static func iconBg(_ theme: IconColorTheme) -> Color {
        let (r, g, b) = theme.rgb
        return Color(red: r, green: g, blue: b)
    }
}

/// BlinkDive's own diving bird glyph loaded from the bundled high-res transparent PNG,
/// tinted smoothly to match light or dark Icon Color swatches.
struct BlinkDiveBirdGlyph: View {
    let size: CGFloat
    var darkGlyph: Bool = false

    private static let image: NSImage? = {
        if let url = Bundle.main.url(forResource: "BirdMark", withExtension: "png"),
           let loaded = NSImage(contentsOf: url) {
            return loaded
        }
        return NSImage(named: "BlinkDiveTemplate")
    }()

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(darkGlyph ? Color(red: 14 / 255, green: 14 / 255, blue: 18 / 255) : Color.white)
                .frame(width: size, height: size)
        }
    }
}

/// Crisp handcrafted vector & custom-drawn Christmas DIY toppers perched cleanly above the input box / Voice HUD.
struct BarTopperView: View {
    let style: BarTopperStyle
    let customImage: NSImage?
    var scale: CGFloat = 1.0

    var body: some View {
        switch style {
        case .none:
            EmptyView()
        case .snowman:
            snowmanVector
                .frame(width: 44 * scale, height: 42 * scale)
                .accessibilityHidden(true)
        case .santaHat:
            santaHatVector
                .frame(width: 42 * scale, height: 34 * scale)
                .accessibilityHidden(true)
        case .pineTree:
            pineTreeVector
                .frame(width: 40 * scale, height: 42 * scale)
                .accessibilityHidden(true)
        case .customDrawing:
            if let customImage {
                Image(nsImage: customImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 112 * scale, maxHeight: 46 * scale)
                    .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
                    .accessibilityHidden(true)
            } else {
                snowmanVector
                    .frame(width: 40 * scale, height: 38 * scale)
                    .opacity(0.65)
                    .accessibilityHidden(true)
            }
        }
    }

    private var snowmanVector: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let cx = w * 0.5

            // Lower snowball resting on bar edge
            let bodyRect = CGRect(x: cx - w * 0.30, y: h * 0.50, width: w * 0.60, height: h * 0.50)
            ctx.fill(Path(ellipseIn: bodyRect), with: .color(.white))
            ctx.stroke(Path(ellipseIn: bodyRect), with: .color(Color.black.opacity(0.14)), lineWidth: 1)

            // Charcoal buttons
            for dy in [0.68, 0.80] {
                let btn = CGRect(x: cx - 1.8, y: h * dy, width: 3.6, height: 3.6)
                ctx.fill(Path(ellipseIn: btn), with: .color(Color(red: 28 / 255, green: 30 / 255, blue: 36 / 255)))
            }

            // Head snowball
            let headRect = CGRect(x: cx - w * 0.22, y: h * 0.22, width: w * 0.44, height: h * 0.38)
            ctx.fill(Path(ellipseIn: headRect), with: .color(.white))
            ctx.stroke(Path(ellipseIn: headRect), with: .color(Color.black.opacity(0.14)), lineWidth: 1)

            // Crimson scarf wrap + tail
            let scarf = Path(roundedRect: CGRect(x: cx - w * 0.21, y: h * 0.51, width: w * 0.42, height: h * 0.11), cornerRadius: 3)
            ctx.fill(scarf, with: .color(Color(red: 220 / 255, green: 38 / 255, blue: 38 / 255)))
            let tail = Path(roundedRect: CGRect(x: cx + w * 0.08, y: h * 0.56, width: w * 0.11, height: h * 0.22), cornerRadius: 2.5)
            ctx.fill(tail, with: .color(Color(red: 185 / 255, green: 28 / 255, blue: 28 / 255)))

            // Eyes
            ctx.fill(Path(ellipseIn: CGRect(x: cx - w * 0.09, y: h * 0.34, width: 3.2, height: 3.2)), with: .color(.black))
            ctx.fill(Path(ellipseIn: CGRect(x: cx + w * 0.03, y: h * 0.34, width: 3.2, height: 3.2)), with: .color(.black))

            // Rosy cheeks
            ctx.fill(Path(ellipseIn: CGRect(x: cx - w * 0.15, y: h * 0.40, width: 4.2, height: 2.8)), with: .color(Color.pink.opacity(0.42)))
            ctx.fill(Path(ellipseIn: CGRect(x: cx + w * 0.07, y: h * 0.40, width: 4.2, height: 2.8)), with: .color(Color.pink.opacity(0.42)))

            // Carrot nose
            var nose = Path()
            nose.move(to: CGPoint(x: cx, y: h * 0.38))
            nose.addLine(to: CGPoint(x: cx + w * 0.16, y: h * 0.415))
            nose.addLine(to: CGPoint(x: cx, y: h * 0.44))
            nose.closeSubpath()
            ctx.fill(nose, with: .color(Color.orange))

            // Top hat brim + crown + red ribbon
            let brim = Path(roundedRect: CGRect(x: cx - w * 0.24, y: h * 0.20, width: w * 0.48, height: h * 0.065), cornerRadius: 2)
            let crown = Path(roundedRect: CGRect(x: cx - w * 0.16, y: h * 0.03, width: w * 0.32, height: h * 0.19), cornerRadius: 3)
            let band = Path(roundedRect: CGRect(x: cx - w * 0.16, y: h * 0.16, width: w * 0.32, height: h * 0.045), cornerRadius: 1)
            ctx.fill(crown, with: .color(Color(red: 24 / 255, green: 24 / 255, blue: 28 / 255)))
            ctx.fill(band, with: .color(Color(red: 220 / 255, green: 38 / 255, blue: 38 / 255)))
            ctx.fill(brim, with: .color(Color(red: 24 / 255, green: 24 / 255, blue: 28 / 255)))
        }
        .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
    }

    private var santaHatVector: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            // Red curved hat cone
            var hat = Path()
            hat.move(to: CGPoint(x: w * 0.12, y: h * 0.78))
            hat.addQuadCurve(to: CGPoint(x: w * 0.62, y: h * 0.08), control: CGPoint(x: w * 0.24, y: h * 0.12))
            hat.addQuadCurve(to: CGPoint(x: w * 0.88, y: h * 0.42), control: CGPoint(x: w * 0.80, y: h * 0.10))
            hat.addQuadCurve(to: CGPoint(x: w * 0.72, y: h * 0.78), control: CGPoint(x: w * 0.74, y: h * 0.56))
            hat.closeSubpath()
            ctx.fill(hat, with: .color(Color(red: 220 / 255, green: 38 / 255, blue: 38 / 255)))

            // Fluffy white brim
            let brim = Path(roundedRect: CGRect(x: w * 0.06, y: h * 0.70, width: w * 0.74, height: h * 0.24), cornerRadius: h * 0.12)
            ctx.fill(brim, with: .color(.white))
            ctx.stroke(brim, with: .color(Color.black.opacity(0.12)), lineWidth: 1)

            // Fluffy pom-pom
            let pom = CGRect(x: w * 0.77, y: h * 0.34, width: w * 0.20, height: w * 0.20)
            ctx.fill(Path(ellipseIn: pom), with: .color(.white))
            ctx.stroke(Path(ellipseIn: pom), with: .color(Color.black.opacity(0.12)), lineWidth: 0.9)
        }
        .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
    }

    private var pineTreeVector: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let cx = w * 0.5

            // Trunk
            ctx.fill(
                Path(roundedRect: CGRect(x: cx - w * 0.09, y: h * 0.82, width: w * 0.18, height: h * 0.18), cornerRadius: 2),
                with: .color(Color(red: 120 / 255, green: 72 / 255, blue: 40 / 255))
            )

            // 3 evergreen tiers
            let tiers: [(CGFloat, CGFloat, CGFloat)] = [
                (0.46, 0.86, 0.42),
                (0.28, 0.66, 0.34),
                (0.14, 0.46, 0.24)
            ]
            for (topY, botY, halfW) in tiers {
                var tri = Path()
                tri.move(to: CGPoint(x: cx, y: h * topY))
                tri.addLine(to: CGPoint(x: cx + w * halfW, y: h * botY))
                tri.addLine(to: CGPoint(x: cx - w * halfW, y: h * botY))
                tri.closeSubpath()
                ctx.fill(tri, with: .color(Color(red: 22 / 255, green: 138 / 255, blue: 68 / 255)))
            }

            // Ornaments
            let ornaments: [(CGFloat, CGFloat, Color)] = [
                (0.42, 0.56, Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255)),
                (0.60, 0.72, Color(red: 250 / 255, green: 204 / 255, blue: 21 / 255)),
                (0.36, 0.76, Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255))
            ]
            for (ox, oy, col) in ornaments {
                ctx.fill(Path(ellipseIn: CGRect(x: w * ox, y: h * oy, width: 4.5, height: 4.5)), with: .color(col))
            }

            // Golden topper star
            ctx.fill(
                Path(ellipseIn: CGRect(x: cx - 4.2, y: h * 0.05, width: 8.4, height: 8.4)),
                with: .color(Color(red: 250 / 255, green: 204 / 255, blue: 21 / 255))
            )
        }
        .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
    }
}

private struct AudioLevelBars: View {
    let color: Color
    let active: Bool
    let reduceMotion: Bool
    private let delays: [Double] = [0.0, 0.12, 0.24, 0.08]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active || reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.8) {
                ForEach(0..<delays.count, id: \.self) { i in
                    let wave = active && !reduceMotion
                        ? (0.5 + 0.5 * sin((t + delays[i]) * (2 * .pi / 0.90)))
                        : 0.25
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(color)
                        .frame(width: 2.6, height: 5.0 + 11.0 * wave)
                }
            }
            .frame(height: 16)
        }
        .accessibilityHidden(true)
    }
}

/// Pure-black obsidian Voice HUD matching Windows LiveStatus.xaml / DesktopHud.cs pixel-for-pixel:
/// 1) 42×42 breathing bird medallion (tinted to selected Icon Color + optional Christmas DIY topper!)
/// 2) 38pt capsule pill (4 white bars + "Listening…" OR pulsing #3ECF8E dot + Claude-Code verbs + 24×24 stop button)
/// 3) 18pt-radius obsidian subtitle / reply card with rapid-erase + streaming typewriter transitions.
@MainActor
private struct WindowsMatchedVoiceHud: View {
    @ObservedObject var session: Session
    let reduceMotion: Bool
    let iconColor: IconColorTheme
    let barTopper: BarTopperStyle
    let customSticker: NSImage?
    let appLanguage: AppUILanguage

    private static let actingVerbsEn = [
        "Cooking…", "Thinking…", "Brewing…", "Crafting…", "Mapping…",
        "Inspecting…", "Navigating…", "Dialing in…", "Wiring…", "Polishing…"
    ]
    private static let actingVerbsHant = ["思考中…", "查看中…", "處理中…", "定位中…", "執行中…", "整理中…"]
    private static let actingVerbsHans = ["思考中…", "查看中…", "处理中…", "定位中…", "执行中…", "整理中…"]
    private var activeVerbs: [String] {
        switch appLanguage.resolved {
        case .zhHant: return Self.actingVerbsHant
        case .zhHans: return Self.actingVerbsHans
        default: return Self.actingVerbsEn
        }
    }
    private static let glassBg = Color(red: 5 / 255, green: 5 / 255, blue: 7 / 255).opacity(0.95)
    private static let glassBorder = Color.white.opacity(0.14)
    private static let ink = Color(red: 245 / 255, green: 245 / 255, blue: 247 / 255)
    private static let subtlePill = Color(red: 20 / 255, green: 20 / 255, blue: 24 / 255)
    private static let stopStroke = Color(red: 52 / 255, green: 52 / 255, blue: 61 / 255)

    @State private var verbIndex = 0
    @State private var verbOpacity: Double = 1.0
    @State private var breathe = false
    @State private var pulseDot = false
    @State private var displayedSubtitle = ""
    @State private var targetSubtitle = ""
    @State private var erasingOld = false
    @State private var pendingSubtitle: String?

    private var isActing: Bool {
        !session.listening && (session.busy || session.tracking || session.speaking)
    }

    private var listeningLabel: String {
        switch appLanguage.resolved {
        case .zhHant: return "正在聆聽…"
        case .zhHans: return "正在聆听…"
        default: return "Listening…"
        }
    }

    private var confirmLabel: String {
        switch appLanguage.resolved {
        case .zhHant: return "確認"
        case .zhHans: return "确认"
        default: return "Confirm"
        }
    }

    private var pillLabel: String {
        if session.listening {
            let acting = session.status
            if session.busy || acting == "Paused" || acting.hasPrefix("Opening") || acting.hasPrefix("Rolling")
                || acting.hasPrefix("Undoing") || acting.hasPrefix("Clicking") || acting.hasPrefix("Typing") {
                return acting.isEmpty ? listeningLabel : acting
            }
            let live = !session.text.isEmpty ? session.text : session.heard
            if !live.isEmpty { return live }
            return listeningLabel
        }
        if session.tracking && !session.status.isEmpty {
            return session.status
        }
        if isActing {
            if session.status.isEmpty || session.status == "Working…" {
                let verbs = activeVerbs
                return verbs[verbIndex % verbs.count]
            }
            return session.status
        }
        if session.proposal != nil {
            switch appLanguage.resolved {
            case .zhHant: return "準備確認"
            case .zhHans: return "准备确认"
            default: return "Ready to confirm"
            }
        }
        return listeningLabel
    }

    private var rawSubtitle: String {
        if let proposal = session.proposal, !proposal.isEmpty {
            return proposal
        }
        if !session.replyCaption.isEmpty {
            return session.replyCaption
        }
        let hasSubstantiveStatus = !session.status.isEmpty
            && session.status != "Listening…"
            && session.status != "Preparing microphone…"
            && session.status != "Finishing dictation…"
            && session.status != "Thinking…"
        if session.listening {
            let live = !session.text.isEmpty ? session.text : session.heard
            if !live.isEmpty { return live }
        }
        if hasSubstantiveStatus {
            return session.status
        }
        if !session.text.isEmpty {
            return session.text
        }
        return ""
    }

    private var shouldStreamSubtitle: Bool {
        !session.listening && (session.proposal != nil || !session.replyCaption.isEmpty || !session.status.isEmpty)
    }

    var body: some View {
        VStack(spacing: 8) {
            // Optional Christmas DIY topper perched directly above the medallion
            if barTopper != .none {
                BarTopperView(style: barTopper, customImage: customSticker, scale: 0.92)
                    .padding(.bottom, -12)
                    .zIndex(2)
            }

            // 1. Floating 42×42 Bird Emblem with Skydive ambient sky-blue / emerald aura
            ZStack {
                if session.listening || isActing {
                    let auraColor = isActing
                        ? Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255)
                        : Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [auraColor.opacity(0.62), auraColor.opacity(0.24), .clear],
                                center: .center,
                                startRadius: 6,
                                endRadius: 30
                            )
                        )
                        .frame(width: 58, height: 58)
                        .scaleEffect(reduceMotion ? 1.0 : (breathe ? 1.18 : 0.92))
                        .opacity(reduceMotion ? 0.55 : (breathe ? 0.9 : 0.35))
                        .allowsHitTesting(false)
                }
                Circle()
                    .fill(BarTheme.iconBg(iconColor))
                    .overlay(Circle().strokeBorder(Self.glassBorder, lineWidth: 1.2))
                    .frame(width: 42, height: 42)
                BlinkDiveBirdGlyph(size: 22, darkGlyph: iconColor.usesDarkGlyph)
            }
            .frame(width: 58, height: 50)
            .scaleEffect(reduceMotion ? 1.0 : (breathe ? (isActing ? 1.04 : 1.06) : 1.0))
            .shadow(color: Color.black.opacity(0.34), radius: 14, y: 5)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    breathe = true
                }
            }

            // 2. Floating Status Pill (exact match to Windows LiveStatus Pill)
            HStack(spacing: 0) {
                if session.listening {
                    AudioLevelBars(color: Self.ink, active: true, reduceMotion: reduceMotion)
                        .padding(.trailing, 10)
                } else {
                    Circle()
                        .fill(BarTheme.liveEmerald)
                        .frame(width: 7, height: 7)
                        .opacity(reduceMotion ? 1.0 : (pulseDot ? 0.35 : 1.0))
                        .padding(.trailing, 9)
                        .onAppear {
                            guard !reduceMotion else { return }
                            withAnimation(.easeInOut(duration: 0.42).repeatForever(autoreverses: true)) {
                                pulseDot = true
                            }
                        }
                }

                Text(pillLabel)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Self.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 360, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .opacity(verbOpacity)
                    .padding(.trailing, 10)

                // 24×24 Circular Stop Button
                Button { session.stop() } label: {
                    ZStack {
                        Circle()
                            .fill(Self.subtlePill)
                            .frame(width: 24, height: 24)
                            .overlay(Circle().strokeBorder(Self.stopStroke, lineWidth: 1))
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Self.ink)
                            .frame(width: 8, height: 8)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop")
                .help("Stop (Esc)")
            }
            .padding(.leading, 12)
            .padding(.trailing, 7)
            .padding(.vertical, 7)
            .frame(minWidth: 168, minHeight: 38)
            .background(Self.glassBg, in: Capsule())
            .overlay(Capsule().strokeBorder(Self.glassBorder, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.36), radius: 18, y: 6)

            // 3. Bottom Obsidian Subtitle / Reply / Confirm Card
            if !displayedSubtitle.isEmpty || session.proposal != nil {
                HStack(alignment: .center, spacing: 12) {
                    Text(displayedSubtitle.isEmpty ? (session.proposal ?? "") : displayedSubtitle)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Self.ink)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: session.proposal != nil ? 330 : 430, alignment: .leading)

                    if session.proposal != nil {
                        let revision = session.proposalRevision
                        Button {
                            session.confirm(revision: revision)
                        } label: {
                            Text(confirmLabel)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
                                .background(Color.white, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(revision)
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityLabel("Confirm")
                        .help("Confirm (⌘Return)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(maxWidth: 460)
                .background(Self.glassBg, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Self.glassBorder, lineWidth: 1))
                .shadow(color: Color.black.opacity(0.36), radius: 18, y: 6)
                .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 6)))
            }
        }
        .background(
            Button("") { session.edit(session.text) }
                .keyboardShortcut("e", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
        )
        .task(id: isActing) {
            guard isActing else { return }
            let count = max(1, activeVerbs.count)
            verbIndex = (verbIndex + 1) % count
            while !Task.isCancelled && isActing {
                try? await Task.sleep(for: .milliseconds(1450))
                guard !Task.isCancelled && isActing else { return }
                verbIndex = (verbIndex + 1) % max(1, activeVerbs.count)
                if !reduceMotion {
                    verbOpacity = 0.45
                    withAnimation(.easeOut(duration: 0.22)) { verbOpacity = 1.0 }
                }
            }
        }
        .onChange(of: rawSubtitle, initial: true) { _, nextRaw in
            let next = nextRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            if next.isEmpty {
                targetSubtitle = ""
                pendingSubtitle = nil
                if reduceMotion || displayedSubtitle.isEmpty {
                    displayedSubtitle = ""
                    erasingOld = false
                } else {
                    erasingOld = true
                }
                return
            }
            if !shouldStreamSubtitle || reduceMotion {
                erasingOld = false
                pendingSubtitle = nil
                targetSubtitle = next
                displayedSubtitle = next
                return
            }
            if next == targetSubtitle { return }
            if !displayedSubtitle.isEmpty && !next.hasPrefix(displayedSubtitle) {
                pendingSubtitle = next
                erasingOld = true
            } else {
                pendingSubtitle = nil
                erasingOld = false
                targetSubtitle = next
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                if erasingOld {
                    if displayedSubtitle.isEmpty {
                        erasingOld = false
                        if let next = pendingSubtitle {
                            pendingSubtitle = nil
                            targetSubtitle = next
                        } else {
                            targetSubtitle = ""
                        }
                    } else {
                        let step = max(3, Int(ceil(Double(displayedSubtitle.count) / 10.0)))
                        displayedSubtitle = String(displayedSubtitle.dropLast(min(step, displayedSubtitle.count)))
                    }
                } else if displayedSubtitle.count < targetSubtitle.count && targetSubtitle.hasPrefix(displayedSubtitle) {
                    let step = targetSubtitle.count > 180 ? 5 : (targetSubtitle.count > 80 ? 3 : 2)
                    let nextCount = min(targetSubtitle.count, displayedSubtitle.count + step)
                    displayedSubtitle = String(targetSubtitle.prefix(nextCount))
                }
            }
        }
    }
}

private struct NativeCommandField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isDark: Bool
    let focusRequest: Int
    let submit: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NativeCommandField
        weak var field: NSTextField?
        private var seenFocusRequest = -1
        private var initialFocusDone = false

        init(parent: NativeCommandField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let field else { return }
            if parent.text != field.stringValue { parent.text = field.stringValue }
        }

        @objc func submitText(_ sender: NSTextField) {
            parent.submit()
        }

        func focusIfNeeded() {
            let shouldFocus = !initialFocusDone || seenFocusRequest != parent.focusRequest
            guard shouldFocus, let field else { return }
            initialFocusDone = true
            seenFocusRequest = parent.focusRequest
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window else { return }
                window.makeFirstResponder(field)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.font = .systemFont(ofSize: 14.5, weight: .regular)
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submitText(_:))
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.textColor = isDark
            ? NSColor.white
            : NSColor(srgbRed: 17 / 255, green: 17 / 255, blue: 17 / 255, alpha: 1)
        let placeholderColor = isDark
            ? NSColor(srgbRed: 122 / 255, green: 122 / 255, blue: 122 / 255, alpha: 1)
            : NSColor(srgbRed: 138 / 255, green: 138 / 255, blue: 138 / 255, alpha: 1)
        let placeholderAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: placeholderColor,
            .font: NSFont.systemFont(ofSize: 14.5, weight: .regular)
        ]
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: placeholderAttrs)
        context.coordinator.focusIfNeeded()
    }
}

@MainActor
struct CommandBar: View {
    @ObservedObject var session: Session
    @ObservedObject var layout: CommandLayout
    let dismiss: () -> Void
    let resize: (CGSize) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var active: Bool { session.active }
    private var barWidth: CGFloat { 516 }

    @State private var hintIndex = 0
    @State private var appeared = false
    @State private var iconColor: IconColorTheme = AppPreferencesStore().iconColor
    @State private var barTopper: BarTopperStyle = AppPreferencesStore().barTopper
    @State private var appLanguage: AppUILanguage = AppPreferencesStore().appLanguage
    @State private var customSticker: NSImage? = NSImage(contentsOf: AppPreferencesStore.customStickerURL)

    private var localizedHints: [String] {
        switch appLanguage.resolved {
        case .zhHant:
            return [
                "控制電腦",
                "試試：打開系統設定",
                "試試：打開 Chrome",
                "試試：向下捲動"
            ]
        case .zhHans:
            return [
                "控制电脑",
                "试试：打开系统设置",
                "试试：打开 Chrome",
                "试试：向下滚动"
            ]
        default:
            return [
                "Control computer",
                "Try: Open Settings",
                "Try: Open Chrome",
                "Try: Scroll down"
            ]
        }
    }

    private var placeholder: String {
        if session.listening {
            switch appLanguage.resolved {
            case .zhHant: return "正在聆聽 — 說話或輸入"
            case .zhHans: return "正在聆听 — 说话或输入"
            default: return "Listening — speak or type"
            }
        }
        let list = localizedHints
        return list[hintIndex % list.count]
    }

    private var confirmLabel: String {
        switch appLanguage.resolved {
        case .zhHant: return "確認"
        case .zhHans: return "确认"
        default: return "Confirm"
        }
    }

    private var stopButton: some View {
        Button { session.stop() } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(BarTheme.primaryBg(colorScheme))
                    .frame(width: 30, height: 30)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(BarTheme.primaryFg(colorScheme))
                    .frame(width: 9, height: 9)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop")
        .help("Stop (Esc)")
    }

    private var microphone: some View {
        Button(action: session.toggleVoice) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(session.listening
                          ? BarTheme.primaryBg(colorScheme)
                          : BarTheme.secondaryBg(colorScheme))
                    .frame(width: 30, height: 30)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(session.listening ? Color.clear : BarTheme.secondaryBorder(colorScheme), lineWidth: 1)
                    )
                Image(systemName: session.listening ? "waveform" : "mic.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(session.listening ? BarTheme.primaryFg(colorScheme) : BarTheme.ink(colorScheme))
            }
        }
        .buttonStyle(.plain)
        .keyboardShortcut("d", modifiers: .command)
        .help(session.listening ? "Finish speaking" : "Speak a command (⌘D)")
        .accessibilityLabel(session.listening ? "Finish speaking" : "Speak a command")
    }

    var body: some View {
        VStack(spacing: 8) {
            if session.showVoiceHud {
                WindowsMatchedVoiceHud(
                    session: session,
                    reduceMotion: reduceMotion,
                    iconColor: iconColor,
                    barTopper: barTopper,
                    customSticker: customSticker,
                    appLanguage: appLanguage
                )
                .transition(reduceMotion ? .identity : .scale(scale: 0.94, anchor: .top).combined(with: .opacity))
            } else {
                // Architectural monochrome command palette + perched Christmas DIY Topper!
                VStack(spacing: 0) {
                    if barTopper != .none {
                        HStack {
                            Spacer()
                            BarTopperView(style: barTopper, customImage: customSticker, scale: 1.0)
                                .padding(.trailing, 22)
                                .padding(.bottom, -6)
                        }
                        .frame(width: barWidth)
                        .zIndex(2)
                    }

                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(BarTheme.iconBg(iconColor))
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                                    )
                                BlinkDiveBirdGlyph(size: 17, darkGlyph: iconColor.usesDarkGlyph)
                            }

                            NativeCommandField(
                                text: Binding(get: { session.text }, set: { value in
                                    if value != session.text { session.edit(value) }
                                }),
                                placeholder: placeholder,
                                isDark: colorScheme == .dark,
                                focusRequest: layout.focusRequest,
                                submit: session.submit
                            )
                            .frame(height: 22)
                            .accessibilityLabel("Command")
                            .task {
                                while !Task.isCancelled {
                                    try? await Task.sleep(for: .seconds(4))
                                    guard !Task.isCancelled else { return }
                                    guard session.text.isEmpty, !session.active else { continue }
                                    hintIndex += 1
                                }
                            }

                            if session.listening || session.speaking {
                                AudioLevelBars(color: BarTheme.liveEmerald, active: true, reduceMotion: reduceMotion)
                            } else if session.busy {
                                ProgressView()
                                    .controlSize(.small)
                            }

                            if !active && session.text.isEmpty {
                                Button(action: dismiss) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(BarTheme.muted(colorScheme))
                                        .frame(width: 28, height: 28)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Hide")
                                .help("Hide (Esc)")
                            }

                            microphone

                            if active {
                                stopButton
                            } else if !session.text.isEmpty {
                                Button(action: session.submit) {
                                    Image(systemName: "arrow.up")
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundStyle(BarTheme.primaryFg(colorScheme))
                                        .frame(width: 30, height: 30)
                                        .background(BarTheme.primaryBg(colorScheme),
                                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Submit command")
                                .help("Submit command (Return)")
                            }
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 10)
                        .frame(height: 50)

                        if session.proposal != nil || !session.status.isEmpty {
                            Rectangle()
                                .fill(BarTheme.divider(colorScheme))
                                .frame(height: 1)

                            HStack(spacing: 12) {
                                let heardPrefix = appLanguage.resolved == .zhHant ? "聽到：" : (appLanguage.resolved == .zhHans ? "听到：" : "Heard: ")
                                Text(session.proposal ?? (!session.heard.isEmpty ? "\(heardPrefix)\(session.heard)" :
                                                            !session.replyCaption.isEmpty ? session.replyCaption : session.status))
                                    .font(.system(size: 13, weight: session.proposal == nil ? .regular : .medium))
                                    .foregroundStyle(session.proposal == nil ? BarTheme.muted(colorScheme) : BarTheme.ink(colorScheme))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if session.proposal != nil {
                                    let revision = session.proposalRevision
                                    Button {
                                        session.confirm(revision: revision)
                                    } label: {
                                        Text(confirmLabel)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(BarTheme.primaryFg(colorScheme))
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 6)
                                            .background(BarTheme.primaryBg(colorScheme),
                                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .id(revision)
                                    .keyboardShortcut(.return, modifiers: .command)
                                    .help("Confirm (⌘Return)")
                                } else if session.showConnectModelAction {
                                    Button {
                                        session.openModelsSettings?()
                                    } label: {
                                        Text(appLanguage.resolved == .zhHant ? "連接 AI 模型" : (appLanguage.resolved == .zhHans ? "连接 AI 模型" : "Connect AI model"))
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(BarTheme.primaryFg(colorScheme))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(BarTheme.primaryBg(colorScheme),
                                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .help("Open Settings → Models (⌘,)")
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .frame(width: barWidth)
                    .background(BarTheme.surface(colorScheme),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(BarTheme.border(colorScheme), lineWidth: 1))
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 22, y: 9)
                }
                .transition(reduceMotion ? .identity : .scale(scale: 0.96, anchor: .top).combined(with: .opacity))
            }
        }
        .fixedSize()
        .padding(.horizontal, 26)
        .padding(.top, barTopper != .none ? 8 : 16)
        .padding(.bottom, 28)
        .offset(y: appeared || reduceMotion ? 0 : -8)
        .opacity(appeared || reduceMotion ? 1 : 0)
        .onAppear {
            reloadCustomization()
            if reduceMotion { appeared = true }
            else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    appeared = true
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .blinkDiveAppearanceChanged)) { _ in
            reloadCustomization()
        }
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: session.showVoiceHud)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: session.proposal != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: active)
        .background(GeometryReader { proxy in
            Color.clear.onChange(of: proxy.size, initial: true) { _, size in
                DispatchQueue.main.async { resize(size) }
            }
        })
    }

    private func reloadCustomization() {
        let store = AppPreferencesStore()
        iconColor = store.iconColor
        barTopper = store.barTopper
        appLanguage = store.appLanguage
        customSticker = NSImage(contentsOf: AppPreferencesStore.customStickerURL)
    }
}
