import AppKit
import CoreGraphics
import DiveCore
import SwiftUI

// MARK: - 1. Safe macOS OS Cursor Guard (Guaranteed Restore on Pause / Exit / Terminate)

@MainActor
enum SystemCursorGuard {
    private static var hidden = false
    private static var installedExitHook = false

    static var isHidden: Bool { hidden }

    static func hide() {
        guard AppPreferencesStore().hideUserCursor else { return }
        guard !hidden else { return }
        if !installedExitHook {
            installedExitHook = true
            atexit {
                // Safe best-effort restore even on sudden termination.
                CGDisplayShowCursor(CGMainDisplayID())
            }
        }
        // Let background/accessory apps hide the cursor cleanly when supported.
        let status = CGDisplayHideCursor(CGMainDisplayID())
        if status == .success {
            hidden = true
        }
    }

    static func restore() {
        guard hidden else { return }
        hidden = false
        CGDisplayShowCursor(CGMainDisplayID())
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
private struct RoundedAICursorShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 26.0
        let sy = rect.height / 26.0
        var p = Path()
        p.move(to: CGPoint(x: 4.0 * sx, y: 2.0 * sy))
        p.addCurve(
            to: CGPoint(x: 1.6 * sx, y: 5.2 * sy),
            control1: CGPoint(x: 1.8 * sx, y: 1.2 * sy),
            control2: CGPoint(x: 1.0 * sx, y: 2.8 * sy)
        )
        p.addLine(to: CGPoint(x: 5.8 * sx, y: 21.5 * sy))
        p.addCurve(
            to: CGPoint(x: 11.7 * sx, y: 22.2 * sy),
            control1: CGPoint(x: 6.6 * sx, y: 24.4 * sy),
            control2: CGPoint(x: 10.2 * sx, y: 24.8 * sy)
        )
        p.addLine(to: CGPoint(x: 14.5 * sx, y: 17.4 * sy))
        p.addCurve(
            to: CGPoint(x: 16.4 * sx, y: 16.0 * sy),
            control1: CGPoint(x: 14.9 * sx, y: 16.7 * sy),
            control2: CGPoint(x: 15.6 * sx, y: 16.2 * sy)
        )
        p.addLine(to: CGPoint(x: 21.8 * sx, y: 14.5 * sy))
        p.addCurve(
            to: CGPoint(x: 21.9 * sx, y: 8.7 * sy),
            control1: CGPoint(x: 24.5 * sx, y: 13.7 * sy),
            control2: CGPoint(x: 24.6 * sx, y: 9.8 * sy)
        )
        p.closeSubpath()
        return p
    }
}

private struct RoundedAICursorView: View {
    let caption: String
    let ripple: Bool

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
                Circle()
                    .strokeBorder(skyBlue.opacity(0.85), lineWidth: 2.5)
                    .frame(width: 36, height: 36)
                    .offset(x: 2, y: 2)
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
                    .frame(width: 26, height: 26)
                    .shadow(color: Color(red: 14 / 255, green: 165 / 255, blue: 233 / 255).opacity(0.48), radius: 7, y: 2)

                Circle()
                    .fill(Color(red: 125 / 255, green: 211 / 255, blue: 252 / 255))
                    .frame(width: 5, height: 5)
                    .offset(x: 9, y: 8)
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
                    .offset(x: 42, y: 30)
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
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.maxY ?? 900
        let cocoaY = primaryMaxY - cgPoint.y
        let p = ensurePanel()
        // Pointer tip sits at (19, 18) from top-left inside the 240x68 overlay view.
        let origin = CGPoint(x: cgPoint.x - 19, y: cocoaY - (68 - 18))
        hosting?.rootView = RoundedAICursorView(caption: caption, ripple: ripple)
        p.setFrameOrigin(origin)
        if !p.isVisible { p.orderFrontRegardless() }
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

// MARK: - 4. Background Screen Observer While Paused (Seamless Handoff)

@MainActor
final class TakeoverObserver {
    static let shared = TakeoverObserver()

    let activityLog = PauseActivityLog()
    private var task: Task<Void, Never>?

    func start() {
        guard AppPreferencesStore().observeWhilePaused else { return }
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            if let initial = Desktop.listExternalWindows().first(where: { $0.isFrontmost }) ?? Desktop.listExternalWindows().first {
                let tokens = await Self.safeVisibleTokens(in: initial.window)
                self.activityLog.seedInitialWindow(app: initial.app, title: initial.title, visibleTokens: tokens)
            }
            while !Task.isCancelled && UserTakeover.paused {
                try? await Task.sleep(for: .milliseconds(1800))
                guard !Task.isCancelled && UserTakeover.paused else { break }
                guard let current = Desktop.listExternalWindows().first(where: { $0.isFrontmost }) else { continue }
                let tokens = await Self.safeVisibleTokens(in: current.window)
                self.activityLog.recordWindowAndScreen(app: current.app, title: current.title, visibleTokens: tokens)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func reset() {
        stop()
        activityLog.reset()
    }

    func consumeForPlannerPrompt() -> (summary: String, count: Int) {
        activityLog.consumeForPlannerPrompt()
    }

    private static func safeVisibleTokens(in window: DiveCore.Window) async -> [String] {
        do {
            let controls = try await Desktop.controls(in: window)
            return controls
                .map(\.text)
                .filter { text in
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard t.count >= 2 else { return false }
                    let lower = t.lowercased()
                    return !lower.contains("password") && !lower.contains("passcode") && !lower.contains("secret") && !lower.contains("密碼") && !lower.contains("密码")
                }
                .prefix(32)
                .map { String($0) }
        } catch {
            return []
        }
    }
}
