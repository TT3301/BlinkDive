import AppKit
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
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

private final class CommandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// Keep the arrow and the outline in the same click-through window. The tip
// touches an outside corner so it never obscures the middle of a small key.
private struct TargetMarker: View {
    static let margin: CGFloat = 28
    let left: Bool
    let above: Bool

    var body: some View {
        let cursor = NSCursor.arrow
        let x = cursor.image.size.width / 2 - cursor.hotSpot.x
        let y = cursor.image.size.height / 2 - cursor.hotSpot.y
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.black.opacity(0.55), lineWidth: 4)
            .overlay(RoundedRectangle(cornerRadius: 7).inset(by: 1)
                .stroke(Color.mint, lineWidth: 2))
            .overlay {
                GeometryReader { bounds in
                    Image(nsImage: cursor.image)
                        .scaleEffect(x: left ? -1 : 1, y: above ? -1 : 1)
                        .position(x: left ? 4 - x : bounds.size.width - 4 + x,
                                  y: above ? 4 - y : bounds.size.height - 4 + y)
                }
            }
            .padding(Self.margin)
            .accessibilityHidden(true)
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = Session()
    let preferences = AppPreferences()
    private let replies = SpokenReplies()
    private var settingsWindow: SettingsWindowController?
    private weak var repliesMenuItem: NSMenuItem?
    let panel = CommandPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 48),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let ring = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
    private let marker = NSHostingView(rootView: TargetMarker(left: false, above: false))
    var item: NSStatusItem!
    var monitors = [Any]()
    var timer: Timer?

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        preferences.applyAppearance()
        installMainMenu()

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
        marker.sizingOptions = []
        ring.contentView = marker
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
                panel.makeKeyAndOrderFront(nil)
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    context.allowsImplicitAnimation = true
                    panel.animator().alphaValue = 1
                    panel.animator().setFrameOrigin(targetOrigin)
                }
                return
            }
            panel.setFrameOrigin(targetOrigin)
        }
        panel.alphaValue = 1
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
        moveAway(from: ring.isVisible ? ring.frame : nil)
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
        show()
        session.testModel()
    }

    @objc func openSettings() {
        if panel.isVisible || session.active {
            session.stop("")
            panel.orderOut(nil)
        }
        settingsWindow?.show()
    }

    func hide() {
        session.dismiss()
        panel.orderOut(nil)
    }

    func mark(_ box: CGRect?) {
        guard let box, let primary = NSScreen.screens.first else {
            ring.orderOut(nil)
            return
        }
        let outline = CGRect(x: box.minX, y: primary.frame.maxY - box.maxY,
                             width: box.width, height: box.height).insetBy(dx: -7, dy: -5)
        let frame = outline.insetBy(dx: -TargetMarker.margin, dy: -TargetMarker.margin)
        let center = CGPoint(x: outline.midX, y: outline.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? primary
        marker.rootView = TargetMarker(left: frame.maxX > screen.frame.maxX,
                                       above: frame.minY < screen.frame.minY)
        let wasVisible = ring.isVisible
        if wasVisible && !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ring.animator().setFrame(frame, display: true)
            }
        } else {
            ring.setFrame(frame, display: true)
            if !wasVisible && !reduceMotion {
                ring.alphaValue = 0
                ring.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    ring.animator().alphaValue = 1
                }
            } else {
                ring.alphaValue = 1
                ring.orderFrontRegardless()
            }
        }
        moveAway(from: frame)
    }
}
