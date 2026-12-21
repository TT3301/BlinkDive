import AppKit
import DiveCore
import SwiftUI

struct ActionRecord: Sendable {
    let id: String
    let command: String
    let ok: Bool
    let verified: Bool
    let screenChanged: Bool
    let pixelDiffPercent: Double
    let beforeHash: String
    let afterHash: String
    let message: String
    let elapsedMs: Int
    let windowId: UInt32?
    let app: String?
    let timestamp: String

    func toJSON() -> [String: Any] {
        [
            "id": id,
            "command": command,
            "ok": ok,
            "verified": verified,
            "screenChanged": screenChanged,
            "pixelDiffPercent": pixelDiffPercent,
            "beforeHash": beforeHash,
            "afterHash": afterHash,
            "message": message,
            "elapsedMs": elapsedMs,
            "windowId": windowId.map { Int($0) } ?? NSNull(),
            "app": app ?? NSNull(),
            "timestamp": timestamp
        ]
    }
}

@MainActor
final class ControlSession {
    private let maxHistory = 20
    private var history = [ActionRecord]()
    private var hud: SessionHud?
    private var activeFlag = false

    private(set) var sessionId: String?
    private(set) var scope = "desktop"
    private(set) var targetWindowId: UInt32?
    private(set) var targetPid: Int32?
    private(set) var targetApp: String?
    private(set) var targetTitle: String?
    private(set) var expiresAt: Date?
    private(set) var actionCount = 0
    private(set) var lastAction: ActionRecord?
    var indexedLabels = [DiveCore.Label]()

    var isActive: Bool {
        guard activeFlag, let expiresAt else { return false }
        if Date() >= expiresAt {
            end()
            return false
        }
        if scope == "window", let targetWindowId, Desktop.resolveWindow(windowId: targetWindowId) == nil {
            end()
            return false
        }
        return true
    }

    var remainingSeconds: Int {
        guard isActive, let expiresAt else { return 0 }
        return max(0, Int(ceil(expiresAt.timeIntervalSinceNow)))
    }

    func start(scope: String, target: Desktop.WindowInfo?, ttlMinutes: Int) {
        end()
        self.sessionId = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        self.scope = scope
        self.targetWindowId = target?.windowId
        self.targetPid = target?.pid
        self.targetApp = target?.app
        self.targetTitle = target?.title
        self.expiresAt = Date().addingTimeInterval(TimeInterval(ttlMinutes * 60))
        self.actionCount = 0
        self.activeFlag = true
        self.indexedLabels = []
        let hud = SessionHud(session: self)
        self.hud = hud
        hud.show()
    }

    func selectWindow(_ target: Desktop.WindowInfo) throws {
        if scope == "window", isActive, let locked = targetWindowId, locked != target.windowId {
            throw NSError(domain: "BlinkDive", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "This session is locked to another window. Start a desktop session to switch windows."
            ])
        }
        targetWindowId = target.windowId
        targetPid = target.pid
        targetApp = target.app
        targetTitle = target.title
        indexedLabels = []
        hud?.refresh()
    }

    func resolveTargetWindow(requestedWindowId: UInt32?) -> Desktop.WindowInfo? {
        if let requestedWindowId {
            if scope == "window", isActive, let locked = targetWindowId, requestedWindowId != locked {
                return nil
            }
            return Desktop.resolveWindow(windowId: requestedWindowId)
        }
        if let targetWindowId, let info = Desktop.resolveWindow(windowId: targetWindowId) {
            return info
        }
        return (try? Desktop.current()).flatMap { Desktop.resolveWindow(windowId: $0.id) }
            ?? Desktop.listExternalWindows().first(where: { $0.isFrontmost })
    }

    func allows(_ window: Desktop.WindowInfo) -> Bool {
        guard isActive else { return false }
        if scope == "desktop" { return true }
        return targetWindowId == window.windowId && targetPid == window.pid
    }

    func record(_ entry: ActionRecord) {
        lastAction = entry
        if entry.ok { actionCount += 1 }
        history.append(entry)
        if history.count > maxHistory { history.removeFirst(history.count - maxHistory) }
        hud?.refresh()
    }

    func statusPayload(historyLimit: Int = 5) -> [String: Any] {
        let active = isActive
        let clamped = max(0, min(maxHistory, historyLimit))
        let recent = Array(history.reversed().prefix(clamped)).map { $0.toJSON() }
        let iso = ISO8601DateFormatter()
        return [
            "active": active,
            "sessionId": active ? ((sessionId ?? NSNull()) as Any) : (NSNull() as Any),
            "scope": active ? scope : NSNull(),
            "targetWindowId": targetWindowId.map { Int($0) } ?? NSNull(),
            "targetApp": targetApp ?? NSNull(),
            "targetTitle": targetTitle ?? NSNull(),
            "expiresAt": active && expiresAt != nil ? iso.string(from: expiresAt!) : NSNull(),
            "remainingSeconds": remainingSeconds,
            "actionCount": actionCount,
            "lastAction": lastAction?.toJSON() ?? NSNull(),
            "history": recent
        ]
    }

    func end() {
        activeFlag = false
        sessionId = nil
        expiresAt = nil
        indexedLabels = []
        hud?.close()
        hud = nil
    }
}

private enum SessionTheme {
    static let card = Color(red: 26 / 255, green: 26 / 255, blue: 26 / 255)
    static let inset = Color(red: 18 / 255, green: 18 / 255, blue: 18 / 255)
    static let footer = Color(red: 20 / 255, green: 20 / 255, blue: 20 / 255)
    static let secondary = Color(red: 36 / 255, green: 36 / 255, blue: 36 / 255)
    static let liveEmerald = Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255)
    static let ink = Color.white
    static let muted = Color(red: 163 / 255, green: 163 / 255, blue: 163 / 255)
    static let label = Color(red: 138 / 255, green: 138 / 255, blue: 138 / 255)
    static let line = Color.white.opacity(0.11)
}

