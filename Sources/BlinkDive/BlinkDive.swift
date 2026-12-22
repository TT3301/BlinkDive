import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI
import DiveCore

@main
enum BlinkDive {
    @MainActor static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.dropFirst().first == "--mcp" {
            app.setActivationPolicy(.accessory)
            let tools = CodexTools()
            tools.start()
            withExtendedLifetime(tools) { app.run() }
            return
        }
        if CommandLine.arguments.contains("--setup-preview") {
            app.setActivationPolicy(.regular)
            let preview = SetupPreviewDelegate()
            app.delegate = preview
            withExtendedLifetime(preview) { app.run() }
            return
        }
        if CommandLine.arguments.contains("--cloud-preview") {
            app.setActivationPolicy(.accessory)
            let preview = CloudPreviewDelegate()
            app.delegate = preview
            withExtendedLifetime(preview) { app.run() }
            return
        }
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

private final class CommandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// Anchor the glow to the native cursor's hot spot. Keep the tip just off
// center so the arrow points inside a key without covering its digit.
private struct TargetMarker: View {
    static let margin: CGFloat = 52
    let left: Bool
    let above: Bool
    var caption: String = ""

    static func placement(for target: CGRect, on screens: [CGRect]) -> (target: CGRect, screen: CGRect)? {
        let center = CGPoint(x: target.midX, y: target.midY)
        if let screen = screens.first(where: { $0.contains(center) }) {
            return (target, screen)
        }

        // Window OCR can return a label whose center is offscreen or in a display gap.
        // Anchor the pointer to the largest visible part of that label.
        var best: (CGRect, CGRect)?
        var largestArea: CGFloat = 0
        for screen in screens {
            let visible = target.intersection(screen)
            let area = visible.width * visible.height
            if area > largestArea {
                best = (visible, screen)
                largestArea = area
            }
        }
        return best
    }

    var body: some View {
        let xDirection: CGFloat = left ? -1 : 1
        let yDirection: CGFloat = above ? -1 : 1
        GeometryReader { bounds in
            let size = bounds.size
            Circle()
                .strokeBorder(Color.white.opacity(0.92), lineWidth: 2)
                .background(Circle().fill(Color.black.opacity(0.18)))
                .frame(width: 24, height: 24)
                .shadow(color: Color.black.opacity(0.35), radius: 6, y: 2)
                .position(x: size.width / 2 + xDirection * min(9, size.width * 0.4),
                          y: size.height / 2 + yDirection * min(9, size.height * 0.4))
            if !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .position(x: size.width / 2, y: above ? size.height - 16 : 16)
            }
        }
        .padding(Self.margin)
        .accessibilityHidden(true)
    }
}

