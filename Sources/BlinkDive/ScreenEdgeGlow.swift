import AppKit
import CoreGraphics
import DiveCore
import SwiftUI

// MARK: - Cursor recovery on pause, exit and termination

// File-scope state so the C `atexit` handler can read it without capturing context.
private var cursorGuardHidden = false
private var cursorGuardWatchdogMarker = ""

@MainActor
enum SystemCursorGuard {
    private static var hidden = false
    private static var installedExitHook = false
    private static var watchdog: Process?

    nonisolated private static func marker(for pid: Int32) -> String {
        NSTemporaryDirectory() + "blinkdive-cursor-\(pid).ok"
    }

    static var isHidden: Bool { hidden }

    private static func markVisible(_ visible: Bool) {
        guard !cursorGuardWatchdogMarker.isEmpty else { return }
        if visible {
            try? Data("ok".utf8).write(to: URL(fileURLWithPath: cursorGuardWatchdogMarker), options: .atomic)
        } else {
            try? FileManager.default.removeItem(atPath: cursorGuardWatchdogMarker)
        }
    }

    static func hide() {
        guard AppPreferencesStore().hideUserCursor else { return }
        guard !hidden else { return }
        if !installedExitHook {
            installedExitHook = true
            cursorGuardWatchdogMarker = marker(for: ProcessInfo.processInfo.processIdentifier)
            atexit {
                if cursorGuardHidden {
                    CGAssociateMouseAndMouseCursorPosition(1)
                    guard CGDisplayShowCursor(CGMainDisplayID()) == .success else { return }
                    cursorGuardHidden = false
                }
                if !cursorGuardWatchdogMarker.isEmpty {
                    try? Data("ok".utf8).write(to: URL(fileURLWithPath: cursorGuardWatchdogMarker), options: .atomic)
                }
            }
        }
        guard spawnWatchdogIfNeeded() else { return }
        markVisible(false)
        let status = CGDisplayHideCursor(CGMainDisplayID())
        if status == .success {
            hidden = true
            cursorGuardHidden = true
            _ = CGAssociateMouseAndMouseCursorPosition(0)
        } else {
            markVisible(true)
        }
    }

    static func restore() {
        guard hidden else { return }
        _ = CGAssociateMouseAndMouseCursorPosition(1)
        guard CGDisplayShowCursor(CGMainDisplayID()) == .success else { return }
        hidden = false
        cursorGuardHidden = false
        markVisible(true)
    }

    private static func spawnWatchdogIfNeeded() -> Bool {
        if watchdog?.isRunning == true { return true }
        guard let executable = Bundle.main.executableURL else { return false }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--cursor-watchdog", "\(ProcessInfo.processInfo.processIdentifier)", cursorGuardWatchdogMarker]
        do {
            try process.run()
            watchdog = process
            return true
        } catch {
            return false
        }
    }

    nonisolated static func runWatchdog(parentPID: Int32, markerPath: String) {
        guard parentPID > 1, markerPath == marker(for: parentPID) else { return }
        while kill(parentPID, 0) == 0 {
            usleep(250_000)
        }
        if !FileManager.default.fileExists(atPath: markerPath) {
            _ = CGAssociateMouseAndMouseCursorPosition(1)
            CGDisplayShowCursor(CGMainDisplayID())
        } else {
            try? FileManager.default.removeItem(atPath: markerPath)
        }
        exit(0)
    }
}

// MARK: - 2. Full-Screen Feathered Sky-Blue Edge Glow (OpenAI Computer Use Style)

private struct ScreenEdgeGlowView: View {
    let paused: Bool
    let pulse: Bool