@MainActor
final class SessionGrantPanel {
    private var panel: NSPanel?
    private var finishCurrent: ((Bool) -> Void)?

    func prompt(scope: String, target: Desktop.WindowInfo?, ttlMinutes: Int, reason: String?, completion: @escaping (Bool) -> Void) {
        cancel()
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 496, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false

        var finished = false
        func finish(_ allowed: Bool) {
            guard !finished else { return }
            finished = true
            panel.orderOut(nil)
            self.panel = nil
            self.finishCurrent = nil
            completion(allowed)
        }
        finishCurrent = finish

        let view = SessionGrantView(
            scope: scope,
            target: target,
            ttlMinutes: ttlMinutes,
            reason: reason,
            allow: { finish(true) },
            deny: { finish(false) }
        )
        panel.contentView = NSHostingView(rootView: view)
        panel.center()
        self.panel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func cancel() {
        if let finish = finishCurrent {
            finish(false)
        } else {
            panel?.orderOut(nil)
            panel = nil
        }
    }
}

private struct SessionGrantView: View {
    let scope: String
    let target: Desktop.WindowInfo?
    let ttlMinutes: Int
    let reason: String?
    let allow: () -> Void
    let deny: () -> Void
    @State private var appeared = false

    private var scopeDescription: String {
        if scope == "desktop" {
            return "All desktop windows & apps (launch, switch, click, scroll, type, shortcuts)"
        }
        return "Single window: \(target?.app ?? "Window") · \(target?.title ?? "")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    if let icon = NSApp.applicationIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 30, height: 30)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Allow BlinkDive control session?")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(SessionTheme.ink)
                        Text("Approve once to run multi-step actions without per-step popups")
                            .font(.system(size: 12))
                            .foregroundStyle(SessionTheme.muted)
                    }
                }

                VStack(alignment: .leading, spacing: 9) {
                    infoRow("SCOPE", scopeDescription)
                    Rectangle().fill(SessionTheme.line).frame(height: 1)
                    infoRow("DURATION", "\(ttlMinutes) minute\(ttlMinutes == 1 ? "" : "s") · auto-expires")
                    if let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Rectangle().fill(SessionTheme.line).frame(height: 1)
                        infoRow("REQUEST REASON", reason.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
                .padding(14)
                .background(SessionTheme.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(SessionTheme.line, lineWidth: 1))

                Text("Password fields stay blocked. Click Stop on the corner badge anytime to end control immediately.")
                    .font(.system(size: 12))
                    .foregroundStyle(SessionTheme.muted)
            }
            .padding(22)

            Rectangle().fill(SessionTheme.line).frame(height: 1)

            HStack(spacing: 8) {
                Spacer()
                Button(action: deny) {
                    Text("Deny")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(SessionTheme.secondary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(SessionTheme.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])

                Button(action: allow) {
                    Text("Allow session")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 7)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: [])
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .background(SessionTheme.footer)
        }
        .background(SessionTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.42), radius: 24, y: 10)
        .padding(24)
        .offset(y: appeared ? 0 : 8)
        .opacity(appeared ? 1.0 : 0.0)
        .onAppear {
            withAnimation(.easeOut(duration: 0.22)) {
                appeared = true
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(SessionTheme.label)
            Text(value)
                .font(.system(size: 13))
                .foregroundStyle(SessionTheme.ink)
        }
    }
}

private final class NonActivatingHudPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class SessionHud {
    private let session: ControlSession
    private let panel: NonActivatingHudPanel
    private let model = HudState()
    private var timer: Timer?

    init(session: ControlSession) {
        self.session = session
        self.panel = NonActivatingHudPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: SessionHudView(state: model) { [weak session] in
            session?.end()
        })
        refresh()
    }

    func show() {
        positionBottomRight()
        panel.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.session.isActive {
                    self.close()
                    return
                }
                self.refresh()
            }
        }
    }

    func refresh() {
        let secs = session.remainingSeconds
        let target = (session.targetApp?.isEmpty == false ? session.targetApp! : session.scope)
        model.label = String(format: "AI control · %@ · %02d:%02d", target, secs / 60, secs % 60)
        if let content = panel.contentView {
            let fitting = content.fittingSize
            let size = NSSize(width: max(240, ceil(fitting.width) + 8), height: max(46, ceil(fitting.height)))
            panel.setContentSize(size)
        }
        positionBottomRight()
    }

    private func positionBottomRight() {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.maxX - size.width - 14, y: area.minY + 14))
    }

    func close() {
        timer?.invalidate()
        timer = nil
        panel.orderOut(nil)
    }
}

private final class HudState: ObservableObject {
    @Published var label = "AI control"
}

private struct SessionHudView: View {
    @ObservedObject var state: HudState
    let stop: () -> Void
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(SessionTheme.liveEmerald)
                .frame(width: 7, height: 7)
                .opacity(pulse ? 1.0 : 0.45)
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                        pulse = true
                    }
                }
            Text(state.label)
                .font(.system(size: 12.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
            Button(action: stop) {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 22, height: 22)
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color(red: 16 / 255, green: 16 / 255, blue: 16 / 255))
                        .frame(width: 8, height: 8)
                }
            }
            .buttonStyle(.plain)
            .help("Stop session")
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .padding(.vertical, 6)
        .background(Color(red: 16 / 255, green: 16 / 255, blue: 16 / 255).opacity(0.95), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.36), radius: 16, y: 6)
        .padding(12)
    }
}
