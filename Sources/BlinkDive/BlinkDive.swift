import AppKit
import SwiftUI
import DiveCore

@main
enum BlinkDive {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

private final class CommandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = Session()
    private let replies = SpokenReplies()
    let panel = CommandPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 48),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let ring = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
    var item: NSStatusItem!
    var monitors = [Any]()
    var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let icon = NSImage(named: "BlinkDiveTemplate") ??
            NSImage(systemSymbolName: "scope", accessibilityDescription: "BlinkDive")
        icon?.isTemplate = true
        icon?.size = NSSize(width: 18, height: 18)
        item.button?.image = icon
        item.button?.setAccessibilityLabel("BlinkDive")
        item.button?.toolTip = "BlinkDive"
        let menu = NSMenu()
        menu.addItem(withTitle: "Show BlinkDive", action: #selector(show), keyEquivalent: "").target = self
        session.playReply = replies.play
        session.stopPlayback = replies.stop
        session.repliesEnabled = !UserDefaults.standard.bool(forKey: "MuteSpokenReplies")
        let voice = menu.addItem(withTitle: "Speak Replies", action: #selector(toggleReplies(_:)), keyEquivalent: "")
        voice.target = self
        voice.state = session.repliesEnabled ? .on : .off
        menu.addItem(withTitle: "Model Settings…", action: #selector(configure), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Test Model with Sample Labels", action: #selector(testModel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Stop", action: #selector(stop), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit BlinkDive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu

        for overlay in [panel, ring] {
            overlay.backgroundColor = .clear
            overlay.isOpaque = false
            overlay.hidesOnDeactivate = false
            overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            overlay.isReleasedWhenClosed = false
        }
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        let host = NSHostingView(rootView: CommandBar(session: session,
                                                      dismiss: { [weak self] in self?.hide() },
                                                      resize: { [weak self] size in self?.resize(to: size) }))
        host.sizingOptions = []
        panel.contentView = host
        ring.level = .statusBar
        ring.ignoresMouseEvents = true
        ring.hasShadow = false
        ring.contentView = NSHostingView(rootView: RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.black.opacity(0.55), lineWidth: 4)
            .overlay(RoundedRectangle(cornerRadius: 7).inset(by: 1)
                .stroke(Color.mint, lineWidth: 2)))
        session.mark = { [weak self] in self?.mark($0) }
        session.avoid = { [weak self] box in
            guard let primary = NSScreen.screens.first else { return }
            self?.moveAway(from: CGRect(x: box.minX, y: primary.frame.maxY - box.maxY,
                                        width: box.width, height: box.height))
        }
        session.showPanel = { [weak self] visible in
            guard let self else { return }
            if visible {
                if !self.panel.isVisible { self.panel.orderFrontRegardless() }
            } else {
                self.panel.orderOut(nil)
            }
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            if self.isShortcut(event) {
                self.hide()
                return nil
            }
            if event.keyCode == 53 {
                if self.session.active {
                    self.stop()
                } else {
                    self.hide()
                }
                return nil
            }
            return event
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel],
                                                            handler: { [weak self] event in
            guard let self else { return }
            if event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier) {
                return
            }
            if self.isShortcut(event) {
                if self.panel.isVisible { self.hide() } else { self.show() }
            } else if self.session.active {
                self.stop()
            }
        }) { monitors.append(monitor) }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            let monitor = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                MainActor.assumeIsolated {
                    self?.session.applicationChanged(pid: app.processIdentifier,
                                                     active: name == NSWorkspace.didActivateApplicationNotification)
                }
            }
            monitors.append(monitor)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.session.trackWindow() }
        }
        show()
    }

    private func isShortcut(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == 49 &&
            event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.control, .option]
    }

    @objc func show() {
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: area.midX - panel.frame.width / 2, y: area.maxY - 18 - panel.frame.height))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    private func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0, panel.frame.size != size else { return }
        let old = panel.frame
        var frame = NSRect(x: old.midX - size.width / 2, y: old.maxY - size.height,
                           width: size.width, height: size.height)
        if let screen = panel.screen {
            frame = panel.constrainFrameRect(frame, to: screen)
        }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
        moveAway(from: ring.isVisible ? ring.frame : nil)
    }

    private func moveAway(from target: CGRect?) {
        guard let target, target.intersects(panel.frame), let area = panel.screen?.visibleFrame else { return }
        let top = area.maxY - panel.frame.height - 18
        let bottom = area.minY + 18
        panel.setFrameOrigin(CGPoint(x: panel.frame.minX, y: target.midY > area.midY ? bottom : top))
    }

    @objc func stop() { session.stop() }

    @objc func toggleReplies(_ sender: NSMenuItem) {
        session.repliesEnabled.toggle()
        sender.state = session.repliesEnabled ? .on : .off
        UserDefaults.standard.set(!session.repliesEnabled, forKey: "MuteSpokenReplies")
    }

    @objc func testModel() {
        show()
        session.testModel()
    }

    @objc func configure() {
        hide()
        defer { show() }
        // AppKit holds the pop-up target and field delegate weakly.
        let settings = ModelSettings()
        withExtendedLifetime(settings) {
            settings.show(for: session)
        }
    }

    func hide() {
        session.dismiss()
        panel.orderOut(nil)
    }

    func mark(_ box: CGRect?) {
        guard let box, let primary = NSScreen.screens.first else { ring.orderOut(nil); return }
        let frame = CGRect(x: box.minX, y: primary.frame.maxY - box.maxY,
                           width: box.width, height: box.height)
        ring.setFrame(frame.insetBy(dx: -7, dy: -5), display: true)
        moveAway(from: ring.frame)
        ring.orderFrontRegardless()
    }
}