    private var accentColor: Color {
        paused
            ? Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255)
            : Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [accentColor.opacity(paused ? 0.34 : 0.48), accentColor.opacity(0.14), .clear],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 40)
                Spacer()
                LinearGradient(
                    colors: [.clear, accentColor.opacity(0.14), accentColor.opacity(paused ? 0.34 : 0.48)],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 40)
            }
            HStack(spacing: 0) {
                LinearGradient(
                    colors: [accentColor.opacity(paused ? 0.34 : 0.48), accentColor.opacity(0.14), .clear],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(width: 40)
                Spacer()
                LinearGradient(
                    colors: [.clear, accentColor.opacity(0.14), accentColor.opacity(paused ? 0.34 : 0.48)],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(width: 40)
            }
            Rectangle()
                .strokeBorder(accentColor.opacity(paused ? 0.56 : 0.78), lineWidth: 2.5)
        }
        .opacity(pulse ? (paused ? 0.48 : 0.88) : (paused ? 0.34 : 0.56))
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

@MainActor
final class ScreenEdgeGlowController {
    static let shared = ScreenEdgeGlowController()

    private var panel: NSPanel?
    private var hosting: NSHostingView<ScreenEdgeGlowView>?
    private var fadeTask: Task<Void, Never>?
    private var isShowing = false
    private var isPaused = false

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(
            contentRect: NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ScreenEdgeGlowView(paused: false, pulse: true))
        p.contentView = host
        hosting = host
        panel = p
        return p
    }

    private func fit(to screen: NSScreen?) {
        guard let p = panel, let target = screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        p.setFrame(target.frame, display: true)
    }

    func followPointer(at point: CGPoint) {
        guard isShowing, let destination = ScreenGeometry.screen(containing: point),
              panel?.frame != destination.frame else { return }
        fit(to: destination)
    }

    func showStartupPulse(on screen: NSScreen? = nil) {
        guard AppPreferencesStore().screenEdgeGlow else { return }
        guard !isShowing else { return }
        fadeTask?.cancel()
        let p = ensurePanel()
        fit(to: screen)
        hosting?.rootView = ScreenEdgeGlowView(paused: false, pulse: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        if reduceMotion {
            p.alphaValue = 0.55
            fadeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled, let self, !self.isShowing else { return }
                self.hide()
            }
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 0.85
        }
        fadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self, !self.isShowing else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.45
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.panel?.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    if !self.isShowing { self.panel?.orderOut(nil) }
                }
            })
        }
    }

    func showActive(on screen: NSScreen? = nil) {
        guard AppPreferencesStore().screenEdgeGlow else {
            hide()
            return
        }
        fadeTask?.cancel()
        isShowing = true
        isPaused = false
        let p = ensurePanel()
        fit(to: screen)
        hosting?.rootView = ScreenEdgeGlowView(paused: false, pulse: true)
        p.orderFrontRegardless()
        if reduceMotion {
            p.alphaValue = 0.72
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                p.animator().alphaValue = 0.88
            }
        }
    }

    func showPaused(on screen: NSScreen? = nil) {
        guard AppPreferencesStore().screenEdgeGlow else {
            hide()
            return
        }
        fadeTask?.cancel()
        isShowing = true
        isPaused = true
        let p = ensurePanel()
        fit(to: screen)
        hosting?.rootView = ScreenEdgeGlowView(paused: true, pulse: false)
        p.orderFrontRegardless()
        if reduceMotion {
            p.alphaValue = 0.45
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                p.animator().alphaValue = 0.48
            }
        }
    }

    func hide() {
        fadeTask?.cancel()
        isShowing = false
        isPaused = false
        guard let p = panel, p.isVisible else { return }
        if reduceMotion {
            p.alphaValue = 0
            p.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            p.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                if !self.isShowing { self.panel?.orderOut(nil) }
            }
        })
    }
}

// MARK: - 3. Plump, Rounded AI Cursor Overlay (OpenAI Computer Use Style)

/// Smooth teardrop pointer with generous rounded corners, luminous white rim,
/// soft sky-blue ambient halo, and caption pill — clearly distinct from the OS cursor.
struct RoundedAICursorShape: Shape {
    func path(in rect: CGRect) -> Path {
        // The tip, shoulders and concave heel meet with continuous tangents.
        var p = Path()
        p.move(to: CGPoint(x: 8, y: 2))
        p.addCurve(to: CGPoint(x: 2, y: 8), control1: CGPoint(x: 3, y: 0.5), control2: CGPoint(x: 0.5, y: 3))
        p.addCurve(to: CGPoint(x: 8, y: 27), control1: CGPoint(x: 4, y: 14.67), control2: CGPoint(x: 5, y: 22))
        p.addCurve(to: CGPoint(x: 18, y: 26), control1: CGPoint(x: 10.7, y: 31.5), control2: CGPoint(x: 16, y: 31))
        p.addCurve(to: CGPoint(x: 26, y: 18), control1: CGPoint(x: 19.8, y: 21.5), control2: CGPoint(x: 21.5, y: 19.8))
        p.addCurve(to: CGPoint(x: 27, y: 8), control1: CGPoint(x: 31, y: 16), control2: CGPoint(x: 31.5, y: 10.7))
        p.addCurve(to: CGPoint(x: 8, y: 2), control1: CGPoint(x: 22, y: 5), control2: CGPoint(x: 14.67, y: 4))
        p.closeSubpath()
        return p.applying(CGAffineTransform(scaleX: rect.width / 32, y: rect.height / 32))
    }
}