private struct ActivityHud: View {
    @ObservedObject var session: Session
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255))
                .frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Button(action: stop) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop")
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .background(Color(red: 5 / 255, green: 5 / 255, blue: 7 / 255).opacity(0.95), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
    }

    private var label: String {
        if session.status == "Paused" { return "Paused" }
        if !session.status.isEmpty, session.status != "Listening…" { return session.status }
        let live = !session.text.isEmpty ? session.text : session.heard
        if !live.isEmpty { return live }
        return session.listening ? "Listening…" : "Working…"
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = Session()
    let preferences = AppPreferences()
    private let layout = CommandLayout()
    private var keyboardOwnerBeforePanel: NSRunningApplication?
    private var lastExternalKeyboardOwner: NSRunningApplication?
    private var lastExternalWindow: DiveCore.Window?
    private let replies = SpokenReplies()
    private var settingsWindow: SettingsWindowController?
    private weak var repliesMenuItem: NSMenuItem?
    let panel = CommandPanel(contentRect: NSRect(x: 0, y: 0, width: 528, height: 96),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let markerPanel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
    private let marker = NSHostingView(rootView: TargetMarker(left: false, above: false))
    private let activityPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 38),
                                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private var lastMark: CGRect?
    private var lastEscapeAt: TimeInterval = 0
    private var resumeWork: DispatchWorkItem?
    private var startSetup: StartSetupController?
    var item: NSStatusItem!
    var monitors = [Any]()
    var timer: Timer?

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func applicationWillTerminate(_ notification: Notification) {
        settingsWindow?.closeInstaBox()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        preferences.applyAppearance()
        installMainMenu()
        // Predictive recognition loads its weights in the background so the
        // first voice command never pays the cold-start cost.
        EarlybirdLocalSTT.shared.warmLoadIfAvailable()
        // Test support: start a voice session automatically, used together
        // with BLINKDIVE_AUDIO_INJECT to exercise the voice pipeline on
        // machines without a microphone.
        if ProcessInfo.processInfo.environment["BLINKDIVE_AUTOVOICE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.session.toggleVoice()
                self?.show()
            }
        }

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarIcon(preferences.menuBarIcon)
        item.button?.setAccessibilityLabel("BlinkDive")
        item.button?.toolTip = "BlinkDive"

        let menu = NSMenu()
        menu.addItem(withTitle: "Show BlinkDive", action: #selector(show), keyEquivalent: "").target = self
        session.playReply = replies.play
        session.stopPlayback = replies.stop
        session.repliesEnabled = preferences.repliesEnabled
        let voice = menu.addItem(withTitle: "Speak Replies", action: #selector(toggleReplies(_:)), keyEquivalent: "")
        voice.target = self
        voice.state = preferences.repliesEnabled ? .on : .off
        repliesMenuItem = voice

        let settingsItem = menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(withTitle: "Test Model with Sample Labels", action: #selector(testModel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Stop", action: #selector(stop), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit BlinkDive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu

        preferences.onIconChanged = { [weak self] style in
            self?.updateStatusBarIcon(style)
        }
        preferences.onRepliesChanged = { [weak self] enabled in
            self?.session.repliesEnabled = enabled
            self?.repliesMenuItem?.state = enabled ? .on : .off
        }
        settingsWindow = SettingsWindowController(
            preferences: preferences,
            session: session,
            onTestModel: { [weak self] in self?.testModel() }
        )

        for overlay in [panel, markerPanel, activityPanel] {
            overlay.backgroundColor = .clear
            overlay.isOpaque = false
            overlay.hidesOnDeactivate = false
            overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            overlay.isReleasedWhenClosed = false
        }
        panel.level = .floating
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        let host = NSHostingView(rootView: CommandBar(session: session,
                                                      layout: layout,
                                                      dismiss: { [weak self] in self?.hide() },
                                                      resize: { [weak self] size in self?.resize(to: size) }))
        host.sizingOptions = []
        panel.contentView = host
        markerPanel.level = .statusBar
        markerPanel.ignoresMouseEvents = true
        markerPanel.hasShadow = false
        marker.sizingOptions = []
        markerPanel.contentView = marker
        activityPanel.level = .statusBar
        activityPanel.hasShadow = false
        activityPanel.contentView = NSHostingView(rootView: ActivityHud(session: session, stop: { [weak self] in self?.stop() }))
        session.mark = { [weak self] in self?.mark($0) }
        session.statusDidChange = { [weak self] in
            guard let self, let mark = self.lastMark else { return }
            self.mark(mark)
        }
        session.avoid = { [weak self] box in
            guard let primary = NSScreen.screens.first else { return }
            self?.moveAway(from: CGRect(x: box.minX, y: primary.frame.maxY - box.maxY,
                                        width: box.width, height: box.height))
        }
        session.showPanel = { [weak self] visible in
            guard let self else { return }
            if visible {
                self.hideActivityHud()
                if !self.panel.isVisible { self.presentPanel() }
            } else {
                self.withdrawPanel()
                if self.session.active { self.showActivityHud() }
            }
        }
        session.openModelsSettings = { [weak self] in
            self?.openSettings()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                NotificationCenter.default.post(name: Notification.Name("BlinkDiveOpenModelsTab"), object: nil)
            }
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command, event.charactersIgnoringModifiers == "," {
                self.openSettings()
                return nil
            }
            if self.isShortcut(event) {
                if self.panel.isVisible { self.hide() } else { self.show() }
                return nil
            }
            guard self.panel.isKeyWindow else { return event }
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
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel, .mouseMoved],
                                                            handler: { [weak self] event in
            guard let self else { return }
            let cg = event.cgEvent
            if cg?.getIntegerValueField(.eventSourceUserData) == SynthesizedEventTag.value
                || cg?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier) {
                return
            }
            if self.isShortcut(event) {
                if self.panel.isVisible { self.hide() } else { self.show() }
            } else if event.type == .keyDown, event.keyCode == 53 {
                let now = ProcessInfo.processInfo.systemUptime
                if now - self.lastEscapeAt <= 1 {
                    self.stop()
                }
                self.lastEscapeAt = now
            } else if self.session.active {
                if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
                    UserTakeover.buttonHeld = true
                }
                if event.type == .leftMouseUp || event.type == .rightMouseUp || event.type == .otherMouseUp {
                    UserTakeover.buttonHeld = false
                }
                self.session.noteUserTakeover()
                self.resumeWork?.cancel()
                guard !UserTakeover.buttonHeld else { return }
                let work = DispatchWorkItem { [weak self] in
                    self?.session.resumeAfterUserPause()
                }
                self.resumeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
            }
        }) { monitors.append(monitor) }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            let monitor = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let active = name == NSWorkspace.didActivateApplicationNotification
                    let own = Int32(ProcessInfo.processInfo.processIdentifier)
                    if active, app.processIdentifier != own {
                        self.lastExternalKeyboardOwner = app
                        if let window = try? Desktop.current() { self.lastExternalWindow = window }
                    }
                    self.session.applicationChanged(pid: app.processIdentifier, active: active)
                }
            }
            monitors.append(monitor)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let own = Int32(ProcessInfo.processInfo.processIdentifier)
                if let frontmost = NSWorkspace.shared.frontmostApplication,
                   frontmost.processIdentifier != own {
                    self.lastExternalKeyboardOwner = frontmost
                    if let window = try? Desktop.current() { self.lastExternalWindow = window }
                }
                self.session.trackWindow()
                self.refreshTaskCloud()
            }
        }
        session.noteFirstRunIfNeeded(
            accessibilityTrusted: Desktop.isAccessibilityTrusted(),
            screenRecordingAllowed: Desktop.isScreenRecordingTrusted()
        )
        if !AppPreferencesStore().sawStartSetup {
            let own = Int32(ProcessInfo.processInfo.processIdentifier)
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               frontmost.processIdentifier != own {
                lastExternalKeyboardOwner = frontmost
                if let window = try? Desktop.current() { lastExternalWindow = window }
            }
            let setup = StartSetupController { [weak self] in
                self?.startSetup = nil
                if ProcessInfo.processInfo.environment["BLINKDIVE_AUTOVOICE"] == nil {
                    self?.show()
                }
            }
            startSetup = setup
            setup.show()
        } else if ProcessInfo.processInfo.environment["BLINKDIVE_AUTOVOICE"] == nil {
            show()
        }
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "BlinkDive")
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit BlinkDive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        let fullScreen = NSMenuItem(title: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        windowMenu.addItem(fullScreen)
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    private func updateStatusBarIcon(_ style: MenuBarIconStyle) {
        item.button?.image = AppPreferences.statusBarImage(for: style)
    }

    private func activeScreen() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func isShortcut(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == 49 &&
            event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.control, .option]
    }

    @objc func show() {
        let wasVisible = panel.isVisible
        if let area = activeScreen()?.visibleFrame {
            let targetOrigin = CGPoint(x: area.midX - panel.frame.width / 2, y: area.maxY - 18 - panel.frame.height)
            if !wasVisible && !reduceMotion {
                panel.setFrameOrigin(CGPoint(x: targetOrigin.x, y: targetOrigin.y + 6))
                panel.alphaValue = 0
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    context.allowsImplicitAnimation = true
                    panel.animator().alphaValue = 1
                    panel.animator().setFrameOrigin(targetOrigin)
                }
            } else {
                panel.setFrameOrigin(targetOrigin)
                panel.alphaValue = 1
            }
        }
        presentPanel()
    }

    private func presentPanel() {
        let own = Int32(ProcessInfo.processInfo.processIdentifier)
        let frontmost = NSWorkspace.shared.frontmostApplication
        if let frontmost, frontmost.processIdentifier != own {
            keyboardOwnerBeforePanel = frontmost
        } else {
            keyboardOwnerBeforePanel = lastExternalKeyboardOwner
        }
        session.noteKeyboardWindow((try? Desktop.current()) ?? lastExternalWindow)
        session.setOverlayKeyboardOwnership(true)
        session.noteKeyboardTransition()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        layout.focusRequest += 1
    }

    private func withdrawPanel() {
        panel.orderOut(nil)
        panel.alphaValue = 1
        session.noteKeyboardWindow(nil)
        session.setOverlayKeyboardOwnership(false)
        session.noteKeyboardTransition()
        if let app = keyboardOwnerBeforePanel {
            keyboardOwnerBeforePanel = nil
            app.activate()
        }
    }

    private func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0, panel.frame.size != size else { return }
        let old = panel.frame
        var frame = NSRect(x: old.midX - size.width / 2, y: old.maxY - size.height,
                           width: size.width, height: size.height)
        if let screen = panel.screen {
            frame = panel.constrainFrameRect(frame, to: screen)
        }
        if panel.isVisible && !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
        panel.invalidateShadow()
        moveAway(from: markerPanel.isVisible ? markerPanel.frame : nil)
    }

    private func moveAway(from target: CGRect?) {
        guard let target, target.intersects(panel.frame), let area = panel.screen?.visibleFrame else { return }
        let top = area.maxY - panel.frame.height - 18
        let bottom = area.minY + 18
        let origin = CGPoint(x: panel.frame.minX, y: target.midY > area.midY ? bottom : top)
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrameOrigin(origin)
            }
        } else {
            panel.setFrameOrigin(origin)
        }
    }

    @objc func stop() { session.stop() }

    @objc func toggleReplies(_ sender: NSMenuItem) {
        preferences.repliesEnabled.toggle()
    }

    @objc func testModel() {
        if ProcessInfo.processInfo.environment["BLINKDIVE_AUTOVOICE"] == nil {
            show()
        }
        session.testModel()
    }

    @objc func openSettings() {
        if panel.isVisible || session.active {
            session.stop("")
            withdrawPanel()
        }
        settingsWindow?.show()
    }

    func hide() {
        session.dismiss()
        withdrawPanel()
    }

    func mark(_ box: CGRect?) {
        lastMark = box
        let screens = NSScreen.screens.map(\.frame)
        guard let box, let primary = screens.first else {
            if session.busy {
                refreshTaskCloud()
            } else {
                markerPanel.orderOut(nil)
            }
            return
        }
        let label = CGRect(x: box.minX, y: primary.maxY - box.maxY,
                           width: box.width, height: box.height)
        guard let (target, screen) = TargetMarker.placement(for: label, on: screens) else {
            markerPanel.orderOut(nil)
            return
        }
        let frame = target.insetBy(dx: -TargetMarker.margin, dy: -TargetMarker.margin)
        let caption = session.status == "Listening…" ? "" : session.status
        marker.rootView = TargetMarker(left: frame.maxX > screen.maxX,
                                       above: frame.minY < screen.minY,
                                       caption: caption)
        let wasVisible = markerPanel.isVisible
        if wasVisible && !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                markerPanel.animator().setFrame(frame, display: true)
            }
        } else {
            markerPanel.setFrame(frame, display: true)
            if !wasVisible && !reduceMotion {
                markerPanel.alphaValue = 0
                markerPanel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    markerPanel.animator().alphaValue = 1
                }
            } else {
                markerPanel.alphaValue = 1
                markerPanel.orderFrontRegardless()
            }
        }
        moveAway(from: frame)
    }

    private func refreshTaskCloud() {
        if lastMark == nil { markerPanel.orderOut(nil) }
    }

    private func showActivityHud() {
        guard let area = activeScreen()?.visibleFrame else { return }
        let width: CGFloat = 320
        let height: CGFloat = 38
        activityPanel.setFrame(NSRect(x: area.maxX - width - 16, y: area.maxY - 18 - height, width: width, height: height), display: true)
        activityPanel.orderFrontRegardless()
    }

    private func hideActivityHud() {
        activityPanel.orderOut(nil)
    }
}

