import AppKit
import DiveCore
import SwiftUI

private enum ReviewPalette {
    static let card = Color(red: 26 / 255, green: 26 / 255, blue: 26 / 255)
    static let inset = Color(red: 18 / 255, green: 18 / 255, blue: 18 / 255)
    static let footer = Color(red: 20 / 255, green: 20 / 255, blue: 20 / 255)
    static let secondary = Color(red: 36 / 255, green: 36 / 255, blue: 36 / 255)
    static let ink = Color.white
    static let muted = Color(red: 163 / 255, green: 163 / 255, blue: 163 / 255)
    static let line = Color.white.opacity(0.12)
}

@MainActor
final class CodexReview {
    private let session = Session()
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 444, height: 216),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private var result: ((String, Bool) -> Void)?
    private var timer: Timer?
    private var monitor: Any?
    private var localMonitor: Any?
    private var applicationObserver: NSObjectProtocol?

    func present(_ command: String, result: @escaping (String, Bool) -> Void) {
        self.result = result
        panel.title = "BlinkDive · Review"
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        let view = ReviewView(session: session, command: command,
                              preview: { [weak self] in self?.preview(command) },
                              cancel: { [weak self] in self?.cancel() })
        panel.contentView = NSHostingView(rootView: view)
        panel.setContentSize(NSSize(width: 444, height: 216))
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: area.maxX - 462, y: area.maxY - 24))
        }
        panel.orderFrontRegardless()
        session.statusDidChange = { [weak self] in
            guard let self, self.result != nil else { return }
            if self.session.controlState == .paused || !self.session.controlHint.isEmpty {
                self.panel.orderFrontRegardless()
            } else if self.session.controlState == .active {
                self.panel.orderOut(nil)
            }
        }
        session.showPanel = { [weak self] visible in
            guard let self, self.result != nil else { return }
            if visible { self.panel.orderFrontRegardless() } else { self.panel.orderOut(nil) }
        }
        session.avoid = { [weak self] box in
            guard let panel = self?.panel, let screen = panel.screen,
                  let primary = NSScreen.screens.first else { return }
            let target = CGRect(x: box.minX, y: primary.frame.maxY - box.maxY,
                                width: box.width, height: box.height)
            if target.intersects(panel.frame) {
                let area = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: panel.frame.minX,
                    y: target.midY > area.midY ? area.minY + 24 : area.maxY - panel.frame.height - 24))
            }
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.cancel() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.cancel(); return nil }
            return event
        }
        let workspace = NSWorkspace.shared.notificationCenter
        applicationObserver = workspace.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification,
                                                     object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.session.applicationChanged(pid: app.processIdentifier, active: false) }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 50
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if ProcessInfo.processInfo.systemUptime > deadline { self?.cancel() }
                else { self?.session.trackWindow() }
            }
        }
    }

    private func preview(_ command: String) {
        guard result != nil, !session.active else { return }
        do {
            let window = try Desktop.current()
            let name = NSRunningApplication(processIdentifier: window.pid)?.localizedName ?? "Desktop"
            panel.title = "BlinkDive · Review · " + name
            session.previewFromCodex(command, window: window) { [weak self] message, failed in
                self?.finish(message, failed: failed)
            }
        } catch { finish(error.localizedDescription, failed: true) }
    }

    func cancel() {
        session.stop()
        finish("Stopped. Check the window before retrying.", failed: true)
    }

    private func finish(_ message: String, failed: Bool) {
        guard let completion = result else { return }
        result = nil
        timer?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let applicationObserver { NSWorkspace.shared.notificationCenter.removeObserver(applicationObserver) }
        panel.orderOut(nil)
        completion(message, failed)
    }
}

@MainActor
private struct ReviewView: View {
    @ObservedObject var session: Session
    let command: String
    let preview: () -> Void
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 11) {
                    if let icon = NSApp.applicationIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 28, height: 28)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Review desktop action")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(ReviewPalette.ink)
                        Text(!session.controlHint.isEmpty ? session.controlHint :
                             (session.active ? session.status : "Switch to the target window, then choose Preview."))
                            .font(.system(size: 12))
                            .foregroundStyle(ReviewPalette.muted)
                            .lineLimit(2)
                    }
                }

                ScrollView {
                    Text(session.proposal ?? command)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(ReviewPalette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .frame(minHeight: 46, maxHeight: 80)
                .background(ReviewPalette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(ReviewPalette.line, lineWidth: 1))
            }
            .padding(20)

            Rectangle().fill(ReviewPalette.line).frame(height: 1)

            HStack(spacing: 8) {
                if session.controlState == .paused {
                    Button("Resume") { session.resumeFromUserTakeover() }
                }
                if !session.active {
                    Button(action: preview) {
                        Text("Preview")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ReviewPalette.ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6.5)
                            .background(ReviewPalette.secondary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(ReviewPalette.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button(action: cancel) {
                    Text("Cancel")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6.5)
                        .background(ReviewPalette.secondary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(ReviewPalette.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
                if session.proposal != nil {
                    let revision = session.proposalRevision
                    Button {
                        session.confirm(revision: revision)
                    } label: {
                        Text("Confirm")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6.5)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(ReviewPalette.footer)
        }
        .background(ReviewPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.42), radius: 22, y: 9)
        .padding(20)
        .offset(y: appeared || reduceMotion ? 0 : 8)
        .opacity(appeared || reduceMotion ? 1.0 : 0.0)
        .onAppear {
            if reduceMotion { appeared = true }
            else {
                withAnimation(.easeOut(duration: 0.22)) { appeared = true }
            }
        }
    }
}