private struct ClickRipple: View {
    @State private var expanded = false

    var body: some View {
        Circle().strokeBorder(Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255), lineWidth: 2.5)
            .frame(width: expanded ? 38 : 14, height: expanded ? 38 : 14)
            .opacity(expanded ? 0 : 0.95)
            .frame(width: 38, height: 38)
            .onAppear { withAnimation(.easeOut(duration: 0.42)) { expanded = true } }
    }
}

private struct RoundedAICursorView: View {
    let caption: String
    let ripple: Bool
    private let rippleID = UUID()

    private let skyBlue = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Sky-blue ambient halo
            Circle()
                .fill(RadialGradient(colors: [skyBlue.opacity(0.45), .clear], center: .center, startRadius: 2, endRadius: 19))
                .frame(width: 38, height: 38)
                .offset(x: 1, y: 1)

            // Click ripple
            if ripple {
                ClickRipple().id(rippleID)
            }

            // Plump rounded AI pointer
            ZStack(alignment: .topLeading) {
                RoundedAICursorShape()
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 26 / 255, green: 30 / 255, blue: 44 / 255), Color(red: 12 / 255, green: 16 / 255, blue: 26 / 255)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(RoundedAICursorShape().stroke(Color.white, style: StrokeStyle(lineWidth: 2.0, lineJoin: .round)))
                    .frame(width: 32, height: 32)
                    .shadow(color: Color(red: 14 / 255, green: 165 / 255, blue: 233 / 255).opacity(0.48), radius: 7, y: 2)
            }
            .offset(x: 16, y: 16)

            if !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color(red: 16 / 255, green: 20 / 255, blue: 30 / 255).opacity(0.94), in: Capsule())
                    .overlay(Capsule().strokeBorder(skyBlue.opacity(0.58), lineWidth: 1.2))
                    .shadow(color: .black.opacity(0.36), radius: 8, y: 3)
                    .offset(x: 50, y: 34)
            }
        }
        .frame(width: 240, height: 68, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

@MainActor
final class AgentCursorOverlay {
    static let shared = AgentCursorOverlay()

    private var panel: NSPanel?
    private var hosting: NSHostingView<RoundedAICursorView>?

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: RoundedAICursorView(caption: "BlinkDive", ripple: false))
        p.contentView = host
        hosting = host
        panel = p
        return p
    }

    /// Moves the plump rounded AI cursor to a CoreGraphics screen point (top-left origin).
    func move(to cgPoint: CGPoint, caption: String = "BlinkDive", ripple: Bool = false) {
        guard let cocoa = ScreenGeometry.cocoaRect(CGRect(origin: cgPoint, size: .zero)) else { return }
        ScreenEdgeGlowController.shared.followPointer(at: cgPoint)
        let cocoaY = cocoa.minY
        let p = ensurePanel()
        // Pointer tip sits at (19, 19) from top-left inside the 240x68 overlay view.
        let origin = CGPoint(x: cgPoint.x - 19, y: cocoaY - (68 - 19))
        hosting?.rootView = RoundedAICursorView(caption: caption, ripple: ripple)
        p.setFrameOrigin(origin)
        if !p.isVisible { p.orderFrontRegardless() }
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

// MARK: - 5. Active-Control Key Tap (consume pause / Esc without leaking to apps)

/// While AI control is Active, lock physical keyboard and mouse input so the user
/// cannot accidentally interact with the target app. The single pause key still
/// pauses and hands control back (default Space), and Esc exits. Other keys pass
/// through while idle, paused or in guide mode.
@MainActor
final class TakeoverKeyTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let onPause: () -> Void
    private let onExit: () -> Void
    private let onUserMoveHint: () -> Void
    private let pauseKeyCode: () -> UInt16

    init(onPause: @escaping () -> Void, onExit: @escaping () -> Void,
         pauseKeyCode: @escaping () -> UInt16,
         onUserMoveHint: @escaping () -> Void) {
        self.onPause = onPause
        self.onExit = onExit
        self.pauseKeyCode = pauseKeyCode
        self.onUserMoveHint = onUserMoveHint
    }

    func invalidate() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    func install() -> Bool {
        if let tap, CGEvent.tapIsEnabled(tap: tap) { return true }
        invalidate()
        let eventTypes: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .mouseMoved, .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel
        ]
        let mask = eventTypes.reduce(CGEventMask(0)) { $0 | CGEventMask(1 << $1.rawValue) }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let created = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let instance = Unmanaged<TakeoverKeyTap>.fromOpaque(refcon).takeUnretainedValue()
                return MainActor.assumeIsolated { instance.handle(type: type, event: event) }
            },
            userInfo: userInfo
        ) else { return false }
        guard let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0) else {
            CFMachPortInvalidate(created)
            return false
        }
        tap = created
        source = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        return CGEvent.tapIsEnabled(tap: created)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if UserTakeover.state.locksInput(guideMode: UserTakeover.guideMode) { onPause() }
            return Unmanaged.passUnretained(event)
        }
        guard UserTakeover.state.locksInput(guideMode: UserTakeover.guideMode) else {
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == SynthesizedEventTag.value ||
            event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier) {
            return Unmanaged.passUnretained(event)
        }
        switch type {
        case .keyDown:
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if code == 53 { onExit() }
            else if code == pauseKeyCode() { onPause() }
            return nil
        case .keyUp, .flagsChanged:
            return nil
        case .mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
             .otherMouseDragged, .scrollWheel:
            if type == .mouseMoved { onUserMoveHint() }
            UserTakeover.restorePinnedPointer()
            return nil
        default:
            return Unmanaged.passUnretained(event)
        }
    }
}