@MainActor
private final class SetupPreviewDelegate: NSObject, NSApplicationDelegate {
    private var setup: StartSetupController?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = StartSetupController { NSApp.terminate(nil) }
        setup = controller
        controller.show()
    }
}

@MainActor
private final class CloudPreviewDelegate: NSObject, NSApplicationDelegate {
    private let markerPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 88, height: 72),
                                      styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
    func applicationDidFinishLaunching(_ notification: Notification) {
        let shot = CommandLine.arguments.drop(while: { $0 != "--cloud-preview" }).dropFirst().first
        markerPanel.backgroundColor = .clear
        markerPanel.isOpaque = false
        markerPanel.level = .statusBar
        markerPanel.ignoresMouseEvents = true
        markerPanel.hasShadow = false
        markerPanel.contentView = NSHostingView(rootView: TargetMarker(left: false, above: false))
        if let screen = NSScreen.main {
                markerPanel.setFrame(NSRect(x: screen.frame.midX - 105, y: screen.frame.midY - 88, width: 210, height: 176), display: true)
        }
        markerPanel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            Self.capture(shot, name: "mac-cloud-acting.png")
            NSApp.terminate(nil)
        }
    }

    private static func capture(_ directory: String?, name: String) {
        guard let directory else { return }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = (directory as NSString).appendingPathComponent(name)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", path]
        try? task.run()
        task.waitUntilExit()
    }
}
