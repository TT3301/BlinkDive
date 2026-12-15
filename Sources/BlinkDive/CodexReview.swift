import AppKit
import DiveCore
import SwiftUI

@MainActor
final class CodexReview {
    private let session = Session()
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 184),
                                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    private var result: ((String, Bool) -> Void)?
    private var timer: Timer?
    private var monitor: Any?
    private var localMonitor: Any?
    private var applicationObserver: NSObjectProtocol?

    func present(_ command: String, result: @escaping (String, Bool) -> Void) {
        self.result = result
        panel.title = "BlinkDive · Codex"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        let view = ReviewView(session: session, command: command,
                              preview: { [weak self] in self?.preview(command) },
                              cancel: { [weak self] in self?.cancel() })
        panel.contentView = NSHostingView(rootView: view)
        panel.setContentSize(NSSize(width: 440, height: 184))
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: area.maxX - 464, y: area.maxY - 24))
        }
        panel.orderFrontRegardless()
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
            panel.title = "BlinkDive · Codex · " + name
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(session.active ? session.status : "Switch to the target window, then choose Preview.")
            ScrollView {
                Text(session.proposal ?? command)
                    .fontWeight(.medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if !session.active {
                    Button("Preview", action: preview)
                }
                Spacer()
                Button("Cancel", action: cancel)
                if session.proposal != nil {
                    let revision = session.proposalRevision
                    Button("Confirm") { session.confirm(revision: revision) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }.padding(18)
    }
}