// MARK: - 4. Background Screen Observer While Paused (Seamless Handoff)

@MainActor
final class TakeoverObserver {
    static let shared = TakeoverObserver()

    let activityLog = PauseActivityLog()
    private var task: Task<Void, Never>?

    private var labelsTask: Task<[String], Never>?

    func start() {
        guard AppPreferencesStore().observeWhilePaused, task == nil else { return }
        if let window = frontWindow() {
            activityLog.seedInitialWindow(app: window.app, title: window.title, windowID: window.windowId)
        }
        // Window polling must not stall behind an unresponsive app's accessibility tree.
        task = Task { @MainActor in
            var baseline = true
            var lastID: UInt32?
            while !Task.isCancelled && UserTakeover.paused {
                if let current = frontWindow() {
                    record(current)
                    if lastID != current.windowId {
                        labelsTask?.cancel()
                        labelsTask = nil
                        lastID = current.windowId
                    }
                    if labelsTask == nil {
                        readLabels(current, seed: baseline)
                        baseline = false
                    }
                }
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
    }

    private func readLabels(_ current: Desktop.WindowInfo, seed: Bool) {
        let read = Task.detached(priority: .utility) { Desktop.pauseLabels(in: current.window) }
        labelsTask = read
        Task { @MainActor in
            let tokens = await read.value
            guard !read.isCancelled, UserTakeover.paused else { return }
            labelsTask = nil
            guard let live = frontWindow(), live.windowId == current.windowId,
                  live.title == current.title else { return }
            if seed {
                activityLog.seedInitialWindow(app: live.app, title: live.title,
                                              windowID: live.windowId, visibleTokens: tokens)
            } else {
                record(live, tokens: tokens)
            }
        }
    }

    private func frontWindow() -> Desktop.WindowInfo? {
        Desktop.listExternalWindows().first { $0.isFrontmost }
    }

    func noteFrontWindow() {
        guard task != nil, let window = frontWindow() else { return }
        record(window)
    }

    private func record(_ window: Desktop.WindowInfo, tokens: [String]? = nil) {
        activityLog.recordWindowAndScreen(app: window.app, title: window.title,
                                          windowID: window.windowId, visibleTokens: tokens)
    }

    func stop() {
        noteFrontWindow()
        task?.cancel()
        task = nil
        labelsTask?.cancel()
        labelsTask = nil
    }

    func reset() {
        stop()
        activityLog.reset()
    }

    func consumeForPlannerPrompt() -> (summary: String, count: Int) {
        activityLog.consumeForPlannerPrompt()
    }
}
