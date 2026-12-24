import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import DiveCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Comfortable macOS Settings tokens. Soft charcoal instead of pure black.

private enum SettingsTheme {
    static let liveEmerald = Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255)   // #3ECF8E
    static let canvasDark = Color(red: 22 / 255, green: 22 / 255, blue: 24 / 255)      // #161618
    static let sidebarDark = Color(red: 28 / 255, green: 28 / 255, blue: 31 / 255)     // #1C1C1F
    static let groupDark = Color(red: 36 / 255, green: 36 / 255, blue: 40 / 255)       // #242428
    static let fieldDark = Color(red: 44 / 255, green: 44 / 255, blue: 48 / 255)       // #2C2C30
    static let navSelDark = Color(red: 52 / 255, green: 52 / 255, blue: 58 / 255)      // #34343A
    static let lineDark = Color(red: 58 / 255, green: 58 / 255, blue: 64 / 255)        // #3A3A40

    static let canvasLight = Color.white                                                // #FFFFFF
    static let sidebarLight = Color(red: 244 / 255, green: 244 / 255, blue: 245 / 255)  // #F4F4F5
    static let groupLight = Color(red: 247 / 255, green: 247 / 255, blue: 248 / 255)    // #F7F7F8
    static let fieldLight = Color.white                                                 // #FFFFFF
    static let navSelLight = Color(red: 230 / 255, green: 230 / 255, blue: 234 / 255)   // #E6E6EA
    static let lineLight = Color(red: 228 / 255, green: 228 / 255, blue: 231 / 255)     // #E4E4E7
}

// MARK: - Live Multi-Language Localization (Auto / English / 繁體中文 / 简体中文)

private struct MacStrings {
    let lang: AppUILanguage

    private var code: AppUILanguage { lang.resolved }

    func t(_ en: String, _ zhHant: String, _ zhHans: String) -> String {
        switch code {
        case .zhHant: return zhHant
        case .zhHans: return zhHans
        default: return en
        }
    }
}

@MainActor
final class AppPreferences: ObservableObject {
    private let store: AppPreferencesStore

    @Published var appearance: AppearanceMode {
        didSet {
            store.appearance = appearance
            applyAppearance()
        }
    }

    @Published var appLanguage: AppUILanguage {
        didSet {
            store.appLanguage = appLanguage
            onLanguageChanged?()
            NotificationCenter.default.post(name: .blinkDiveAppearanceChanged, object: nil)
        }
    }

    @Published var iconColor: IconColorTheme {
        didSet {
            store.iconColor = iconColor
            onIconChanged?(menuBarIcon)
            NotificationCenter.default.post(name: .blinkDiveAppearanceChanged, object: nil)
        }
    }

    @Published var christmasSnow: Bool {
        didSet {
            store.christmasSnow = christmasSnow
            NotificationCenter.default.post(name: .blinkDiveAppearanceChanged, object: nil)
        }
    }

    @Published var barTopper: BarTopperStyle {
        didSet {
            store.barTopper = barTopper
            NotificationCenter.default.post(name: .blinkDiveAppearanceChanged, object: nil)
        }
    }

    @Published var menuBarIcon: MenuBarIconStyle {
        didSet {
            store.menuBarIcon = menuBarIcon
            onIconChanged?(menuBarIcon)
        }
    }

    @Published var confirmBeforeRunning: Bool {
        didSet { store.confirmBeforeRunning = confirmBeforeRunning }
    }

    @Published var experienceLearning: Bool {
        didSet { DesktopExperience.shared.enabled = experienceLearning }
    }

    @Published var guideMode: Bool {
        didSet { store.guideMode = guideMode }
    }

    @Published var repliesEnabled: Bool {
        didSet {
            store.repliesEnabled = repliesEnabled
            onRepliesChanged?(repliesEnabled)
        }
    }

    @Published var liveVoice: LiveVoice {
        didSet { store.liveVoice = liveVoice }
    }

    @Published var geminiScreenVideo: Bool {
        didSet { store.geminiScreenVideo = geminiScreenVideo }
    }

    @Published var actWhileSpeaking: Bool {
        didSet { store.actWhileSpeaking = actWhileSpeaking }
    }

    @Published var actionSpeed: ActionSpeed {
        didSet {
            store.actionSpeed = actionSpeed
            if slowPointer != (actionSpeed == .deliberate) {
                slowPointer = (actionSpeed == .deliberate)
            }
        }
    }

    @Published var slowPointer: Bool {
        didSet {
            store.slowPointer = slowPointer
            let target: ActionSpeed = slowPointer ? .deliberate : (actionSpeed == .deliberate ? .balanced : actionSpeed)
            if actionSpeed != target { actionSpeed = target }
        }
    }

    @Published var keepFocusMode: KeepFocusMode {
        didSet { store.keepFocusMode = keepFocusMode }
    }

    @Published var screenEdgeGlow: Bool {
        didSet { store.screenEdgeGlow = screenEdgeGlow }
    }

    @Published var hideUserCursor: Bool {
        didSet { store.hideUserCursor = hideUserCursor }
    }

    @Published var pauseKey: PauseKeyOption {
        didSet { store.pauseKey = pauseKey }
    }

    @Published var observeWhilePaused: Bool {
        didSet { store.observeWhilePaused = observeWhilePaused }
    }

    @Published var customInstructions: String {
        didSet { store.customInstructions = customInstructions }
    }

    @Published var launchAtLogin: Bool {
        didSet {
            store.launchAtLogin = launchAtLogin
            applyLaunchAtLogin(launchAtLogin)
        }
    }

    @Published var checkUpdatesOnLaunch: Bool {
        didSet { store.checkUpdatesOnLaunch = checkUpdatesOnLaunch }
    }

    @Published var shortcutBinding: ShortcutBinding {
        didSet { store.shortcutBinding = shortcutBinding }
    }

    @Published var codexVoiceAssist: Bool {
        didSet { store.codexVoiceAssist = codexVoiceAssist }
    }

    @Published var updateStatusText: String = ""
    @Published var updateCheckBusy: Bool = false
    @Published var launchAtLoginError: String = ""

    var onIconChanged: ((MenuBarIconStyle) -> Void)?
    var onRepliesChanged: ((Bool) -> Void)?
    var onCheckUpdates: (() -> Void)?
    var onShortcutRecordingChanged: ((Bool) -> Void)?
    var onLanguageChanged: (() -> Void)?

    init(store: AppPreferencesStore = AppPreferencesStore()) {
        self.store = store
        self.appearance = store.appearance
        self.appLanguage = store.appLanguage
        self.iconColor = store.iconColor
        self.christmasSnow = store.christmasSnow
        self.barTopper = store.barTopper
        self.menuBarIcon = store.menuBarIcon
        self.confirmBeforeRunning = store.confirmBeforeRunning
        self.guideMode = store.guideMode
        self.experienceLearning = DesktopExperience.shared.enabled
        self.repliesEnabled = store.repliesEnabled
        self.liveVoice = store.liveVoice
        self.geminiScreenVideo = store.geminiScreenVideo
        self.actWhileSpeaking = store.actWhileSpeaking
        let speed = store.actionSpeed
        self.actionSpeed = speed
        self.slowPointer = speed == .deliberate
        self.keepFocusMode = store.keepFocusMode
        self.screenEdgeGlow = store.screenEdgeGlow
        self.hideUserCursor = store.hideUserCursor
        self.pauseKey = store.pauseKey
        self.observeWhilePaused = store.observeWhilePaused
        self.customInstructions = store.customInstructions
        self.launchAtLogin = store.launchAtLogin
        self.checkUpdatesOnLaunch = store.checkUpdatesOnLaunch
        self.shortcutBinding = store.shortcutBinding
        self.codexVoiceAssist = store.codexVoiceAssist
    }

    func reloadAfterSetup() {
        appLanguage = store.appLanguage
        liveVoice = store.liveVoice
        codexVoiceAssist = store.codexVoiceAssist
        shortcutBinding = store.shortcutBinding
        actionSpeed = store.actionSpeed
        keepFocusMode = store.keepFocusMode
        screenEdgeGlow = store.screenEdgeGlow
        hideUserCursor = store.hideUserCursor
        pauseKey = store.pauseKey
        observeWhilePaused = store.observeWhilePaused
        customInstructions = store.customInstructions
        checkUpdatesOnLaunch = store.checkUpdatesOnLaunch
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = ""
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                launchAtLoginError = error.localizedDescription
            }
        }
    }

    func applyAppearance() {
        switch appearance {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    static func statusBarImage(for style: MenuBarIconStyle) -> NSImage? {
        let base: NSImage?
        switch style {
        case .bird:
            base = NSImage(named: "BlinkDiveTemplate")
                ?? NSImage(systemSymbolName: style.symbolName, accessibilityDescription: "BlinkDive")
        case .monochrome, .scope:
            base = NSImage(systemSymbolName: style.symbolName, accessibilityDescription: "BlinkDive")
                ?? NSImage(named: "BlinkDiveTemplate")
        }
        guard let source = base else { return nil }
        let colorTheme = AppPreferencesStore().iconColor
        let size = NSSize(width: 18, height: 18)
        if colorTheme == .obsidian || colorTheme == .polarWhite {
            let copy = source.copy() as? NSImage ?? source
            copy.isTemplate = true
            copy.size = size
            return copy
        }
        // Colored status bar icon when user selects Holiday Red / Pine Green / Arctic Blue / Gold!
        let (r, g, b) = colorTheme.rgb
        let tint = NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        let tinted = NSImage(size: size, flipped: false) { rect in
            source.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.isTemplate = false
        return tinted
    }
}

// Keep the tunnel alive when the Settings window is closed and recreated.
@MainActor
private final class InstaBoxConnection: ObservableObject {
    var process: Process?
    var port = 0
    var bearer = ""
    @Published var machineID = ""
    @Published var catalog: InstaBoxCatalog?
    @Published var busy = false
    @Published var useSpeech = false
    weak var session: Session?

    func updateSpeech() {
        let enabled = useSpeech && catalog?.hasSpeechModel == true && process?.isRunning == true
        session?.configureInstaBoxVoice(process: enabled ? process : nil,
                                       port: enabled ? port : 0, bearer: enabled ? bearer : "")
    }

    func close() {
        if let process, process.isRunning { process.terminate() }
        process = nil
        machineID = ""
        bearer = ""
        port = 0
        catalog = nil
        useSpeech = false
        updateSpeech()
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let connection = InstaBoxConnection()
    private var window: NSWindow?
    private let preferences: AppPreferences
    private let session: Session
    private let onTestModel: () -> Void

    init(preferences: AppPreferences, session: Session, onTestModel: @escaping () -> Void) {
        self.preferences = preferences
        self.session = session
        self.onTestModel = onTestModel
    }

    func closeInstaBox() {
        connection.close()
    }

    func show() {
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsView(
            preferences: preferences,
            session: session,
            connection: connection,
            onTestModel: onTestModel
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        let size = NSSize(width: 1080, height: 760)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "BlinkDive Settings"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.contentView = hosting
        win.contentMinSize = NSSize(width: 900, height: 620)
        win.setContentSize(size)
        win.collectionBehavior = [.fullScreenPrimary]
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.delegate = self
        win.center()
        window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case voice
    case models
    case connections
    case status

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .voice: return "waveform"
        case .models: return "cpu"
        case .connections: return "link"
        case .status: return "checkmark.shield"
        }
    }

    func title(_ s: MacStrings) -> String {
        switch self {
        case .general: return s.t("General", "一般", "通用")
        case .voice: return s.t("Voice", "語音與控制", "语音与控制")
        case .models: return s.t("Models", "AI 模型", "AI 模型")
        case .connections: return s.t("Connections", "連線與整合", "连接与集成")
        case .status: return s.t("Status", "系統狀態", "系统状态")
        }
    }
}

private enum DiagSeverity {
    case ok, warn, fail

    var color: Color {
        switch self {
        case .ok: return SettingsTheme.liveEmerald
        case .warn: return Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255)
        case .fail: return Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255)
        }
    }
}

private struct MacDiagItem: Identifiable {
    let id: String
    let icon: String
    let title: String
    let detail: String
    let status: String
    let severity: DiagSeverity
    let actionLabel: String?
    let actionKey: String?
    let secondaryLabel: String?
    let secondaryKey: String?
}

// MARK: - Gentle Merry Christmas Snowfall Overlay (matches Windows SnowOverlay)

private struct MacSnowOverlay: View {
    let enabled: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Flake {
        let xFrac: Double
        let speed: Double
        let size: Double
        let drift: Double
        let phase: Double
        let opacity: Double
    }

    private static let flakes: [Flake] = (0..<34).map { i in
        let seed = Double(i * 97 + 13)
        return Flake(
            xFrac: (seed * 0.6180339887).truncatingRemainder(dividingBy: 1.0),
            speed: 18.0 + Double((i * 19) % 24),
            size: 2.0 + Double((i * 7) % 4) * 0.85,
            drift: 8.0 + Double((i * 11) % 14),
            phase: Double(i) * 0.85,
            opacity: 0.35 + Double((i * 13) % 5) * 0.12
        )
    }

    var body: some View {
        if enabled {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    let flakeColor = colorScheme == .dark
                        ? Color.white
                        : Color(red: 148 / 255, green: 184 / 255, blue: 224 / 255)
                    for f in Self.flakes {
                        let y = (t * f.speed + f.phase * 42.0).truncatingRemainder(dividingBy: max(1, size.height))
                        let x = f.xFrac * size.width + sin(t * 0.9 + f.phase) * f.drift
                        let rect = CGRect(x: x, y: y, width: f.size, height: f.size)
                        ctx.fill(Path(ellipseIn: rect), with: .color(flakeColor.opacity(f.opacity)))
                    }
                    // Gentle winter snowdrift along the bottom edge
                    var driftPath = Path()
                    let baseY = size.height
                    driftPath.move(to: CGPoint(x: 0, y: baseY))
                    let steps = 28
                    for i in 0...steps {
                        let px = size.width * CGFloat(i) / CGFloat(steps)
                        let h = 9.0 + 4.5 * sin(Double(i) * 0.72) + 2.0 * cos(Double(i) * 1.65)
                        driftPath.addLine(to: CGPoint(x: px, y: baseY - CGFloat(h)))
                    }
                    driftPath.addLine(to: CGPoint(x: size.width, y: baseY))
                    driftPath.closeSubpath()
                    ctx.fill(driftPath, with: .color(flakeColor.opacity(colorScheme == .dark ? 0.24 : 0.32)))
                }
            }
            .allowsHitTesting(false)
            .ignoresSafeArea()
        }
    }
}

// MARK: - Interactive Christmas DIY Sticker Drawing Canvas (Draw Your Own Bar Sticker!)

private struct DiyStroke: Identifiable {
    let id = UUID()
    var points: [CGPoint]
    let color: Color
    let nsColor: NSColor
    let width: CGFloat
}

private struct MacDiyDrawingPad: View {
    let strings: MacStrings
    let onSaved: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    @State private var strokes: [DiyStroke] = []
    @State private var currentPoints: [CGPoint] = []
    @State private var selectedColorIndex: Int = 0
    @State private var brushWidth: CGFloat = 4.0
    @State private var savedPreview: NSImage? = NSImage(contentsOf: AppPreferencesStore.customStickerURL)
    @State private var statusNote: String = ""

    private let palette: [(Color, NSColor)] = [
        (.white, .white),
        (Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255), NSColor(srgbRed: 239 / 255, green: 68 / 255, blue: 68 / 255, alpha: 1)),
        (Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255), NSColor(srgbRed: 34 / 255, green: 197 / 255, blue: 94 / 255, alpha: 1)),
        (Color(red: 250 / 255, green: 204 / 255, blue: 21 / 255), NSColor(srgbRed: 250 / 255, green: 204 / 255, blue: 21 / 255, alpha: 1)),
        (Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255), NSColor(srgbRed: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 1)),
        (.black, .black)
    ]

    private let canvasSize = CGSize(width: 240, height: 96)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                // Freehand drawing canvas
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(colorScheme == .dark ? Color(red: 14 / 255, green: 14 / 255, blue: 18 / 255) : Color(red: 236 / 255, green: 238 / 255, blue: 242 / 255))
                    Canvas { ctx, size in
                        // Subtle dotted grid
                        for gx in stride(from: 16.0, to: size.width, by: 16.0) {
                            for gy in stride(from: 16.0, to: size.height, by: 16.0) {
                                ctx.fill(Path(ellipseIn: CGRect(x: gx, y: gy, width: 1.5, height: 1.5)),
                                         with: .color(Color.secondary.opacity(0.22)))
                            }
                        }
                        for stroke in strokes {
                            draw(points: stroke.points, color: stroke.color, width: stroke.width, in: &ctx)
                        }
                        if !currentPoints.isEmpty {
                            draw(points: currentPoints, color: palette[selectedColorIndex].0, width: brushWidth, in: &ctx)
                        }
                    }
                    if strokes.isEmpty && currentPoints.isEmpty {
                        Text(strings.t("Draw here…", "在這裡手繪貼紙…", "在这里手绘贴纸…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: canvasSize.width, height: canvasSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(colorScheme == .dark ? SettingsTheme.lineDark : SettingsTheme.lineLight, lineWidth: 1)
                )
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let p = CGPoint(
                                x: min(max(0, value.location.x), canvasSize.width),
                                y: min(max(0, value.location.y), canvasSize.height)
                            )
                            currentPoints.append(p)
                        }
                        .onEnded { _ in
                            if !currentPoints.isEmpty {
                                let pair = palette[selectedColorIndex]
                                strokes.append(DiyStroke(points: currentPoints, color: pair.0, nsColor: pair.1, width: brushWidth))
                                currentPoints = []
                            }
                        }
                )

                // Saved sticker preview
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.t("Current DIY sticker", "目前自訂貼紙", "当前自定义贴纸"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(colorScheme == .dark ? Color.black : Color.white)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(colorScheme == .dark ? SettingsTheme.lineDark : SettingsTheme.lineLight, lineWidth: 1)
                            )
                        if let img = savedPreview {
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .padding(6)
                        } else {
                            Text("—").foregroundStyle(.tertiary)
                        }
                    }
                    .frame(width: 112, height: 66)
                }
            }

            // Brush palette + size + actions
            HStack(spacing: 8) {
                ForEach(0..<palette.count, id: \.self) { i in
                    Button {
                        selectedColorIndex = i
                    } label: {
                        Circle()
                            .fill(palette[i].0)
                            .frame(width: 18, height: 18)
                            .overlay(
                                Circle()
                                    .strokeBorder(selectedColorIndex == i ? Color.accentColor : Color.gray.opacity(0.45),
                                                  lineWidth: selectedColorIndex == i ? 2.2 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Divider().frame(height: 16)

                ForEach([2.5, 4.5, 7.5], id: \.self) { size in
                    Button {
                        brushWidth = size
                    } label: {
                        Circle()
                            .fill(brushWidth == size ? Color.primary : Color.secondary.opacity(0.45))
                            .frame(width: size + 4, height: size + 4)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button(strings.t("Undo", "復原", "撤销")) {
                    if !strokes.isEmpty { strokes.removeLast() }
                }
                .controlSize(.small)
                .disabled(strokes.isEmpty)

                Button(strings.t("Clear", "清空", "清空")) {
                    strokes.removeAll()
                    currentPoints.removeAll()
                }
                .controlSize(.small)
                .disabled(strokes.isEmpty)

                Button(strings.t("Import image…", "匯入圖片…", "导入图片…")) {
                    importStickerImage()
                }
                .controlSize(.small)

                Button(strings.t("Save to bar", "套用到輸入框", "应用到输入框")) {
                    saveCanvasToPNG()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(strokes.isEmpty)
            }

            if !statusNote.isEmpty {
                Text(statusNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func draw(points: [CGPoint], color: Color, width: CGFloat, in ctx: inout GraphicsContext) {
        guard let first = points.first else { return }
        if points.count == 1 {
            ctx.fill(Path(ellipseIn: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width)), with: .color(color))
            return
        }
        var path = Path()
        path.move(to: first)
        for p in points.dropFirst() { path.addLine(to: p) }
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func saveCanvasToPNG() {
        let scale: CGFloat = 2.0
        let pixelW = Int(canvasSize.width * scale)
        let pixelH = Int(canvasSize.height * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        cg.scaleBy(x: scale, y: scale)
        // Flip Y from SwiftUI top-left to AppKit bottom-left
        cg.translateBy(x: 0, y: canvasSize.height)
        cg.scaleBy(x: 1, y: -1)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        for stroke in strokes {
            guard let first = stroke.points.first else { continue }
            cg.setStrokeColor(stroke.nsColor.cgColor)
            cg.setFillColor(stroke.nsColor.cgColor)
            cg.setLineWidth(stroke.width)
            if stroke.points.count == 1 {
                cg.fillEllipse(in: CGRect(x: first.x - stroke.width / 2, y: first.y - stroke.width / 2, width: stroke.width, height: stroke.width))
            } else {
                cg.beginPath()
                cg.move(to: first)
                for p in stroke.points.dropFirst() { cg.addLine(to: p) }
                cg.strokePath()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return }
        do {
            try pngData.write(to: AppPreferencesStore.customStickerURL, options: .atomic)
            savedPreview = NSImage(data: pngData)
            statusNote = strings.t("Saved! Perched above your command bar.", "已儲存並套用到輸入框上方！", "已保存并应用到输入框上方！")
            onSaved()
        } catch {
            statusNote = error.localizedDescription
        }
    }

    private func importStickerImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .tiff, .webP]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url,
              let image = NSImage(contentsOf: url),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        do {
            try png.write(to: AppPreferencesStore.customStickerURL, options: .atomic)
            savedPreview = NSImage(data: png)
            statusNote = strings.t("Imported image applied to command bar!", "已匯入圖片並套用到輸入框上方！", "已导入图片并应用到输入框上方！")
            onSaved()
        } catch {
            statusNote = error.localizedDescription
        }
    }
}

// MARK: - Grouped Container (Exact Windows SettingsGroup Match)

private struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(colorScheme == .dark ? SettingsTheme.groupDark : SettingsTheme.groupLight)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(colorScheme == .dark ? SettingsTheme.lineDark : SettingsTheme.lineLight, lineWidth: 1)
        )
    }
}

// MARK: - Unified macOS SettingsView (Pure-Black Left Sidebar Matching Windows 1:1)

@MainActor
private struct SettingsView: View {
    @ObservedObject var preferences: AppPreferences
    @ObservedObject var session: Session
    @ObservedObject var connection: InstaBoxConnection
    let onTestModel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var section: SettingsSection = .general
    @State private var speechLanguage: String = UserDefaults.standard.string(forKey: "SpeechLanguage") ?? "auto"
    @State private var selectedAPI: ModelAPI?
    @State private var endpoint: String
    @State private var modelName: String
    @State private var apiKey = ""
    @State private var planUnmatched: Bool
    @State private var requiresKey: Bool
    @State private var codexTask: Task<Void, Never>?
    @State private var chatGPTAccountEmail = ""
    @State private var chatGPTModels: [String] = ChatGPTClient.defaultModels
    @State private var feedbackMessage = ""
    @State private var feedbackIsError = false
    @State private var showRemoteCompute = false
    @State private var showDiyPad = false
    @State private var instaBoxKey = ""
    @State private var isRecordingShortcut = false
    @State private var shortcutStatus = ""
    @State private var shortcutMonitor: Any?
    @State private var memoryClearedMessage = ""
    @State private var instaBoxSandbox = UserDefaults.standard.string(forKey: "InstaBoxSandbox") ?? ""
    @State private var instaBoxPort = UserDefaults.standard.string(forKey: "InstaBoxPort") ?? "8000"
    @State private var instaBoxStatus = ""
    @State private var instaBoxLoginPrompt = ""
    @State private var checkingInstaBox = false
    @State private var instaBoxAccount = ""
    @State private var instaBoxMachines: [InstaBoxMachine] = []
    @State private var confirmInstaBoxInstall = false
    @State private var instaBoxCreateName = "blinkdive-gpu"
    @State private var instaBoxCreateTemplate = "l4"
    @State private var instaBoxModelTier = "laya"
    private var instaBoxBusy: Bool {
        get { connection.busy }
        nonmutating set { connection.busy = newValue }
    }
    @State private var showCodexPrivacy = false
    @State private var pendingCodexPrivacyAction = ""
    @State private var showCodexVoicePrivacy = false
    @State private var showSeasonalExtras = false
    @State private var codexPromptStatus = ""
    @State private var diagItems: [MacDiagItem] = []
    @State private var diagCheckedAt = ""

    private static let codexStarterPrompt = "Use the BlinkDive MCP tools to control my desktop. First call list_windows, then call session_manage (action=\"start\", scope=\"desktop\") so I can approve once in BlinkDive. After I approve, ask me what task to run, always observe_window before clicking #N elements, and verify action_status after each step."

    private let defaults = UserDefaults.standard

    private var s: MacStrings { MacStrings(lang: preferences.appLanguage) }
    private var lineColor: Color { colorScheme == .dark ? SettingsTheme.lineDark : SettingsTheme.lineLight }
    private var primaryBg: Color { colorScheme == .dark ? .white : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255) }
    private var primaryFg: Color { colorScheme == .dark ? Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255) : .white }

    init(preferences: AppPreferences, session: Session, connection: InstaBoxConnection, onTestModel: @escaping () -> Void) {
        self.preferences = preferences
        self.session = session
        self.connection = connection
        self.onTestModel = onTestModel
        let defaults = UserDefaults.standard
        ModelSettings.importPreviousSettings(into: defaults)
        let savedAPI = ModelAPI(rawValue: defaults.string(forKey: "PlannerAPI") ?? "") ?? .chat
        _selectedAPI = State(initialValue: session.planner?.usesCodex == true ? nil : savedAPI)
        _endpoint = State(initialValue: ModelSettings.savedEndpoint(defaults))
        _modelName = State(initialValue: defaults.string(forKey: "PlannerModel") ?? "")
        _planUnmatched = State(initialValue: defaults.bool(forKey: "PlanUnmatchedRequests"))
        _requiresKey = State(initialValue: defaults.bool(forKey: "PlannerRequiresKey"))
    }

    var body: some View {
        ZStack {
            (colorScheme == .dark ? SettingsTheme.canvasDark : SettingsTheme.canvasLight)
                .ignoresSafeArea()

            HStack(spacing: 0) {
                // LEFT SIDEBAR (196pt, exact Windows match!)
                sidebar
                    .frame(width: 220)
                    .background(colorScheme == .dark ? SettingsTheme.sidebarDark : SettingsTheme.sidebarLight)

                Rectangle()
                    .fill(lineColor)
                    .frame(width: 1)
                    .ignoresSafeArea()

                // RIGHT CONTENT PANE
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            switch section {
                            case .general: generalPage
                            case .voice: voicePage
                            case .models: modelsPage
                            case .connections: connectionsPage
                            case .status: statusPage
                            }
                        }
                        .frame(maxWidth: 820, alignment: .leading)
                        .padding(.horizontal, 44)
                        .padding(.top, 36)
                        .padding(.bottom, 40)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if !feedbackMessage.isEmpty {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(feedbackIsError ? Color.red : SettingsTheme.liveEmerald)
                                .frame(width: 6, height: 6)
                            Text(feedbackMessage)
                                .font(.system(size: 12))
                                .foregroundStyle(feedbackIsError ? Color.red : Color.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let codexTask {
                                Button(s.t("Cancel", "取消", "取消")) { codexTask.cancel() }
                                    .controlSize(.small)
                            }
                            Button(s.t("Dismiss", "關閉", "关闭")) { feedbackMessage = "" }
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 9)
                        .background(colorScheme == .dark ? SettingsTheme.groupDark : SettingsTheme.groupLight)
                        .overlay(alignment: .top) { Rectangle().fill(lineColor).frame(height: 1) }
                    }
                }
            }

            // Merry Christmas Snowfall Overlay (non-interactive)
            MacSnowOverlay(enabled: preferences.christmasSnow)
        }
        .onAppear { runDiagnostics() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            runDiagnostics()
        }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            if section == .status { runDiagnostics() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("BlinkDiveOpenModelsTab"))) { _ in
            section = .models
        }
        .onChange(of: section) { _, next in
            if next == .status { runDiagnostics() }
        }
        .onDisappear { codexTask?.cancel() }
        .alert(s.t("Codex credentials stay on this Mac", "Codex 憑證只留在這台 Mac", "Codex 凭证只留在这台 Mac"),
               isPresented: $showCodexPrivacy) {
            Button(s.t("Cancel", "取消", "取消"), role: .cancel) { pendingCodexPrivacyAction = "" }
            Button(s.t("I understand, continue", "我已了解，繼續", "我已了解，继续")) {
                CodexPrivacy.grantCredentialConsent()
                let action = pendingCodexPrivacyAction
                pendingCodexPrivacyAction = ""
                if action == "import" { importCodexLogin() }
                else if action == "cli" { startCodex(register: false) }
            }
        } message: {
            Text(CodexPrivacy.credentialStatement)
        }
        .alert(s.t("Codex voice privacy", "Codex 語音隱私", "Codex 语音隐私"),
               isPresented: $showCodexVoicePrivacy) {
            Button(s.t("Cancel", "取消", "取消"), role: .cancel) {}
            Button(s.t("Allow ChatGPT transcription", "允許 ChatGPT 聽寫", "允许 ChatGPT 听写")) {
                CodexPrivacy.grantVoiceConsent()
                preferences.codexVoiceAssist = true
            }
        } message: {
            Text(CodexPrivacy.voiceStatement)
        }
        .onChange(of: planUnmatched) { _, enabled in
            if session.planner?.usesManagedAccount == true {
                defaults.set(enabled, forKey: "PlanUnmatchedRequests")
            }
        }
        .onDisappear {
            stopShortcutRecording()
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand header (clear of traffic lights)
            HStack(spacing: 10) {
                let (r, g, b) = preferences.iconColor.rgb
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(red: r, green: g, blue: b))
                        .frame(width: 28, height: 28)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                        )
                    BlinkDiveBirdGlyph(size: 16, darkGlyph: preferences.iconColor.usesDarkGlyph)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("BlinkDive")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("macOS")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 42)
            .padding(.bottom, 22)

            // 5 Navigation items
            VStack(spacing: 4) {
                ForEach(Array(SettingsSection.allCases.enumerated()), id: \.element.id) { idx, item in
                    let selected = section == item
                    Button {
                        section = item
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.icon)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                                .frame(width: 18)
                            Text(item.title(s))
                                .font(.system(size: 13, weight: selected ? .medium : .regular))
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(selected
                                      ? (colorScheme == .dark ? SettingsTheme.navSelDark : SettingsTheme.navSelLight)
                                      : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
                }
            }
            .padding(.horizontal, 12)

            Spacer()

            // Quiet compute sponsor footer
            Rectangle().fill(lineColor).frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    if let url = URL(string: "https://instabox.sh") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(s.t("Compute by", "算力贊助", "算力赞助"))
                            .foregroundStyle(.secondary)
                        Text("InstaBox ↗")
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                    }
                    .font(.system(size: 11.5))
                }
                .buttonStyle(.plain)

                Text("⌃⌥Space · ⌘D")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    // MARK: - Page Header Helpers

    private func pageHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 26, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 26)
    }

    private func sectionHeading(_ title: String, topMargin: CGFloat = 26) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            .padding(.top, topMargin)
            .padding(.bottom, 10)
    }

    private var rowDivider: some View {
        Rectangle().fill(lineColor).frame(height: 1).padding(.horizontal, 20)
    }

    private func rowToggle(title: String, desc: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14.5, weight: .medium))
                Text(desc).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    // MARK: - 0. GENERAL (Theme + App Language + Icon Colors + Christmas DIY Studio + Shortcuts)

    private func resetAllAppData() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = s.t("Reset BlinkDive?", "重設 BlinkDive？", "重置 BlinkDive？")
        alert.informativeText = s.t("This permanently removes BlinkDive's local settings, saved keys, learning and cached app data. Other apps, documents, cloud machines, subscriptions and macOS permissions are not changed. BlinkDive will restart into setup.", "永久清除 BlinkDive 本機設定、金鑰、學習及快取資料。不影響其他應用程式、文件、雲端機器、訂閱及 macOS 權限。之後重新啟動引導。", "永久清除 BlinkDive 本地设置、密钥、学习和缓存数据。不影响其他应用、文件、云端机器、订阅及 macOS 权限。之后重新启动引导。")
        alert.addButton(withTitle: s.t("Cancel", "取消", "取消"))
        alert.addButton(withTitle: s.t("Reset and restart", "重設並重新啟動", "重置并重新启动"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        session.stop()
        session.resetLocalMemory()
        DesktopExperience.shared.clear()
        session.planner = nil
        connection.close()
        codexTask?.cancel()
        preferences.launchAtLogin = false
        do {
            guard KeychainStore.resetAllAppKeys() else { throw CocoaError(.fileWriteNoPermission) }
            let fm = FileManager.default
            for directory in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory] {
                if let base = fm.urls(for: directory, in: .userDomainMask).first {
                    let own = base.appendingPathComponent("BlinkDive", isDirectory: true)
                    if fm.fileExists(atPath: own.path) { try fm.removeItem(at: own) }
                }
            }
            guard let identifier = Bundle.main.bundleIdentifier else { throw CocoaError(.fileWriteUnknown) }
            defaults.removePersistentDomain(forName: identifier)
            // Prevent a first-run reset from automatically reimporting legacy settings.
            defaults.set(true, forKey: "ImportedPreviewSettings")
            guard AppPreferencesStore().requiresStartSetup else { throw CocoaError(.fileWriteUnknown) }
            Desktop.relaunchApp()
        } catch {
            let failure = NSAlert()
            failure.alertStyle = .warning
            failure.messageText = s.t("Reset incomplete", "重設未完成", "重置未完成")
            failure.informativeText = s.t("Some BlinkDive data could not be cleared. Retry the reset.", "部分 BlinkDive 資料無法清除，請重試。", "部分 BlinkDive 数据无法清除，请重试。")
            failure.runModal()
        }
    }

    private func experienceNotice(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title; alert.informativeText = message
        alert.runModal()
    }

    private func exportExperience() {
        let panel = NSSavePanel()
        panel.title = s.t("Export BlinkDive experience", "匯出 BlinkDive 經驗", "导出 BlinkDive 经验")
        panel.nameFieldStringValue = "BlinkDive-Experience.bdive"
        if let kind = UTType(filenameExtension: "bdive") { panel.allowedContentTypes = [kind] }
        panel.allowsOtherFileTypes = false
        panel.message = s.t("Private fingerprint backup. Keep it private; it contains no account credentials or raw screen content.", "私人指紋備份。請妥善保存，不含帳戶憑證或原始螢幕內容。", "私人指纹备份。请妥善保存，不含账户凭证或原始屏幕内容。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try DesktopExperience.shared.exportArchive()
            let destination = url.pathExtension.lowercased() == "bdive" ? url : url.appendingPathExtension("bdive")
            try data.write(to: destination, options: [.atomic])
            experienceNotice(s.t("Experience exported", "經驗已匯出", "经验已导出"), destination.lastPathComponent)
        } catch { experienceNotice("Export failed", "Could not save the experience archive.") }
    }

    private func importExperience() {
        let panel = NSOpenPanel()
        panel.title = s.t("Import .bdive experience", "匯入 .bdive 經驗", "导入 .bdive 经验")
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        if let kind = UTType(filenameExtension: "bdive") { panel.allowedContentTypes = [kind] }
        panel.allowsOtherFileTypes = false
        guard panel.runModal() == .OK, let url = panel.url, url.pathExtension.lowercased() == "bdive" else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard size.isRegularFile == true, let n = size.fileSize, n <= DesktopExperience.archiveMaxBytes else { throw DesktopExperience.ArchiveError.invalid }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: DesktopExperience.archiveMaxBytes + 1) ?? Data()
            let entries = try DesktopExperience.shared.inspectArchive(data)
            let alert = NSAlert()
            alert.messageText = s.t("Replace local experience?", "取代本機經驗？", "替换本地经验？")
            alert.informativeText = s.t("This macOS .bdive archive has \(entries) outcome fingerprints. Import replaces your current learned experience; it never authorizes actions.", "此 macOS .bdive 含 \(entries) 條結果指紋。匯入將取代現有經驗，不會授權任何操作。", "此 macOS .bdive 包含 \(entries) 条结果指纹。导入将替换现有经验，不会授权任何操作。")
            alert.addButton(withTitle: s.t("Cancel", "取消", "取消"))
            alert.addButton(withTitle: s.t("Import", "匯入", "导入"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            session.stop()
            try DesktopExperience.shared.importArchive(data)
            experienceNotice(s.t("Experience imported", "經驗已匯入", "经验已导入"), s.t("Future actions still verify the current screen.", "後續操作仍須驗證目前畫面。", "后续操作仍须验证当前屏幕。"))
        } catch { experienceNotice(s.t("Import rejected", "匯入失敗", "导入失败"), s.t("Select an intact macOS BlinkDive .bdive archive. Existing experience was not replaced.", "請選擇完整的 macOS BlinkDive .bdive 檔案。現有經驗未取代。", "请选择完整的 macOS BlinkDive .bdive 文件。现有经验未替换。")) }
    }

    private var generalPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                title: s.t("General", "一般", "通用"),
                subtitle: s.t("Appearance, language, and a few optional extras.", "外觀、語言，以及少量可選裝飾。", "外观、语言，以及少量可选装饰。")
            )

            sectionHeading(s.t("Appearance & Language", "外觀與語言", "外观与语言"), topMargin: 0)
            SettingsGroup {
                // Theme
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Theme", "主題外觀", "主题外观")).font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Pure black dark mode, crisp light mode, or follow macOS.", "純黑深色模式、純白淺色模式或跟隨系統。", "纯黑深色模式、纯白浅色模式或跟随系统。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Theme", selection: $preferences.appearance) {
                        Text(s.t("System", "跟隨系統", "跟随系统")).tag(AppearanceMode.system)
                        Text(s.t("Light", "淺色", "浅色")).tag(AppearanceMode.light)
                        Text(s.t("Dark", "純黑深色", "纯黑深色")).tag(AppearanceMode.dark)
                    }
                    .labelsHidden()
                    .frame(minWidth: 168, idealWidth: 188)
                }
                .padding(.horizontal, 20).padding(.vertical, 16)

                rowDivider

                // App Language
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("App language", "應用程式語言", "应用语言")).font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Switch the interface language immediately without restarting.", "立即切換介面語言，無需重新啟動。", "立即切换界面语言，无需重启。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("App language", selection: $preferences.appLanguage) {
                        ForEach(AppUILanguage.allCases) { lang in
                            Text(lang.title).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .frame(minWidth: 168, idealWidth: 188)
                }
                .padding(.horizontal, 20).padding(.vertical, 16)

                rowDivider

                // Icon Color Swatches
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(s.t("Icon color", "圖示顏色", "图标颜色")).font(.system(size: 14.5, weight: .medium))
                        Text(s.t("Tint the floating bird medallion, command bar, and menu bar icon.", "自訂浮動小鳥徽章、輸入框與選單列圖示顏色。", "自定义浮动小鸟徽章、输入框与菜单栏图标颜色。"))
                            .font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        ForEach(IconColorTheme.allCases) { colorItem in
                            let (r, g, b) = colorItem.rgb
                            let selected = preferences.iconColor == colorItem
                            Button {
                                preferences.iconColor = colorItem
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color(red: r, green: g, blue: b))
                                        .frame(width: 26, height: 26)
                                        .overlay(
                                            Circle().strokeBorder(
                                                selected ? Color.accentColor : Color.gray.opacity(0.45),
                                                lineWidth: selected ? 2.2 : 1
                                            )
                                        )
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(colorItem.usesDarkGlyph ? .black : .white)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .help(colorItem.title)
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)

                rowDivider

                // Menu bar icon style
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Menu bar icon", "選單列圖示樣式", "菜单栏图标样式")).font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Icon shape shown in the macOS menu bar.", "顯示在 macOS 頂部選單列的圖示形狀。", "显示在 macOS 顶部菜单栏的图标形状。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Menu bar icon", selection: $preferences.menuBarIcon) {
                        ForEach(MenuBarIconStyle.allCases) { style in
                            Label(style.title, systemImage: style.symbolName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .frame(minWidth: 168, idealWidth: 188)
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }

            sectionHeading(s.t("Reset", "重設", "重置"))
            SettingsGroup {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.t("Reset BlinkDive", "重設 BlinkDive", "重置 BlinkDive")).font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Clear local setup, saved connections and experience, then run first-time setup again.", "清除本機設定、已儲存連線及經驗，再重新引導。", "清除本地设置、已保存连接及经验，再重新引导。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(s.t("Reset…", "重設…", "重置…"), role: .destructive) { resetAllAppData() }
                }.padding(.horizontal, 20).padding(.vertical, 16)
            }

            // Seasonal extras stay collapsed so General is not crowded.
            sectionHeading(s.t("Seasonal extras", "季節裝飾", "季节装饰"))
            SettingsGroup {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Christmas DIY", "聖誕節 DIY", "圣诞节 DIY")).font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Snowfall and command-bar toppers. Hidden until you open them.", "下雪與輸入框掛件，預設收合以免畫面擁擠。", "下雪与输入框挂件，默认收起以免画面拥挤。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(showSeasonalExtras ? s.t("Hide", "收起", "收起") : s.t("Show", "展開", "展开")) {
                        showSeasonalExtras.toggle()
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            if showSeasonalExtras {
            SettingsGroup {
                rowToggle(
                    title: s.t("Merry Christmas · Snowfall", "聖誕快樂 · 下雪特效", "圣诞快乐 · 下雪特效"),
                    desc: s.t("Gentle snowfall and winter snowdrift along the bottom edge.", "視窗中飄落柔和雪花並在底部堆起雪堆。", "窗口中飘落柔和雪花并在底部堆起雪堆。"),
                    isOn: $preferences.christmasSnow
                )

                rowDivider

                // Bar Topper picker (Snowman / Santa Hat / Pine Tree / Custom Drawing)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.t("Command bar topper", "輸入框上方掛件", "输入框上方挂件"))
                                .font(.system(size: 13.5, weight: .medium))
                            Text(s.t("Place a little snowman, Santa hat, tree, or your own hand-drawn sticker on the bar.", "在輸入框與語音浮窗上方放置小雪人、聖誕帽、小聖誕樹或自己畫的貼紙。", "在输入框与语音浮窗上方放置小雪人、圣诞帽、小圣诞树或自己画的贴纸。"))
                                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Topper", selection: $preferences.barTopper) {
                            Text(s.t("None", "無", "无")).tag(BarTopperStyle.none)
                            Text(s.t("Snowman ⛄", "小雪人 ⛄", "小雪人 ⛄")).tag(BarTopperStyle.snowman)
                            Text(s.t("Santa Hat 🎅", "聖誕帽 🎅", "圣诞帽 🎅")).tag(BarTopperStyle.santaHat)
                            Text(s.t("Pine Tree 🎄", "小聖誕樹 🎄", "小圣诞树 🎄")).tag(BarTopperStyle.pineTree)
                            Text(s.t("Custom DIY 🎨", "自己畫的圖片 🎨", "自己画的图片 🎨")).tag(BarTopperStyle.customDrawing)
                        }
                        .labelsHidden()
                        .frame(width: 156)
                    }

                    HStack(spacing: 10) {
                        Button(showDiyPad
                               ? s.t("Hide drawing pad", "收起畫板", "收起画板")
                               : s.t("Open DIY drawing pad 🎨", "打開手繪 / 圖片貼紙畫板 🎨", "打开手绘 / 图片贴纸画板 🎨")) {
                            showDiyPad.toggle()
                        }
                        .controlSize(.small)

                        if preferences.barTopper != .none {
                            BarTopperView(
                                style: preferences.barTopper,
                                customImage: NSImage(contentsOf: AppPreferencesStore.customStickerURL),
                                scale: 0.72
                            )
                        }
                        Spacer()
                    }

                    if showDiyPad || preferences.barTopper == .customDrawing {
                        Divider().overlay(lineColor)
                        MacDiyDrawingPad(strings: s) {
                            preferences.barTopper = .customDrawing
                            NotificationCenter.default.post(name: .blinkDiveAppearanceChanged, object: nil)
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            }

            // SHORTCUTS
            sectionHeading(s.t("Shortcuts", "快捷鍵", "快捷键"))
            SettingsGroup {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(s.t("Toggle command bar", "喚起 / 隱藏輸入框", "唤起 / 隐藏输入框"))
                            .font(.system(size: 13.5))
                        Spacer()
                        Text(preferences.shortcutBinding.displaySymbols)
                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.primary)
                        Button(isRecordingShortcut
                               ? s.t("Press keys…", "請按快捷鍵…", "请按快捷键…")
                               : s.t("Record", "錄製", "录制")) {
                            if isRecordingShortcut { stopShortcutRecording() }
                            else { startShortcutRecording() }
                        }
                        .controlSize(.small)
                    }
                    HStack(spacing: 8) {
                        Button(s.t("Skydive (⌃ Space)", "Skydive 預設 (⌃ Space)", "Skydive 默认 (⌃ Space)")) {
                            stopShortcutRecording()
                            preferences.shortcutBinding = .skydiveDefault
                            shortcutStatus = s.t(
                                "Applied Skydive default (⌃ Space). Change anytime if it conflicts with ChatGPT.",
                                "已套用 Skydive 預設（⌃ Space），若與 ChatGPT 衝突可隨時更換。",
                                "已应用 Skydive 默认（⌃ Space），若与 ChatGPT 冲突可随时更换。"
                            )
                        }
                        .controlSize(.small)
                        Button(s.t("BlinkDive (⌃ ⌥ Space)", "BlinkDive 預設 (⌃ ⌥ Space)", "BlinkDive 默认 (⌃ ⌥ Space)")) {
                            stopShortcutRecording()
                            preferences.shortcutBinding = .blinkDiveDefault
                            shortcutStatus = s.t(
                                "Applied BlinkDive default (⌃ ⌥ Space).",
                                "已套用 BlinkDive 預設（⌃ ⌥ Space）。",
                                "已应用 BlinkDive 默认（⌃ ⌥ Space）。"
                            )
                        }
                        .controlSize(.small)
                        Button(s.t("Import from ChatGPT", "從 ChatGPT 匯入", "从 ChatGPT 导入")) {
                            stopShortcutRecording()
                            AppPreferencesStore().allowChatGPTShortcutImport = true
                            let imported = ChatGPTShortcutImporter.importIfPermitted()
                            if imported.found, let binding = imported.binding {
                                preferences.shortcutBinding = binding
                                shortcutStatus = s.t(
                                    "Imported \(binding.displaySymbols) from ChatGPT settings.",
                                    "已從 ChatGPT 設定匯入 \(binding.displaySymbols)。",
                                    "已从 ChatGPT 设置导入 \(binding.displaySymbols)。"
                                )
                            } else {
                                shortcutStatus = s.t(
                                    "No exported ChatGPT shortcut found locally. Use Skydive default (⌃ Space) or record your own.",
                                    "找不到可匯入的 ChatGPT 快捷鍵設定檔。請套用 Skydive 預設（⌃ Space）或自行錄製。",
                                    "未找到可导入的 ChatGPT 快捷键配置文件。请应用 Skydive 默认（⌃ Space）或自行录制。"
                                )
                            }
                        }
                        .controlSize(.small)
                    }
                    if !shortcutStatus.isEmpty {
                        Text(shortcutStatus)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                rowDivider
                shortcutRow(s.t("Start or stop voice", "開始 / 停止語音", "开始 / 停止语音"), keys: "⌘ D")
                rowDivider
                shortcutRow(s.t("Confirm previewed action", "確認預覽動作", "确认预览动作"), keys: "⌘ Return")
                rowDivider
                shortcutRow(s.t("Stop immediately", "立即停止", "立即停止"), keys: "Esc")
            }

            // BEHAVIOR & STARTUP
            sectionHeading(s.t("Behavior & Startup", "行為與啟動", "行为与启动"))
            SettingsGroup {
                rowToggle(
                    title: s.t("Launch at login", "開機自動啟動", "开机自动启动"),
                    desc: preferences.launchAtLoginError.isEmpty
                        ? s.t("Start BlinkDive quietly in the menu bar when you sign in.", "登入 macOS 時自動在上方選單列待命。", "登录 macOS 时自动在顶部菜单栏待命。")
                        : preferences.launchAtLoginError,
                    isOn: $preferences.launchAtLogin
                )
                rowDivider
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Always ready in menu bar", "關閉視窗時常駐選單列", "关闭窗口时常驻菜单栏"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Closing windows hides BlinkDive instead of quitting. Use the menu bar icon → Quit to exit.", "關閉視窗只會隱藏至選單列；請從上方選單列點擊「結束」真正退出。", "关闭窗口只会隐藏到菜单栏；请从顶部菜单栏点击“退出”真正退出。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(s.t("Quit BlinkDive", "結束 BlinkDive", "退出 BlinkDive")) {
                        NSApp.terminate(nil)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
            }

            // SOFTWARE UPDATES
            sectionHeading(s.t("Software updates", "軟體更新", "软件更新"))
            SettingsGroup {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BlinkDive v\(AppUpdater.currentVersion().description)")
                            .font(.system(size: 13.5, weight: .medium))
                        Text(preferences.updateStatusText.isEmpty
                             ? s.t("Checks official GitHub Releases (never preview tags).", "僅檢查正式 GitHub Releases（絕不偵測預覽版 tag）。", "仅检查正式 GitHub Releases（绝不检测预览版 tag）。")
                             : preferences.updateStatusText)
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(s.t("Check for updates", "檢查更新", "检查更新")) {
                        preferences.onCheckUpdates?()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(preferences.updateCheckBusy)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                rowDivider
                rowToggle(
                    title: s.t("Check on launch", "啟動時自動檢查更新", "启动时自动检查更新"),
                    desc: s.t("Notify you when a new stable release is available and offer one-click install.", "有新的穩定版本時通知並支援一鍵下載安裝。", "有新的稳定版本时通知并支持一键下载安装。"),
                    isOn: $preferences.checkUpdatesOnLaunch
                )
            }
        }
    }

    private func startShortcutRecording() {
        stopShortcutRecording()
        isRecordingShortcut = true
        preferences.onShortcutRecordingChanged?(true)
        shortcutStatus = s.t(
            "Press a modifier (⌃/⌥/⇧/⌘) + key. Press Esc to cancel.",
            "請按住修飾鍵（⌃/⌥/⇧/⌘）搭配按鍵，按 Esc 取消。",
            "请按住修饰键（⌃/⌥/⇧/⌘）搭配按键，按 Esc 取消。"
        )
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopShortcutRecording()
                shortcutStatus = s.t("Recording cancelled.", "已取消錄製。", "已取消录制。")
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            var mods: ShortcutModifiers = []
            if flags.contains(.control) { mods.insert(.control) }
            if flags.contains(.option) { mods.insert(.option) }
            if flags.contains(.shift) { mods.insert(.shift) }
            if flags.contains(.command) { mods.insert(.command) }
            guard !mods.isEmpty, let keyName = ShortcutBinding.keyName(forKeyCode: event.keyCode) else {
                shortcutStatus = s.t(
                    "Hold ⌃, ⌥, ⇧, or ⌘ and press a letter, digit, Space, or F-key.",
                    "請按住 ⌃、⌥、⇧ 或 ⌘ 再按英數鍵、空白鍵或 F1-F12。",
                    "请按住 ⌃、⌥、⇧ 或 ⌘ 再按字母数字、空格或 F1-F12。"
                )
                return nil
            }
            let candidate = ShortcutBinding(modifiers: mods, key: keyName, source: "custom")
            guard candidate.isValid else {
                shortcutStatus = s.t(
                    "That system shortcut is reserved. Try another combination.",
                    "這個系統快捷鍵已被保留，請改用其他組合。",
                    "该系统快捷键已被保留，请换用其他组合。"
                )
                return nil
            }
            preferences.shortcutBinding = candidate
            stopShortcutRecording()
            shortcutStatus = s.t(
                "Shortcut updated to \(candidate.displaySymbols).",
                "已將快捷鍵更新為 \(candidate.displaySymbols)。",
                "已将快捷键更新为 \(candidate.displaySymbols)。"
            )
            return nil
        }
    }

    private func stopShortcutRecording() {
        if let mon = shortcutMonitor {
            NSEvent.removeMonitor(mon)
            shortcutMonitor = nil
        }
        if isRecordingShortcut {
            isRecordingShortcut = false
            preferences.onShortcutRecordingChanged?(false)
        }
    }

    private func shortcutRow(_ label: String, keys: String) -> some View {
        HStack {
            Text(label).font(.system(size: 13.5))
            Spacer()
            Text(keys)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    // MARK: - 1. VOICE & CONTROL

    private var voicePage: some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                title: s.t("Voice & control", "語音與控制", "语音与控制"),
                subtitle: s.t("Speech recognition, safety confirmations, and live voice mode.", "語音辨識語言、安全確認與即時語音模式。", "语音识别语言、安全确认与实时语音模式。")
            )

            sectionHeading(s.t("Execution safety", "執行安全", "执行安全"), topMargin: 0)
            SettingsGroup {
                rowToggle(
                    title: s.t("Confirm before running", "執行前確認", "执行前确认"),
                    desc: s.t("Highlight the target first and wait for ⌘Return. Turn off for instant voice actions.", "先高亮目標等待確認；關閉後可直接即時執行一般指令。", "先高亮目标等待确认；关闭后可直接实时执行常规指令。"),
                    isOn: $preferences.confirmBeforeRunning
                )
                rowDivider
                rowToggle(
                    title: s.t("Guide mode (highlight only)", "引導模式（僅高亮提示）", "引导模式（仅高亮提示）"),
                    desc: s.t("Marks targets visually without clicking, typing, or scrolling.", "僅標示元素位置，不實際點擊、輸入或捲動。", "仅标示元素位置，不实际点击、输入或滚动。"),
                    isOn: $preferences.guideMode
                )
                rowDivider
                rowToggle(
                    title: s.t("Speak replies aloud", "語音朗讀回覆", "语音朗读回复"),
                    desc: s.t("Read short AI answers aloud while using voice mode.", "使用語音模式時朗讀簡短 AI 回覆。", "使用语音模式时朗读简短 AI 回复。"),
                    isOn: $preferences.repliesEnabled
                )
                rowDivider
                rowToggle(
                    title: s.t("Act while speaking", "邊說邊做", "边说边做"),
                    desc: s.t("Start a finished command while you are still talking, for example opening Chrome as soon as “Open Chrome” is clear, or before you finish “then open apple.com”. Speaking again steers the current action.", "指令一清楚就開始做，例如聽到「打開 Chrome」就先打開，不必等整句結束。中途再說一句會立刻改做新指令。", "指令一清楚就开始做，例如听到“打开 Chrome”就先打开，不必等整句结束。中途再说一句会立刻改做新指令。"),
                    isOn: $preferences.actWhileSpeaking
                )
                rowDivider
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Mouse & action speed", "滑鼠與操作速度", "鼠标与操作速度"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Choose how smoothly the pointer glides before clicking.", "選擇游標移動到目標點擊前的滑動節奏。", "选择光标移动到目标点击前的滑动节奏。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Action speed", selection: $preferences.actionSpeed) {
                        Text(s.t("Deliberate", "沉穩易讀", "沉稳易读")).tag(ActionSpeed.deliberate)
                        Text(s.t("Balanced", "平衡", "平衡")).tag(ActionSpeed.balanced)
                        Text(s.t("Fast", "快速", "快速")).tag(ActionSpeed.fast)
                    }
                    .labelsHidden()
                    .frame(width: 156)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                rowDivider
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Keep focus in BlinkDive", "保持焦點在 BlinkDive", "保持焦点在 BlinkDive"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Control whether focus stays in the command bar while replying.", "設定回覆時是否將焦點留在浮動輸入列。", "设置回复时是否将焦点留在浮动输入栏。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Focus", selection: $preferences.keepFocusMode) {
                        Text(s.t("Automatic", "自動", "自动")).tag(KeepFocusMode.automatic)
                        Text(s.t("Always", "留在輸入列", "留在输入栏")).tag(KeepFocusMode.always)
                        Text(s.t("Return to app", "回到原應用程式", "返回原应用")).tag(KeepFocusMode.never)
                    }
                    .labelsHidden()
                    .frame(width: 156)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
            }

            sectionHeading(s.t("Computer Use control", "Computer Use 控制體驗", "Computer Use 控制体验"))
            SettingsGroup {
                rowToggle(
                    title: s.t("Screen-edge sky-blue glow", "螢幕邊框淺藍光", "屏幕边框浅蓝光"),
                    desc: s.t("Show a soft blue glow around the screen while launching or controlling, and amber when paused.", "啟動或控制時在螢幕邊框顯示柔和淺藍光，暫停接管時轉為琥珀色。", "启动或控制时在屏幕边框显示柔和浅蓝光，暂停接管时转为琥珀色。"),
                    isOn: $preferences.screenEdgeGlow
                )
                rowDivider
                rowToggle(
                    title: s.t("Hide real cursor while AI controls", "AI 操作時隱藏實體滑鼠", "AI 操作时隐藏真实鼠标"),
                    desc: s.t("Temporarily hide your OS cursor and show the rounded AI pointer instead. Always restored on pause or exit.", "AI 操作期間暫時隱藏系統滑鼠，改顯示圓潤專屬小滑鼠；暫停或退出時立即恢復。", "AI 操作期间暂时隐藏系统鼠标，改显示圆润专属小鼠标；暂停或退出时立即恢复。"),
                    isOn: $preferences.hideUserCursor
                )
                rowDivider
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Pause & take over key", "暫停並接管按鍵", "暂停并接管按键"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Single press pauses AI and returns your mouse (no chord needed). Press Esc to exit.", "單鍵即可立即暫停並歸還滑鼠（無需組合鍵）；按 Esc 退出。", "单键即可立即暂停并归还鼠标（无需组合键）；按 Esc 退出。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Pause key", selection: $preferences.pauseKey) {
                        ForEach(PauseKeyOption.allCases) { option in
                            Text(option.displayLabel).tag(option)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 156)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                rowDivider
                rowToggle(
                    title: s.t("Watch screen locally while paused", "暫停期間背景辨識畫面", "暂停期间后台识别屏幕"),
                    desc: s.t("Observe window switches and visible text locally (never passwords) so AI resumes seamlessly without asking.", "在暫停由你操作時於本機辨識視窗切換與可見文字（跳過密碼欄），繼續時無縫銜接。", "在暂停由你操作时于本地识别窗口切换与可见文字（跳过密码框），继续时无缝衔接。"),
                    isOn: $preferences.observeWhilePaused
                )
            }

            sectionHeading(s.t("Personalization & memory", "個人化與記憶", "个性化与记忆"))
            SettingsGroup {
                VStack(alignment: .leading, spacing: 8) {
                    Text(s.t("Custom instructions", "自訂指令", "自定义指令"))
                        .font(.system(size: 13.5, weight: .medium))
                    Text(s.t("Extra guidance included when planning desktop actions and answers.", "規劃桌面操作與回答時附加的個人偏好說明。", "规划桌面操作与回答时附加的个人偏好说明。"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    TextEditor(text: $preferences.customInstructions)
                        .font(.system(size: 12.5))
                        .frame(minHeight: 62, maxHeight: 110)
                        .padding(4)
                        .background(colorScheme == .dark ? SettingsTheme.fieldDark : SettingsTheme.fieldLight,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(lineColor, lineWidth: 1))
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                rowDivider
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Conversation memory", "本機對話記憶", "本地对话记忆"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(memoryClearedMessage.isEmpty
                             ? s.t("Clear short-term follow-up context kept locally in memory.", "清除僅保留於本機記憶體中的短期追問上下文。", "清除仅保留在本地内存中的短期追问上下文。")
                             : memoryClearedMessage)
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(s.t("Reset memory", "重設記憶", "重置记忆")) {
                        session.resetLocalMemory()
                        memoryClearedMessage = s.t("Local conversation memory cleared.", "已清除本機對話記憶。", "已清除本地对话记忆。")
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                rowDivider
                rowToggle(title: s.t("Learn from tasks", "從任務學習", "从任务学习"),
                          desc: s.t("Keep local outcome fingerprints. Future plans still check the screen.",
                                    "在本機保留結果指紋。下次規劃仍需檢查畫面。", "在本地保留结果指纹。下次规划仍需检查画面。"),
                          isOn: $preferences.experienceLearning)
                rowDivider
                HStack {
                    Text(s.t("Task experience", "任務經驗", "任务经验")).font(.system(size: 13.5, weight: .medium))
                    Spacer()
                    Button(s.t("Export .bdive", "匯出 .bdive", "导出 .bdive")) { exportExperience() }.controlSize(.small)
                    Button(s.t("Import .bdive", "匯入 .bdive", "导入 .bdive")) { importExperience() }.controlSize(.small)
                    Button(s.t("Clear", "清除", "清除")) {
                        let alert = NSAlert()
                        alert.messageText = s.t("Clear learned experience?", "清除學習經驗？", "清除学习经验？")
                        alert.addButton(withTitle: s.t("Cancel", "取消", "取消"))
                        alert.addButton(withTitle: s.t("Clear", "清除", "清除"))
                        if alert.runModal() == .alertSecondButtonReturn { DesktopExperience.shared.clear() }
                    }.controlSize(.small)
                }.padding(.horizontal, 20).padding(.vertical, 14)
            }

            sectionHeading(s.t("Live voice engine", "即時語音引擎", "实时语音引擎"))
            SettingsGroup {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Speech recognition language", "語音辨識語言", "语音识别语言")).font(.system(size: 13.5, weight: .medium))
                        Text(s.t("Language heard by BlinkDive Live.", "BlinkDive Live 語音辨識使用的語言。", "BlinkDive Live 语音识别使用的语言。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Speech language", selection: $speechLanguage) {
                        Text(s.t("Auto (System)", "自動（系統）", "自动（系统）")).tag("auto")
                        Text("English (US)").tag("en-US")
                        Text("中文（繁體）").tag("zh-Hant-TW")
                        Text("中文（简体）").tag("zh-Hans-CN")
                    }
                    .labelsHidden()
                    .frame(minWidth: 180, idealWidth: 200)
                    .onChange(of: speechLanguage) { _, next in
                        UserDefaults.standard.set(next, forKey: "SpeechLanguage")
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)

                rowDivider

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.t("Voice mode", "語音模式", "语音模式")).font(.system(size: 13.5, weight: .medium))
                        Text(s.t("BlinkDive Live stays on-device first. Codex voice can refine the transcript after you opt in.", "BlinkDive Live 優先本機辨識；同意後可用 Codex 語音做第二路校正。", "BlinkDive Live 优先本地识别；同意后可用 Codex 语音做第二路校正。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Live", selection: $preferences.liveVoice) {
                        ForEach(LiveVoice.allCases) { voice in
                            Text(voice.title).tag(voice)
                        }
                    }
                    .labelsHidden()
                    .frame(minWidth: 180, idealWidth: 200)
                    .onChange(of: preferences.liveVoice) { _, voice in
                        if voice == .gemini, session.geminiKey.isEmpty {
                            session.geminiKey = KeychainStore.loadGeminiKey()
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)

                rowDivider
                rowToggle(
                    title: s.t("Codex voice in BlinkDive Live", "在 BlinkDive Live 接入 Codex 語音", "在 BlinkDive Live 接入 Codex 语音"),
                    desc: s.t("Local recognition still starts actions immediately. After you finish a phrase, ChatGPT transcribes the same audio for a more accurate second pass. Requires ChatGPT sign-in and a privacy confirmation.", "本機辨識仍會立刻開始動作；一句話說完後再用 ChatGPT 校正聽寫。需要登入 ChatGPT 並確認隱私聲明。", "本地识别仍会立刻开始动作；一句话说完后再用 ChatGPT 校正听写。需要登录 ChatGPT 并确认隐私声明。"),
                    isOn: Binding(
                        get: { preferences.codexVoiceAssist },
                        set: { enabled in
                            if enabled {
                                showCodexVoicePrivacy = true
                            } else {
                                preferences.codexVoiceAssist = false
                                CodexPrivacy.revokeVoiceConsent()
                            }
                        }
                    )
                )

                if preferences.liveVoice == .gemini {
                    rowDivider
                    VStack(alignment: .leading, spacing: 8) {
                        SecureField("Gemini API key", text: $session.geminiKey)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: session.geminiKey) { _, key in
                                KeychainStore.saveGeminiKey(key)
                            }
                        Toggle(s.t("Share screen context with Gemini", "與 Gemini 共享畫面摘要", "与 Gemini 共享画面摘要"), isOn: $preferences.geminiScreenVideo)
                            .toggleStyle(.switch)
                        Text(s.t("Stored in the macOS Keychain.", "安全加密儲存於 macOS 鑰匙圈。", "安全加密存储于 macOS 钥匙串。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 16)
                }
            }
        }
    }

    // MARK: - 2. MODELS (Unified Active Model Banner + ChatGPT + InstaBox + API)

    private var savedAPI: ModelAPI {
        ModelAPI(rawValue: defaults.string(forKey: "PlannerAPI") ?? "") ?? .chat
    }

    private var modelsPage: some View {
        let canConfigure = selectedAPI != nil || session.planner != nil
        let canDisconnect = session.planner?.usesManagedAccount == true ||
            (selectedAPI == savedAPI && (session.planner != nil || requiresKey))
        let signedInChatGPT = session.planner?.usesChatGPT == true
        let codexConsented = CodexPrivacy.hasCredentialConsent()

        return VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                title: s.t("Models", "AI 模型", "AI 模型"),
                subtitle: s.t("One active model drives voice and screen control. Switch anytime.", "單一啟用模型驅動語音與桌面操作，可隨時切換。", "单一启用模型驱动语音与桌面操作，可随时切换。")
            )

            SettingsGroup {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(s.t("Privacy for Codex and ChatGPT", "Codex 與 ChatGPT 隱私", "Codex 与 ChatGPT 隐私"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Text(codexConsented
                             ? s.t("Allowed", "已授權", "已授权")
                             : s.t("Off", "未授權", "未授权"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(codexConsented ? SettingsTheme.liveEmerald : Color.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background((codexConsented ? SettingsTheme.liveEmerald : Color.secondary).opacity(0.14), in: Capsule())
                    }
                    Text(s.t("BlinkDive may read a Codex login already on this Mac only after you opt in. Tokens stay in the Keychain and are never uploaded to BlinkDive. Used only for ChatGPT login and Codex voice.", "BlinkDive 只會在你同意後讀取這台 Mac 上的 Codex 登入。權杖僅保存在鑰匙圈，絕不上傳至 BlinkDive，僅用於 ChatGPT 登入與 Codex 語音。", "BlinkDive 只会在你同意后读取这台 Mac 上的 Codex 登录。凭证仅保存在钥匙串，绝不上传到 BlinkDive，仅用于 ChatGPT 登录与 Codex 语音。"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        if CodexPrivacy.codexAuthFileExists() && !codexConsented {
                            Button(s.t("Use Codex login on this Mac…", "使用這台 Mac 上的 Codex 登入…", "使用这台 Mac 上的 Codex 登录…")) {
                                pendingCodexPrivacyAction = "import"
                                showCodexPrivacy = true
                            }
                            .controlSize(.small)
                        }
                        if codexConsented {
                            Button(s.t("Revoke consent", "撤銷授權", "撤销授权")) {
                                CodexPrivacy.revokeCredentialConsent()
                                CodexPrivacy.revokeVoiceConsent()
                                preferences.codexVoiceAssist = false
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .padding(.bottom, 16)

            // Active Model Single-Source Banner (Exact match to Windows Active Model card)
            SettingsGroup {
                HStack(spacing: 10) {
                    Circle()
                        .fill(session.planner != nil ? SettingsTheme.liveEmerald : Color.secondary.opacity(0.4))
                        .frame(width: 7.5, height: 7.5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.planner?.model ?? s.t("No model connected", "尚未連接模型", "尚未连接模型"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(session.planner != nil
                             ? s.t("Active model ready for natural-language control.", "目前啟用中，支援自然語言多步驟操作。", "当前已启用，支持自然语言多步骤操作。")
                             : s.t("Choose ChatGPT, InstaBox GPU, or an API provider below.", "在下方選擇 ChatGPT、InstaBox GPU 或自訂 API。", "在下方选择 ChatGPT、InstaBox GPU 或自定义 API。"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if session.planner != nil {
                        Button(s.t("Test", "測試", "测试"), action: onTestModel)
                            .disabled(hasUnappliedModelChanges)
                    }
                    if canDisconnect {
                        Button(s.t("Disconnect", "斷開", "断开"), role: .destructive) { disableModelSettings() }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }

            sectionHeading(s.t("Direct connections", "快速連接", "快速连接"))
            SettingsGroup {
                // ChatGPT OAuth Row
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ChatGPT").font(.system(size: 13.5, weight: .medium))
                            Text(signedInChatGPT
                                 ? (chatGPTAccountEmail.isEmpty ? "Direct OAuth session stored in Keychain." : "Signed in as \(chatGPTAccountEmail)")
                                 : s.t("Direct OAuth sign-in with your ChatGPT account.", "直接使用瀏覽器登入 ChatGPT 帳號（免 Codex CLI）。", "直接使用浏览器登录 ChatGPT 账号（免 Codex CLI）。"))
                                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            if signedInChatGPT { disableModelSettings() } else { startChatGPTSignIn() }
                        } label: {
                            Text(signedInChatGPT ? s.t("Sign out", "登出", "退出") : s.t("Sign in", "登入", "登录"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(signedInChatGPT ? Color.primary : primaryFg)
                                .padding(.horizontal, 14).padding(.vertical, 6)
                                .background(signedInChatGPT ? Color.secondary.opacity(0.15) : primaryBg,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    if let planner = session.planner, planner.usesChatGPT {
                        HStack {
                            Text(s.t("ChatGPT model", "選擇模型", "选择模型")).font(.system(size: 12.5)).foregroundStyle(.secondary)
                            Spacer()
                            Picker("ChatGPT model", selection: Binding(
                                get: { planner.model },
                                set: { selectChatGPTModel($0) }
                            )) {
                                ForEach(chatGPTModels, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 210)
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }

            sectionHeading("InstaBox")
            SettingsGroup {
                instaBoxPanel
            }

            sectionHeading(s.t("API & Local Providers", "自訂 API 與本機模型", "自定义 API 与本地模型"))
            SettingsGroup {
                VStack(alignment: .leading, spacing: 11) {
                    if let planner = session.planner, planner.usesCodex {
                        Picker("Codex model", selection: Binding(
                            get: { planner.model },
                            set: { selectCodexModel($0) }
                        )) {
                            ForEach(session.codexModels, id: \.self) { Text($0).tag($0) }
                        }
                    } else {
                        Picker(s.t("Provider", "服務商", "服务商"), selection: $selectedAPI) {
                            if session.planner == nil {
                                Text("Codex CLI").tag(Optional<ModelAPI>.none)
                            }
                            ForEach(ModelAPI.allCases, id: \.self) { api in
                                Text(api.title).tag(Optional(api))
                            }
                        }
                        .onChange(of: selectedAPI) { _, newValue in
                            if newValue == savedAPI, let savedModel = defaults.string(forKey: "PlannerModel") {
                                endpoint = ModelSettings.savedEndpoint(defaults)
                                modelName = savedModel
                            } else {
                                endpoint = newValue?.defaultEndpoint ?? ""
                                modelName = newValue == .jev ? "jev-1.14.0" : (newValue == .laya ? "convaiinnovations/laya" : "")
                            }
                            apiKey = ""
                            planUnmatched = false
                        }
                        if let selectedAPI {
                            apiFields(for: selectedAPI)
                        } else {
                            Button("Connect Codex CLI") {
                                pendingCodexPrivacyAction = "cli"
                                showCodexPrivacy = true
                            }
                        }
                    }

                    if canConfigure {
                        Toggle(s.t("Send unmatched commands to the model", "未命中本機規則時交由 AI 規劃", "未命中本地规则时交由 AI 规划"), isOn: $planUnmatched)
                            .toggleStyle(.switch)
                        HStack(spacing: 10) {
                            if selectedAPI != nil {
                                Button {
                                    applyModelSettings()
                                } label: {
                                    Text(s.t("Apply & connect", "套用並連接", "应用并连接"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(primaryFg)
                                        .padding(.horizontal, 14).padding(.vertical, 6)
                                        .background(primaryBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 18)
            }
        }
        .disabled(codexTask != nil)
        .onAppear {
            if let data = KeychainStore.loadChatGPTSession(),
               let s = try? JSONDecoder().decode(ChatGPTSession.self, from: data) {
                if let email = s.email { chatGPTAccountEmail = email }
                if session.planner?.usesChatGPT == true {
                    let refreshClient = ChatGPTClient(session: s) { updated in
                        if let encoded = try? JSONEncoder().encode(updated) {
                            KeychainStore.saveChatGPTSession(encoded)
                        }
                    }
                    Task {
                        let live = await refreshClient.fetchAvailableModels()
                        await MainActor.run {
                            if !live.isEmpty {
                                chatGPTModels = live
                                if let current = session.planner, current.usesChatGPT,
                                   !live.contains(where: { $0.caseInsensitiveCompare(current.model) == .orderedSame }) {
                                    selectChatGPTModel(live[0])
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func apiFields(for api: ModelAPI) -> some View {
        if api != .jev {
            TextField("Endpoint URL", text: $endpoint)
                .textFieldStyle(.roundedBorder)
                .onChange(of: endpoint) { _, _ in
                    apiKey = ""
                    planUnmatched = false
                }
        }
        TextField("Model ID", text: $modelName)
            .textFieldStyle(.roundedBorder)
        SecureField(
            api == .jev ? "TypeSafe API key" :
                (api == savedAPI && requiresKey && session.planner == nil ? "Re-enter API key" : "API Key (optional · Keychain)"),
            text: $apiKey
        )
        .textFieldStyle(.roundedBorder)
    }

    // MARK: - 3. CONNECTIONS

    private var connectionsPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                title: s.t("Connections", "連線與整合", "连接与集成"),
                subtitle: s.t("External coding agents and MCP integrations.", "外部程式碼代理與 MCP 桌面控制整合。", "外部代码代理与 MCP 桌面控制集成。")
            )

            sectionHeading("Codex MCP", topMargin: 0)
            SettingsGroup {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Codex MCP server").font(.system(size: 13.5, weight: .medium))
                            Text(s.t("Expose BlinkDive desktop tools to OpenAI Codex.", "讓 OpenAI Codex 透過 MCP 安全檢視並操作桌面。", "让 OpenAI Codex 通过 MCP 安全查看并操作桌面。"))
                                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            startCodex(register: true)
                        } label: {
                            Text(s.t("Add to Codex", "加入 Codex", "添加到 Codex"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(primaryFg)
                                .padding(.horizontal, 14).padding(.vertical, 6)
                                .background(primaryBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(codexTask != nil)
                    }

                    Divider().overlay(lineColor)

                    Text(Self.codexStarterPrompt)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(colorScheme == .dark ? SettingsTheme.fieldDark : SettingsTheme.fieldLight,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(lineColor, lineWidth: 1))

                    HStack(spacing: 10) {
                        Button(s.t("Copy prompt", "複製提示詞", "复制提示词")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Self.codexStarterPrompt, forType: .string)
                            codexPromptStatus = s.t("Copied!", "已複製！", "已复制！")
                        }
                        if !codexPromptStatus.isEmpty {
                            Text(codexPromptStatus).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 18)
            }
        }
    }

    // MARK: - 4. STATUS (Live Auto-Refreshing Accessibility & Screen Recording Diagnostics!)

    private var statusPage: some View {
        let fails = diagItems.filter { $0.severity == .fail }.count
        let warns = diagItems.filter { $0.severity == .warn }.count
        let summaryColor: Color = fails > 0 ? DiagSeverity.fail.color : warns > 0 ? DiagSeverity.warn.color : DiagSeverity.ok.color
        let summaryTitle = fails > 0
            ? s.t("\(fails) permission\(fails == 1 ? "" : "s") required", "尚有 \(fails) 項權限待開啟", "尚有 \(fails) 项权限待开启")
            : warns > 0
                ? s.t("Ready · \(warns) optional item\(warns == 1 ? "" : "s")", "就緒 · \(warns) 項可選項目", "就绪 · \(warns) 项可选项")
                : s.t("All systems ready", "全部系統就緒", "全部系统就绪")

        return VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                title: s.t("System status", "系統狀態", "系统状态"),
                subtitle: s.t("Live permissions, app discovery, and model health (auto-refreshes).", "即時權限偵測、應用程式掃描與模型連線狀態（自動即時重新整理）。", "实时权限检测、应用扫描与模型连接状态（自动实时刷新）。")
            )

            SettingsGroup {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Circle().fill(summaryColor).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(summaryTitle).font(.system(size: 14.5, weight: .semibold))
                            Text(diagCheckedAt.isEmpty
                                 ? s.t("Checking macOS permissions…", "正在檢查 macOS 權限…", "正在检查 macOS 权限…")
                                 : s.t("Live check · updated \(diagCheckedAt)", "即時偵測 · 更新於 \(diagCheckedAt)", "实时检测 · 更新于 \(diagCheckedAt)"))
                                .font(.system(size: 12.5)).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    HStack(spacing: 10) {
                        Button(s.t("Reveal .app", "在 Finder 顯示", "在 Finder 显示")) {
                            Desktop.revealAppInFinder()
                        }
                        Button(s.t("Relaunch", "重新啟動", "重启应用")) {
                            Desktop.relaunchApp()
                        }
                        Button(s.t("Re-check", "重新檢查", "重新检查")) {
                            runDiagnostics()
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .padding(.bottom, 16)

            // ONE clean grouped list of diagnostics (exact match to Windows DiagnosticListGroup)
            SettingsGroup {
                ForEach(Array(diagItems.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 { rowDivider }
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.system(size: 13.5, weight: .medium))
                            Text(item.detail)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 10)
                        HStack(spacing: 6) {
                            Circle().fill(item.severity.color).frame(width: 6.5, height: 6.5)
                            Text(item.status).font(.system(size: 12)).foregroundStyle(.secondary)
                            if let actionLabel = item.actionLabel, let actionKey = item.actionKey {
                                Button(actionLabel) { handleDiagAction(actionKey) }
                                    .controlSize(.small)
                                    .padding(.leading, 4)
                            }
                            if let secLabel = item.secondaryLabel, let secKey = item.secondaryKey {
                                Button(secLabel) { handleDiagAction(secKey) }
                                    .controlSize(.small)
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                }
            }
        }
    }

    private func runDiagnostics() {
        var rows = [MacDiagItem]()

        // 1. Authoritative live Accessibility check (uncached TCC + real AX probe)
        let axOK = Desktop.isAccessibilityTrusted()
        rows.append(MacDiagItem(
            id: "ax",
            icon: "hand.point.up.left",
            title: s.t("Accessibility permission", "輔助使用（無障礙）權限", "辅助功能（无障碍）权限"),
            detail: axOK
                ? s.t("Granted & verified live. BlinkDive can read controls, click, type, and send shortcuts.",
                      "已授權並通過即時驗證。BlinkDive 可讀取元件並執行點擊與輸入。",
                      "已授权并通过实时验证。BlinkDive 可读取控件并执行点击与输入。")
                : s.t("Not granted for this build. In System Settings → Accessibility, remove (−) any old BlinkDive entry, add (+) this BlinkDive.app, then click Relaunch.",
                      "目前版本尚未取得權限：在「輔助使用」先選舊 BlinkDive 點「−」移除，再點「+」加入此 BlinkDive.app 後點「重新啟動」。",
                      "当前版本尚未取得权限：在「辅助功能」先选旧 BlinkDive 点「−」移除，再点「+」添加此 BlinkDive.app 后点「重启应用」。"),
            status: axOK ? s.t("Ready", "就緒", "就绪") : s.t("Action required", "需要授權", "需要授权"),
            severity: axOK ? .ok : .fail,
            actionLabel: axOK ? nil : s.t("Open Settings", "開啟設定", "打开设置"),
            actionKey: axOK ? nil : "privacy_ax",
            secondaryLabel: axOK ? nil : s.t("Relaunch", "重啟", "重启"),
            secondaryKey: axOK ? nil : "relaunch"
        ))

        // 2. Screen Recording permission
        let screenOK = Desktop.isScreenRecordingTrusted()
        rows.append(MacDiagItem(
            id: "screen",
            icon: "rectangle.dashed.badge.record",
            title: s.t("Screen Recording permission", "螢幕錄製權限", "屏幕录制权限"),
            detail: screenOK
                ? s.t("Granted. On-screen OCR and visual grounding are active.",
                      "已授權。本機 OCR 與視覺定位已就緒。",
                      "已授权。本地 OCR 与视觉定位已就绪。")
                : s.t("Not granted. macOS requires relaunching BlinkDive after enabling Screen Recording.",
                      "尚未授權。開啟螢幕錄製權限後需點擊「重啟」讓 macOS 套用新權限。",
                      "尚未授权。开启屏幕录制权限后需点击「重启」让 macOS 应用新权限。"),
            status: screenOK ? s.t("Ready", "就緒", "就绪") : s.t("Action required", "需要授權", "需要授权"),
            severity: screenOK ? .ok : .fail,
            actionLabel: screenOK ? nil : s.t("Open Settings", "開啟設定", "打开设置"),
            actionKey: screenOK ? nil : "privacy_screen",
            secondaryLabel: screenOK ? nil : s.t("Relaunch", "重啟", "重启"),
            secondaryKey: screenOK ? nil : "relaunch"
        ))

        // 3. Microphone
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        rows.append(MacDiagItem(
            id: "mic",
            icon: "mic",
            title: s.t("Microphone permission", "麥克風權限", "麦克风权限"),
            detail: micStatus == .authorized
                ? s.t("Granted. Press ⌘D to dictate hands-free.", "已授權。按 ⌘D 即可即時語音控制。", "已授权。按 ⌘D 即可实时语音控制。")
                : s.t("Allow microphone access for live voice commands.", "允許麥克風權限以使用即時語音指令。", "允许麦克风权限以使用实时语音指令。"),
            status: micStatus == .authorized ? s.t("Ready", "就緒", "就绪") : s.t("Optional", "未請求", "未请求"),
            severity: micStatus == .authorized ? .ok : (micStatus == .notDetermined ? .warn : .fail),
            actionLabel: micStatus == .authorized ? nil : s.t("Open Settings", "開啟設定", "打开设置"),
            actionKey: micStatus == .authorized ? nil : "privacy_mic",
            secondaryLabel: nil,
            secondaryKey: nil
        ))

        // 4. AI Model
        if let planner = session.planner {
            rows.append(MacDiagItem(
                id: "model",
                icon: "cpu",
                title: s.t("AI model & autonomous agent", "AI 模型與自主代理", "AI 模型与自主代理"),
                detail: "Connected: \(planner.model)",
                status: s.t("Connected", "已連接", "已连接"),
                severity: .ok,
                actionLabel: nil, actionKey: nil, secondaryLabel: nil, secondaryKey: nil
            ))
        } else {
            rows.append(MacDiagItem(
                id: "model",
                icon: "cpu",
                title: s.t("AI model & autonomous agent", "AI 模型與自主代理", "AI 模型与自主代理"),
                detail: s.t("Local commands work offline; connect ChatGPT or InstaBox GPU for multi-step AI.", "本機指令離線即可運作；連接 ChatGPT 或 InstaBox GPU 解鎖多步驟 AI。", "本地指令离线即可运行；连接 ChatGPT 或 InstaBox GPU 解锁多步骤 AI。"),
                status: s.t("Not connected", "未連接", "未连接"),
                severity: .warn,
                actionLabel: s.t("Models", "設定模型", "配置模型"),
                actionKey: "open_models",
                secondaryLabel: nil, secondaryKey: nil
            ))
        }

        // 5. App Discovery
        let discoveredApps = Desktop.installedAppNames()
        rows.append(MacDiagItem(
            id: "apps",
            icon: "square.grid.2x2",
            title: s.t("App discovery & OS launcher", "應用程式掃描與啟動器", "应用扫描与启动器"),
            detail: s.t("Discovered \(discoveredApps.count) macOS apps.", "已掃描 \(discoveredApps.count) 個本機應用程式。", "已扫描 \(discoveredApps.count) 个本地应用。"),
            status: discoveredApps.isEmpty ? "Warning" : s.t("Ready", "就緒", "就绪"),
            severity: discoveredApps.isEmpty ? .warn : .ok,
            actionLabel: nil, actionKey: nil, secondaryLabel: nil, secondaryKey: nil
        ))

        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        diagCheckedAt = fmt.string(from: Date())
        diagItems = rows
    }

    private func handleDiagAction(_ key: String) {
        switch key {
        case "privacy_ax":
            let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
            _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        case "privacy_screen":
            _ = CGRequestScreenCaptureAccess()
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        case "privacy_mic":
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        case "relaunch":
            Desktop.relaunchApp()
        case "open_models":
            section = .models
        default:
            break
        }
    }

    private var instaBoxPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("InstaBox").font(.system(size: 14.5, weight: .medium))
                    Text(instaBoxAccount.isEmpty
                         ? s.t("Sign in with the InstaBox CLI or an API key, then pick a running machine.", "用 InstaBox CLI 或 API Key 授權，然後選擇已開啟的虛擬機。", "用 InstaBox CLI 或 API Key 授权，然后选择已开启的虚拟机。")
                         : instaBoxAccount)
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if instaBoxBusy { ProgressView().controlSize(.small) }
                Button(s.t("Refresh", "重新整理", "刷新")) {
                    refreshInstaBox()
                }
                .disabled(instaBoxBusy)
            }

            HStack(spacing: 10) {
                Button(s.t("Install CLI", "安裝 CLI", "安装 CLI")) { installInstaBoxCLI() }
                    .disabled(instaBoxBusy)
                Button(s.t("Sign in", "登入", "登录")) { signInInstaBox() }
                    .disabled(instaBoxBusy)
                Spacer()
            }

            if !instaBoxLoginPrompt.isEmpty {
                Text(instaBoxLoginPrompt)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SecureField(s.t("InstaBox API key (ibk_… · Keychain)", "InstaBox API Key（ibk_… · 鑰匙圈）", "InstaBox API Key（ibk_… · 钥匙串）"), text: $instaBoxKey)
                .textFieldStyle(.roundedBorder)
                .disabled(instaBoxBusy)
                .onChange(of: instaBoxKey) { _, key in KeychainStore.saveInstaBoxKey(key) }

            Text(s.t("Authorize once with the CLI or an API key. BlinkDive then creates the machine, installs the model, opens the tunnel, and connects — no InstaBox console needed.", "用 CLI 或 API Key 授權一次即可。之後由 BlinkDive 建立虛擬機、安裝模型、打開隧道並連接，不必再開 InstaBox 控制台。", "用 CLI 或 API Key 授权一次即可。之后由 BlinkDive 创建虚拟机、安装模型、打开隧道并连接，不必再打开 InstaBox 控制台。"))
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                TextField("8000", text: $instaBoxPort)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 88)
                    .disabled(instaBoxBusy || connection.process != nil)
                    .onChange(of: instaBoxPort) { _, value in
                        defaults.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "InstaBoxPort")
                    }
                Text(s.t("Tunnel port", "隧道連接埠", "隧道端口"))
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer()
                if !connection.machineID.isEmpty {
                    Button(s.t("Disconnect", "斷開連接", "断开连接")) { disconnectInstaBox() }
                        .disabled(instaBoxBusy)
                }
            }

            if instaBoxMachines.isEmpty {
                Text(s.t("No machines loaded yet. Refresh after signing in.", "尚未載入虛擬機。登入後請重新整理。", "尚未加载虚拟机。登录后请刷新。"))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(instaBoxMachines) { machine in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(machine.isRunning ? SettingsTheme.liveEmerald : Color.secondary.opacity(0.4))
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(machine.displayName).font(.system(size: 12.5, weight: .medium))
                                Text([machine.state, machine.gpu, machine.vcpus.isEmpty ? "" : "\(machine.vcpus) vCPU"]
                                    .filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if connection.machineID == machine.id {
                                Text(s.t("Connected", "已連接", "已连接"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(SettingsTheme.liveEmerald)
                            }
                            if machine.isRunning {
                                Button(s.t("Deploy & connect", "部署並連接", "部署并连接")) { deployInstaBox(machine) }
                                    .disabled(instaBoxBusy)
                                if connection.machineID != machine.id {
                                    Button(s.t("Connect", "連接", "连接")) { connectInstaBox(machine) }
                                        .disabled(instaBoxBusy)
                                }
                            } else {
                                Button(s.t("Start", "啟動", "启动")) { startInstaBox(machine) }
                                    .disabled(instaBoxBusy)
                            }
                        }
                        .padding(.vertical, 12)
                        if machine.id != instaBoxMachines.last?.id {
                            Divider().overlay(lineColor)
                        }
                    }
                }
            }

            Divider().overlay(lineColor)
            HStack(spacing: 12) {
                Picker(s.t("Model", "模型", "模型"), selection: $instaBoxModelTier) {
                    Text("Laya + ASR").tag("laya")
                    Text("Laya only").tag("laya-only")
                    Text("Qwen3-VL 8B FP8").tag("qwen3-vl-8b-fp8")
                    Text("Qwen3-VL 4B").tag("qwen3-vl-4b")
                    Text("Qwen3-VL 32B AWQ").tag("qwen3-vl-32b-awq")
                    Text("ASR only").tag("asr-only")
                }
                .frame(maxWidth: 240)
                .disabled(instaBoxBusy)
                Spacer()
                if connection.catalog != nil {
                    Button(s.t("Install selected model", "安裝所選模型", "安装所选模型")) {
                        confirmInstaBoxInstall = true
                    }
                    .disabled(instaBoxBusy)
                    .alert(s.t("Download \(instaBoxModelTier)?", "下載 \(instaBoxModelTier)？", "下载 \(instaBoxModelTier)？"),
                           isPresented: $confirmInstaBoxInstall) {
                        Button(s.t("Cancel", "取消", "取消"), role: .cancel) {}
                        Button(s.t("Install", "安裝", "安装")) { refreshInstaBoxModels(install: instaBoxModelTier) }
                    } message: {
                        Text(s.t("The download uses disk space on the GPU machine. Use Deploy & connect to load it once installed.",
                                 "下載會占用 GPU 主機的磁碟空間。安裝後請按「部署並連接」載入模型。",
                                 "下载会占用 GPU 主机的磁盘空间。安装后请按「部署并连接」加载模型。"))
                    }
                }
            }
            if let catalog = connection.catalog {
                instaBoxModelList(catalog)
            }
            HStack(spacing: 12) {
                TextField(s.t("New machine name", "新虛擬機名稱", "新虚拟机名称"), text: $instaBoxCreateName)
                    .textFieldStyle(.roundedBorder)
                Picker("GPU", selection: $instaBoxCreateTemplate) {
                    Text("NVIDIA L4").tag("l4")
                    Text("NVIDIA H100").tag("h100")
                    Text("RTX PRO 6000").tag("pro6000")
                    Text("NVIDIA A100").tag("a100")
                    Text("RTX 5090").tag("rtx5090")
                    Text("RTX 4090").tag("rtx4090")
                    Text("Tesla T4").tag("t4")
                }.frame(width: 180)
            }
            .disabled(instaBoxBusy)
            HStack(spacing: 12) {
                Button(s.t("Create", "建立", "创建")) { createInstaBox() }
                    .disabled(instaBoxBusy)
                Button(s.t("Create, deploy & connect", "建立、部署並連接", "创建、部署并连接")) {
                    createDeployConnectInstaBox()
                }
                .disabled(instaBoxBusy)
                Button(s.t("Test speed", "測試速度", "测试速度")) { testInstaBoxSpeed() }
                    .disabled(instaBoxBusy || connection.catalog == nil)
            }

            if !instaBoxStatus.isEmpty {
                Text(instaBoxStatus).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .onAppear {
            if instaBoxKey.isEmpty {
                instaBoxKey = KeychainStore.loadInstaBoxKey()
            }
            if showRemoteCompute && instaBoxMachines.isEmpty && !instaBoxBusy {
                refreshInstaBox()
            }
        }
    }

    private func instaBoxModelList(_ catalog: InstaBoxCatalog) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(s.t("Installed models", "已安裝模型", "已安装模型")).fontWeight(.medium)
                Spacer()
                Button(s.t("Refresh", "重新整理", "刷新")) { refreshInstaBoxModels() }
            }
            if catalog.hasSpeechModel {
                Toggle(s.t("Use GPU speech recognition for BlinkDive Live",
                           "BlinkDive Live 使用 GPU 語音辨識", "BlinkDive Live 使用 GPU 语音识别"),
                       isOn: $connection.useSpeech)
                    .onChange(of: connection.useSpeech) { _, _ in connection.updateSpeech() }
                Text(s.t("When enabled, voice audio goes to this machine through the encrypted tunnel. Disconnecting turns it off.",
                         "開啟後，語音會經加密隧道送到這台主機。中斷連線時自動關閉。",
                         "开启后，语音会经加密隧道发送到这台主机。断开连接时自动关闭。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(catalog.models) { model in
                HStack {
                    Text(model.id).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Text("\(model.role) · \(model.status)").foregroundStyle(.secondary)
                    if let api = model.api {
                        if session.planner?.api == api && session.planner?.model == model.id &&
                            ModelSettings.savedEndpoint(defaults) == model.endpoint(port: connection.port) {
                            Text(s.t("Active", "使用中", "使用中")).foregroundStyle(SettingsTheme.liveEmerald)
                        } else {
                            Button(s.t("Use", "使用", "使用")) {
                                do { try applyInstaBoxPlanner(model) }
                                catch { instaBoxStatus = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            ForEach(catalog.jobs.keys.sorted(), id: \.self) { tier in
                Text("\(tier) · \(catalog.jobs[tier] ?? "")").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .disabled(instaBoxBusy)
        .padding(12)
        .background(colorScheme == .dark ? SettingsTheme.fieldDark : SettingsTheme.fieldLight,
                    in: RoundedRectangle(cornerRadius: 9))
    }

    private func installInstaBoxCLI() {
        instaBoxBusy = true
        instaBoxStatus = s.t("Installing InstaBox CLI…", "正在安裝 InstaBox CLI…", "正在安装 InstaBox CLI…")
        Task {
            do {
                _ = try await InstaBoxRuntime.ensureCLI()
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = s.t("InstaBox CLI is ready.", "InstaBox CLI 已就緒。", "InstaBox CLI 已就绪。")
                }
            } catch {
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = error.localizedDescription
                }
            }
        }
    }

    private func authorizeInstaBox(key: String, reuseSession: Bool = false) async throws -> String {
        defer { instaBoxLoginPrompt = "" }
        return try await InstaBoxRuntime.login(apiKey: key, reuseSession: reuseSession) { message in
            instaBoxLoginPrompt = message
        }
    }

    private func signInInstaBox() {
        instaBoxBusy = true
        instaBoxStatus = s.t("Opening InstaBox sign-in…", "正在打開 InstaBox 登入…", "正在打开 InstaBox 登录…")
        let key = InstaBoxRuntime.resolvedKey(instaBoxKey)
        Task {
            do {
                let account = try await authorizeInstaBox(key: key)
                await MainActor.run {
                    instaBoxAccount = account
                    instaBoxStatus = account
                    refreshInstaBox()
                }
            } catch {
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = error.localizedDescription
                }
            }
        }
    }

    private func deployInstaBox(_ machine: InstaBoxMachine) {
        guard let port = validInstaBoxPort() else { instaBoxBusy = false; return }
        instaBoxBusy = true
        instaBoxStatus = s.t("Deploying the model on \(machine.displayName)…", "正在於 \(machine.displayName) 部署模型…", "正在于 \(machine.displayName) 部署模型…")
        let key = InstaBoxRuntime.resolvedKey(instaBoxKey)
        let tier = instaBoxModelTier
        Task {
            do {
                let bearer = try await InstaBoxRuntime.deployModel(machine: machine, tier: tier, port: port, apiKey: key) { stage in
                    let detail = switch stage {
                    case 1: s.t("Preparing storage", "準備儲存空間", "准备存储空间")
                    case 2: s.t("Copying server files", "同步伺服器檔案", "同步服务器文件")
                    case 3: s.t("Installing dependencies", "安裝相依套件", "安装依赖项")
                    case 4: s.t("Setting up pairing", "設定配對", "设置配对")
                    default: s.t("Loading models", "載入模型", "加载模型")
                    }
                    instaBoxStatus = "\(machine.displayName) · \(stage)/5 · \(detail)…"
                }
                try await openInstaBox(machine, port: port, bearer: bearer)
                instaBoxBusy = false
            } catch {
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = error.localizedDescription
                }
            }
        }
    }

    private func createDeployConnectInstaBox() {
        guard validInstaBoxPort() != nil else { return }
        instaBoxBusy = true
        instaBoxStatus = s.t("Creating a GPU machine…", "正在建立 GPU 虛擬機…", "正在创建 GPU 虚拟机…")
        let key = InstaBoxRuntime.resolvedKey(instaBoxKey)
        let name = instaBoxCreateName
        let template = instaBoxCreateTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                _ = try await InstaBoxRuntime.ensureCLI()
                if key.isEmpty { _ = try await authorizeInstaBox(key: "", reuseSession: true) }
                let machine = try await InstaBoxRuntime.createMachine(name: name, template: template, apiKey: key)
                await MainActor.run { deployInstaBox(machine) }
            } catch {
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = error.localizedDescription
                }
            }
        }
    }

    private func testInstaBoxSpeed() {
        instaBoxBusy = true
        instaBoxStatus = s.t("Testing remote throughput…", "正在測試遠端吞吐速度…", "正在测试远端吞吐速度…")
        let port = connection.port
        let bearer = connection.bearer
        Task {
            do {
                let report = try await InstaBoxRuntime.benchmarkThroughput(port: port, bearer: bearer)
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = report
                }
            } catch {
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = error.localizedDescription
                }
            }
        }
    }

    private func applyInstaBoxPlanner(_ model: InstaBoxCatalog.Model) throws {
        guard connection.process?.isRunning == true,
              let api = model.api, let address = model.endpoint(port: connection.port) else {
            throw InstaBoxRuntime.RuntimeError.message(s.t("Reconnect the GPU machine.", "請重新連接 GPU 主機。", "请重新连接 GPU 主机。"))
        }
        let bearer = connection.bearer
        let planner = try Planner(model: model.id, api: api, endpoint: address, apiKey: bearer, onTiming: Timings.network)
        if !bearer.isEmpty && !KeychainStore.savePlannerKey(bearer, endpoint: address) {
            throw InstaBoxRuntime.RuntimeError.message(s.t("Could not save the server key to Keychain.", "無法將伺服器金鑰存入鑰匙圈。", "无法将服务器密钥存入钥匙串。"))
        }
        defaults.set(model.id, forKey: "PlannerModel")
        defaults.set(api.rawValue, forKey: "PlannerAPI")
        defaults.set(address, forKey: "PlannerEndpoint")
        defaults.set(address, forKey: "InstaBoxPlannerEndpoint")
        defaults.set(!bearer.isEmpty, forKey: "PlannerRequiresKey")
        session.planner = planner
        selectedAPI = api
        endpoint = address
        modelName = model.id
        requiresKey = !bearer.isEmpty
        apiKey = ""
        instaBoxStatus = s.t("Active model: \(model.id)", "目前模型：\(model.id)", "当前模型：\(model.id)")
        runDiagnostics()
    }

    private func refreshInstaBoxModels(install tier: String? = nil) {
        guard let process = connection.process, process.isRunning else { return }
        let port = connection.port
        let bearer = connection.bearer
        instaBoxBusy = true
        Task {
            defer { instaBoxBusy = false }
            do {
                if let tier {
                    try await InstaBoxRuntime.install(port: port, bearer: bearer, tier: tier)
                }
                guard let health = await InstaBoxRuntime.health(port: port) else { throw URLError(.cannotConnectToHost) }
                let catalog = try await InstaBoxRuntime.catalog(port: port, bearer: bearer, health: health)
                guard connection.process === process, process.isRunning else { return }
                connection.catalog = catalog
                if !catalog.hasSpeechModel { connection.useSpeech = false }
                connection.updateSpeech()
                instaBoxStatus = tier == nil
                    ? s.t("Model list refreshed.", "已更新模型清單。", "已更新模型列表。")
                    : s.t("Download queued. Refresh to check progress.", "已排入下載，請重新整理查看進度。", "已加入下载队列，请刷新查看进度。")
            } catch {
                instaBoxStatus = error.localizedDescription
            }
        }
    }

    private func refreshInstaBox() {
        instaBoxBusy = true
        instaBoxStatus = s.t("Checking InstaBox…", "正在檢查 InstaBox…", "正在检查 InstaBox…")
        let key = InstaBoxRuntime.resolvedKey(instaBoxKey)
        Task {
            do {
                let account = try await InstaBoxRuntime.whoami(apiKey: key)
                let machines = try await InstaBoxRuntime.listMachines(apiKey: key).filter { $0.template.lowercased() != "macos" }
                await MainActor.run {
                    instaBoxAccount = account
                    instaBoxMachines = machines
                    instaBoxStatus = machines.isEmpty
                        ? s.t("Signed in. No compatible machines found.", "已登入，未找到相容的主機。", "已登录，未找到兼容的主机。")
                        : s.t("\(machines.count) machine\(machines.count == 1 ? "" : "s") loaded.", "已載入 \(machines.count) 台虛擬機。", "已加载 \(machines.count) 台虚拟机。")
                    instaBoxBusy = false
                }
            } catch {
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = error.localizedDescription
                }
            }
        }
    }

    private func connectInstaBox(_ machine: InstaBoxMachine) {
        guard let port = validInstaBoxPort() else { return }
        let key = InstaBoxRuntime.resolvedKey(instaBoxKey)
        instaBoxBusy = true
        instaBoxStatus = s.t("Connecting to \(machine.displayName)…", "正在連接 \(machine.displayName)…", "正在连接 \(machine.displayName)…")
        Task {
            defer { instaBoxBusy = false }
            do {
                let bearer = (try? await InstaBoxRuntime.serverBearer(machine: machine, apiKey: key)) ?? ""
                try await openInstaBox(machine, port: port, bearer: bearer)
            } catch {
                instaBoxStatus = error.localizedDescription
            }
        }
    }

    private func validInstaBoxPort() -> Int? {
        guard let port = Int(instaBoxPort.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(port) else {
            instaBoxStatus = s.t("Enter a valid port (1–65535).", "請輸入有效連接埠（1–65535）。", "请输入有效端口（1–65535）。")
            return nil
        }
        return port
    }

    private func openInstaBox(_ machine: InstaBoxMachine, port remotePort: Int, bearer: String) async throws {
        if connection.process != nil {
            disconnectInstaBox()
            try await Task.sleep(for: .milliseconds(300))
        }
        let port = try InstaBoxRuntime.localPort(preferred: remotePort)
        let process = try InstaBoxRuntime.connect(machine: machine, localPort: port, remotePort: remotePort,
                                                apiKey: InstaBoxRuntime.resolvedKey(instaBoxKey))
        connection.process = process
        connection.port = port
        do {
            var healthData: Data?
            for _ in 0..<40 {
                if !process.isRunning { break }
                healthData = await InstaBoxRuntime.health(port: port)
                if healthData != nil { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            guard let healthData, process.isRunning else {
                throw InstaBoxRuntime.RuntimeError.message(s.t("The tunnel did not become ready. Try Deploy & connect.",
                    "隧道尚未就緒，請嘗試「部署並連接」。", "隧道尚未就绪，请尝试“部署并连接”。"))
            }
            var token = bearer
            if token.isEmpty, instaBoxSandbox == machine.displayName,
               let address = try InstaBoxCatalog(health: healthData).preferredModel?.endpoint(port: port) {
                token = KeychainStore.loadPlannerKey(endpoint: address)
            }
            let catalog = try await InstaBoxRuntime.catalog(port: port, bearer: token, health: healthData)
            guard process.isRunning else { throw URLError(.networkConnectionLost) }
            connection.session = session
            connection.bearer = token
            connection.catalog = catalog
            if let model = catalog.preferredModel {
                try applyInstaBoxPlanner(model)
            } else {
                instaBoxStatus = s.t("Connected. No desktop model is loaded.", "已連接，目前未載入桌面控制模型。", "已连接，当前未加载桌面控制模型。")
            }
            if port != remotePort {
                instaBoxStatus += " · 127.0.0.1:\(port) → \(machine.displayName):\(remotePort)"
            }
            connection.machineID = machine.id
            defaults.set(machine.displayName, forKey: "InstaBoxSandbox")
            defaults.set(machine.id, forKey: "InstaBoxConnectedID")
            instaBoxSandbox = machine.displayName
            process.terminationHandler = { [weak connection] exited in
                Task { @MainActor in
                    guard let connection, connection.process === exited else { return }
                    if connection.catalog?.models.contains(where: {
                        $0.api != nil && $0.endpoint(port: connection.port) == ModelSettings.savedEndpoint(.standard)
                    }) == true, connection.session?.planner?.usesManagedAccount == false {
                        connection.session?.planner = nil
                        connection.session?.stop("InstaBox tunnel closed. Reconnect in Settings.")
                    }
                    UserDefaults.standard.removeObject(forKey: "InstaBoxConnectedID")
                    connection.close()
                }
            }
        } catch {
            connection.close()
            throw error
        }
    }

    private func disconnectInstaBox() {
        if connection.catalog?.models.contains(where: {
            $0.api != nil && $0.endpoint(port: connection.port) == ModelSettings.savedEndpoint(defaults)
        }) == true && session.planner?.usesManagedAccount == false {
            disableModelSettings()
        }
        connection.close()
        defaults.removeObject(forKey: "InstaBoxConnectedID")
        instaBoxStatus = s.t("Disconnected from InstaBox.", "已斷開 InstaBox。", "已断开 InstaBox。")
    }

    private func startInstaBox(_ machine: InstaBoxMachine) {
        instaBoxBusy = true
        let key = InstaBoxRuntime.resolvedKey(instaBoxKey)
        Task {
            do {
                try await InstaBoxRuntime.startMachine(machine, apiKey: key)
                await MainActor.run { refreshInstaBox() }
            } catch {
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = error.localizedDescription
                }
            }
        }
    }

    private func createInstaBox() {
        instaBoxBusy = true
        instaBoxStatus = s.t("Creating InstaBox machine…", "正在建立 InstaBox 虛擬機…", "正在创建 InstaBox 虚拟机…")
        let key = InstaBoxRuntime.resolvedKey(instaBoxKey)
        let name = instaBoxCreateName
        let template = instaBoxCreateTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let machine = try await InstaBoxRuntime.createMachine(name: name, template: template, apiKey: key)
                await MainActor.run {
                    instaBoxStatus = s.t("Created \(machine.displayName).", "已建立 \(machine.displayName)。", "已创建 \(machine.displayName)。")
                    refreshInstaBox()
                }
            } catch {
                await MainActor.run {
                    instaBoxBusy = false
                    instaBoxStatus = error.localizedDescription
                }
            }
        }
    }

    private func importCodexLogin() {
        guard CodexPrivacy.hasCredentialConsent() else {
            pendingCodexPrivacyAction = "import"
            showCodexPrivacy = true
            return
        }
        guard let imported = ChatGPTClient.importCodexAuthIfPresent() else {
            feedbackIsError = true
            feedbackMessage = s.t("No Codex login was found on this Mac.", "這台 Mac 上找不到 Codex 登入。", "这台 Mac 上找不到 Codex 登录。")
            return
        }
        if let encoded = try? JSONEncoder().encode(imported) {
            KeychainStore.saveChatGPTSession(encoded)
        }
        let client = ChatGPTClient(session: imported) { updated in
            if let encoded = try? JSONEncoder().encode(updated) {
                KeychainStore.saveChatGPTSession(encoded)
            }
        }
        defaults.set("chatgpt-oauth", forKey: "PlannerAPI")
        let model = defaults.string(forKey: "ChatGPTModel") ?? ChatGPTClient.defaultModels[0]
        session.planner = Planner(chatGPT: client, model: model)
        chatGPTAccountEmail = imported.email ?? ""
        feedbackIsError = false
        feedbackMessage = s.t("Using the local Codex login. Tokens stay in the Keychain.", "已使用本機 Codex 登入。權杖只存在鑰匙圈。", "已使用本地 Codex 登录。权杖只存在钥匙串。")
    }

    // MARK: - Backend Actions (Preserved 100%)

    private func findInstaBoxCLI() -> String? {
        let candidates = ["/opt/homebrew/bin/instabox", "/usr/local/bin/instabox"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in envPath.split(separator: ":") {
            let candidate = String(dir) + "/instabox"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private func checkInstaBox() {
        guard let cli = findInstaBoxCLI() else {
            instaBoxStatus = "InstaBox CLI not found. Install with: npm install -g instabox"
            return
        }
        let sandbox = instaBoxSandbox.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sandbox.isEmpty, sandbox.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#, options: .regularExpression) == nil {
            instaBoxStatus = "Sandbox name may only contain letters, digits, '.', '_' or '-'."
            return
        }
        var key = instaBoxKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { key = KeychainStore.loadInstaBoxKey().trimmingCharacters(in: .whitespacesAndNewlines) }
        if key.isEmpty { key = (ProcessInfo.processInfo.environment["INSTABOX_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

        checkingInstaBox = true
        instaBoxStatus = sandbox.isEmpty ? "Checking InstaBox account…" : "Checking sandbox \(sandbox)…"
        let args = sandbox.isEmpty ? ["whoami", "--json"] : ["get", sandbox, "--json"]
        Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            if !key.isEmpty { env["INSTABOX_API_KEY"] = key }
            process.environment = env
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            let message: String
            do {
                try process.run()
                let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: deadline)
                async let stdoutTask: Data = Task.detached(priority: .utility) { outPipe.fileHandleForReading.readDataToEndOfFile() }.value
                async let stderrTask: Data = Task.detached(priority: .utility) { errPipe.fileHandleForReading.readDataToEndOfFile() }.value
                let (data, _) = await (stdoutTask, stderrTask)
                process.waitUntilExit()
                deadline.cancel()
                if process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGTERM {
                    message = "Timed out checking InstaBox CLI."
                } else if process.terminationStatus == 3 {
                    message = "Not authorized. Enter an API key or run instabox login."
                } else if process.terminationStatus != 0 {
                    message = sandbox.isEmpty ? "Check failed (exit \(process.terminationStatus))." : "Could not read '\(sandbox)' (exit \(process.terminationStatus))."
                } else if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if sandbox.isEmpty {
                        message = "Connected · account authenticated (\((obj["plan"] as? String) ?? "active"))."
                    } else {
                        let state = (obj["state"] as? String) ?? "unknown"
                        let vcpus = obj["vcpus"].map { "\($0)" } ?? "?"
                        message = "Connected · '\(sandbox)' is \(state) (\(vcpus) vCPU)."
                    }
                } else {
                    message = "Connected to InstaBox."
                }
            } catch {
                message = "Check failed: \(error.localizedDescription)"
            }
            await MainActor.run {
                checkingInstaBox = false
                instaBoxStatus = message
            }
        }
    }

    private func startChatGPTSignIn() {
        feedbackIsError = false
        feedbackMessage = "Opening ChatGPT sign-in in your browser…"
        codexTask = Task { @MainActor in
            defer { codexTask = nil }
            do {
                let oauthSession = try await ChatGPTClient.signInWithBrowser { url in
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
                try Task.checkCancellation()
                if let encoded = try? JSONEncoder().encode(oauthSession) {
                    KeychainStore.saveChatGPTSession(encoded)
                }
                let client = ChatGPTClient(session: oauthSession) { updated in
                    if let encoded = try? JSONEncoder().encode(updated) {
                        KeychainStore.saveChatGPTSession(encoded)
                    }
                }
                feedbackMessage = "Loading latest ChatGPT models…"
                let liveModels = await client.fetchAvailableModels()
                try Task.checkCancellation()
                chatGPTModels = liveModels.isEmpty ? ChatGPTClient.defaultModels : liveModels
                let savedModel = defaults.string(forKey: "ChatGPTModel")
                let chosenModel = (savedModel != nil && chatGPTModels.contains(savedModel!)) ? savedModel! : chatGPTModels[0]
                defaults.set("chatgpt-oauth", forKey: "PlannerAPI")
                defaults.set(chosenModel, forKey: "ChatGPTModel")
                defaults.set(true, forKey: "PlanUnmatchedRequests")
                chatGPTAccountEmail = oauthSession.email ?? ""
                apiKey = ""
                planUnmatched = true
                session.stop("")
                session.planner = Planner(chatGPT: client, model: chosenModel)
                feedbackMessage = oauthSession.email.map { "Signed in to ChatGPT (\($0)) · \(chosenModel)." } ?? "Signed in to ChatGPT · \(chosenModel)."
                runDiagnostics()
            } catch {
                feedbackIsError = !Task.isCancelled
                feedbackMessage = Task.isCancelled ? "Cancelled." : error.localizedDescription
            }
        }
    }

    private func selectChatGPTModel(_ model: String) {
        defaults.set(model, forKey: "ChatGPTModel")
        if let data = KeychainStore.loadChatGPTSession(),
           let s = try? JSONDecoder().decode(ChatGPTSession.self, from: data) {
            let client = ChatGPTClient(session: s) { updated in
                if let encoded = try? JSONEncoder().encode(updated) {
                    KeychainStore.saveChatGPTSession(encoded)
                }
            }
            session.planner = Planner(chatGPT: client, model: model)
            feedbackIsError = false
            feedbackMessage = "Switched ChatGPT model to \(model)."
        }
    }

    private func startCodex(register: Bool) {
        feedbackIsError = false
        feedbackMessage = register ? "Adding BlinkDive to Codex…" : "Connecting to Codex…"
        codexTask = Task { @MainActor in
            defer { codexTask = nil }
            do {
                let cli = try CodexCLI()
                if register {
                    guard let app = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
                    try await cli.register(app: app)
                    try Task.checkCancellation()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.codexStarterPrompt, forType: .string)
                    codexPromptStatus = "Added & prompt copied!"
                    feedbackMessage = "Added to Codex and copied starter prompt."
                } else {
                    let models = try await cli.connect { feedbackMessage = "Sign in to Codex in your browser." }
                    try Task.checkCancellation()
                    apiKey = ""
                    planUnmatched = false
                    defaults.set(false, forKey: "PlanUnmatchedRequests")
                    session.stop("")
                    session.codexModels = models
                    session.planner = Planner(codex: cli)
                    feedbackMessage = "Codex connected."
                }
            } catch {
                feedbackIsError = !Task.isCancelled
                feedbackMessage = Task.isCancelled ? "Cancelled." : error.localizedDescription
            }
        }
    }

    private func selectCodexModel(_ name: String) {
        do {
            let cli = try CodexCLI()
            session.stop("")
            session.planner = Planner(codex: cli, model: name)
            feedbackIsError = false
            feedbackMessage = "Ready to use \(name)."
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
        }
    }

    private var hasUnappliedModelChanges: Bool {
        if session.planner?.usesCodex == true { return false }
        let savedEndpoint = ModelSettings.savedEndpoint(defaults)
        let savedModel = defaults.string(forKey: "PlannerModel") ?? ""
        let savedAuto = defaults.bool(forKey: "PlanUnmatchedRequests")
        return selectedAPI != savedAPI ||
            endpoint.trimmingCharacters(in: .whitespacesAndNewlines) != savedEndpoint ||
            modelName.trimmingCharacters(in: .whitespacesAndNewlines) != savedModel ||
            planUnmatched != savedAuto ||
            !apiKey.isEmpty
    }

    private func applyModelSettings() {
        guard let selectedAPI else { return }
        let name = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedKey = KeychainStore.loadPlannerKey(endpoint: address)
        let reuseKey = requiresKey && apiKey.isEmpty && address == ModelSettings.savedEndpoint(defaults)
        let resolvedKey = apiKey.isEmpty ? savedKey : apiKey
        if selectedAPI == .jev && resolvedKey.isEmpty {
            feedbackIsError = true
            feedbackMessage = "Enter your TypeSafe API key."
            return
        }
        do {
            let planner: Planner
            if reuseKey, apiKey.isEmpty, let current = session.planner, current.api == selectedAPI {
                planner = try current.updatingModel(name, api: selectedAPI, endpoint: address, onTiming: Timings.network)
            } else if reuseKey, apiKey.isEmpty, !savedKey.isEmpty {
                planner = try Planner(model: name, api: selectedAPI, endpoint: address, apiKey: savedKey, onTiming: Timings.network)
            } else {
                planner = try Planner(model: name, api: selectedAPI, endpoint: address, apiKey: resolvedKey, onTiming: Timings.network)
            }
            defaults.set(name, forKey: "PlannerModel")
            defaults.set(selectedAPI.rawValue, forKey: "PlannerAPI")
            defaults.set(address, forKey: "PlannerEndpoint")
            if connection.catalog?.models.contains(where: { $0.endpoint(port: connection.port) == address }) != true {
                defaults.removeObject(forKey: "InstaBoxPlannerEndpoint")
            }
            requiresKey = reuseKey || !resolvedKey.isEmpty
            defaults.set(requiresKey, forKey: "PlannerRequiresKey")
            defaults.set(planUnmatched, forKey: "PlanUnmatchedRequests")
            if !apiKey.isEmpty {
                guard KeychainStore.saveExplicitPlannerKey(apiKey, endpoint: address) else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                defaults.set(address, forKey: "SetupVerifiedEndpoint")
            } else if requiresKey, !savedKey.isEmpty {
                KeychainStore.savePlannerKey(savedKey, endpoint: address)
            }
            apiKey = ""
            session.planner = planner
            session.stop("Ready to use \(name).")
            feedbackIsError = false
            feedbackMessage = "Ready to use \(name)."
            runDiagnostics()
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
        }
    }

    private func disableModelSettings() {
        if session.planner?.usesChatGPT == true {
            KeychainStore.deleteChatGPTSession()
            defaults.removeObject(forKey: "PlannerAPI")
            defaults.removeObject(forKey: "ChatGPTModel")
            chatGPTAccountEmail = ""
        } else if session.planner?.usesCodex == true {
            defaults.set(false, forKey: "PlanUnmatchedRequests")
        } else {
            KeychainStore.deletePlannerKey(endpoint: ModelSettings.savedEndpoint(defaults))
            for key in ModelSettings.preferenceKeys { defaults.removeObject(forKey: key) }
            selectedAPI = .chat
            endpoint = ModelAPI.chat.defaultEndpoint
            modelName = ""
            requiresKey = false
        }
        apiKey = ""
        planUnmatched = false
        session.codexModels = []
        session.planner = nil
        session.stop("Model disconnected.")
        feedbackIsError = false
        feedbackMessage = "Model disconnected."
        runDiagnostics()
    }
}
