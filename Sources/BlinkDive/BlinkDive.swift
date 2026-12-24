import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI
import DiveCore

@main
enum BlinkDive {
    @MainActor static func main() {
        if let idx = CommandLine.arguments.firstIndex(of: "--cursor-watchdog"), idx + 1 < CommandLine.arguments.count,
           let parentPID = Int32(CommandLine.arguments[idx + 1]) {
            let marker = idx + 2 < CommandLine.arguments.count ? CommandLine.arguments[idx + 2] : ""
            SystemCursorGuard.runWatchdog(parentPID: parentPID, markerPath: marker)
            return
        }
        let app = NSApplication.shared
        if CommandLine.arguments.dropFirst().first == "--mcp" {
            if AppPreferencesStore().requiresStartSetup {
                FileHandle.standardError.write(Data("Open BlinkDive and complete the first-run guide before using MCP.\n".utf8))
                return
            }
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
    @ObservedObject var preferences: AppPreferences
    let pause: () -> Void
    let resume: () -> Void
    let stop: () -> Void

    private func t(_ en: String, _ zhHant: String, _ zhHans: String) -> String {
        switch preferences.appLanguage.resolved {
        case .zhHant: return zhHant
        case .zhHans: return zhHans
        default: return en
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .shadow(color: dotColor.opacity(0.6), radius: 4)
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .minimumScaleFactor(0.8)
                .foregroundStyle(.white)
                .lineLimit(1)
            if session.controlState == .paused {
                Button(action: resume) {
                    Text(t("Resume", "繼續", "继续"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255), in: Capsule())
                }
                .buttonStyle(.plain)
            } else if session.controlState == .active {
                Button(action: pause) {
                    Text(t("Pause", "暫停", "暂停"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255).opacity(0.28), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255).opacity(0.65), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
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
        .padding(.vertical, 6)
        .background(Color(red: 9 / 255, green: 12 / 255, blue: 20 / 255).opacity(0.95), in: Capsule())
        .overlay(Capsule().strokeBorder(borderColor, lineWidth: 1))
    }

    private var dotColor: Color {
        if session.controlState == .paused || session.status == "Paused" {
            return Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255)
        }
        if session.controlState == .active || !session.controlHint.isEmpty {
            return Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
        }
        return Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255)
    }

    private var borderColor: Color {
        if session.controlState == .paused || session.status == "Paused" {
            return Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255).opacity(0.55)
        }
        if !session.controlHint.isEmpty {
            return Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255).opacity(0.65)
        }
        return Color.white.opacity(0.14)
    }

    private var label: String {
        if session.controlState == .paused || session.status == "Paused" {
            return PauseKeyOption.pausedHint(language: preferences.appLanguage)
        }
        if !session.controlHint.isEmpty {
            return session.controlHint
        }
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
    private var startSetup: StartSetupController?
    private var updateWindow: UpdateWindowController?
    private var updateCheckInFlight = false
    private var launchUpdateCheckScheduled = false
    private var isRecordingShortcut = false
    var item: NSStatusItem!
    var monitors = [Any]()
    var timer: Timer?

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Like OpenAI Skydive, closing windows hides BlinkDive to the menu bar instead of quitting.
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if startSetup == nil { show() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        session.endActiveControl()
        updateWindow?.close()
        settingsWindow?.closeInstaBox()
    }

    private func t(_ en: String, _ zhHant: String, _ zhHans: String) -> String {
        switch preferences.appLanguage.resolved {
        case .zhHant: return zhHant
        case .zhHans: return zhHans
        default: return en
        }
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

        session.playReply = replies.play
        session.stopPlayback = replies.stop
        session.repliesEnabled = preferences.repliesEnabled
        rebuildStatusMenu()

        preferences.onIconChanged = { [weak self] style in
            self?.updateStatusBarIcon(style)
        }
        preferences.onRepliesChanged = { [weak self] enabled in
            self?.session.repliesEnabled = enabled
            self?.repliesMenuItem?.state = enabled ? .on : .off
        }
        preferences.onCheckUpdates = { [weak self] in
            self?.checkForUpdates(interactive: true)
        }
        preferences.onShortcutRecordingChanged = { [weak self] recording in
            self?.isRecordingShortcut = recording
        }
        preferences.onLanguageChanged = { [weak self] in
            self?.rebuildStatusMenu()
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
        let moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.persistPanelSnapPosition()
            }
        }
        monitors.append(moveObserver)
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
        let activityHost = NSHostingView(rootView: ActivityHud(
            session: session,
            preferences: preferences,
            pause: { [weak self] in self?.session.pauseForUserTakeover() },
            resume: { [weak self] in self?.session.resumeFromUserTakeover() },
            stop: { [weak self] in self?.stop() }
        ))
        activityPanel.contentView = activityHost
        session.mark = { [weak self] in self?.mark($0) }
        session.statusDidChange = { [weak self] in
            guard let self else { return }
            if self.session.controlState == .paused || !self.session.controlHint.isEmpty {
                self.showActivityHud()
            } else if self.panel.isVisible || self.session.controlState == .idle && !self.session.active {
                self.hideActivityHud()
            } else if self.activityPanel.isVisible {
                self.layoutActivityHud()
            }
            if let mark = self.lastMark { self.mark(mark) }
        }
        session.avoid = { [weak self] box in
            guard let primary = NSScreen.screens.first else { return }
            self?.moveAway(from: CGRect(x: box.minX, y: primary.frame.maxY - box.maxY,
                                        width: box.width, height: box.height))
        }
        session.showPanel = { [weak self] visible in
            guard let self else { return }
            if self.session.controlState == .paused { self.showActivityHud(); return }
            if visible {
                self.hideActivityHud()
                if !self.panel.isVisible {
                    let mode = AppPreferencesStore().keepFocusMode
                    self.presentPanel(activate: mode != .never)
                }
            } else if AppPreferencesStore().keepFocusMode == .always {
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
            if self.isRecordingShortcut { return event }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            if flags == .command, event.charactersIgnoringModifiers == "," {
                self.openSettings()
                return nil
            }
            if flags == .command, event.charactersIgnoringModifiers == "w" {
                if self.panel.isKeyWindow { self.hide() }
                else { NSApp.keyWindow?.performClose(nil) }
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
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self else { return }
            if self.isRecordingShortcut { return }
            let cg = event.cgEvent
            if cg?.getIntegerValueField(.eventSourceUserData) == SynthesizedEventTag.value
                || cg?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier) {
                return
            }
            if self.isShortcut(event) {
                if self.panel.isVisible { self.hide() } else { self.show() }
                return
            }
            if event.keyCode == 53 && (self.session.active || self.session.controlState != .idle) {
                self.stop()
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
                guard let self, self.startSetup == nil else { return }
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
        // A completed guide does not silently unlock a new signature or a revoked
        // system grant. Re-enter setup on a real missing mandatory capability.
        if AppPreferencesStore().requiresStartSetup ||
            !Desktop.isAccessibilityTrusted() || !Desktop.isScreenRecordingTrusted() {
            AppPreferencesStore().completedStartSetup = false
            let own = Int32(ProcessInfo.processInfo.processIdentifier)
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               frontmost.processIdentifier != own {
                lastExternalKeyboardOwner = frontmost
                if let window = try? Desktop.current() { lastExternalWindow = window }
            }
            let setup = StartSetupController { [weak self] in
                guard let self else { return }
                self.startSetup = nil
                self.preferences.reloadAfterSetup()
                self.rebuildStatusMenu()
                self.session.restoreSavedConnectionsIfAllowed()
                if ProcessInfo.processInfo.environment["BLINKDIVE_AUTOVOICE"] == nil {
                    self.show()
                }
                self.scheduleLaunchUpdateCheck()
            }
            startSetup = setup
            setup.show()
        } else {
            session.restoreSavedConnectionsIfAllowed()
            if ProcessInfo.processInfo.environment["BLINKDIVE_AUTOVOICE"] == nil {
                show()
                scheduleLaunchUpdateCheck()
            }
        }
    }

    private func rebuildStatusMenu() {
        let menu = NSMenu()
        let showItem = menu.addItem(withTitle: t("Show BlinkDive", "顯示 BlinkDive", "显示 BlinkDive"), action: #selector(show), keyEquivalent: "")
        showItem.target = self
        let voice = menu.addItem(withTitle: t("Speak Replies", "朗讀回覆", "朗读回复"), action: #selector(toggleReplies(_:)), keyEquivalent: "")
        voice.target = self
        voice.state = preferences.repliesEnabled ? .on : .off
        repliesMenuItem = voice

        let settingsItem = menu.addItem(withTitle: t("Settings…", "設定…", "设置…"), action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        let updateItem = menu.addItem(withTitle: t("Check for updates…", "檢查更新…", "检查更新…"), action: #selector(checkUpdatesAction), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(withTitle: t("Test Model with Sample Labels", "測試模型", "测试模型"), action: #selector(testModel), keyEquivalent: "").target = self
        menu.addItem(withTitle: t("Stop", "停止", "停止"), action: #selector(stop), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: t("Quit BlinkDive", "結束 BlinkDive", "退出 BlinkDive"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
    }

    @objc private func checkUpdatesAction() {
        if let setup = startSetup { setup.show(); return }
        checkForUpdates(interactive: true)
    }

    private func scheduleLaunchUpdateCheck() {
        guard !launchUpdateCheckScheduled else { return }
        launchUpdateCheckScheduled = true
        guard AppPreferencesStore().checkUpdatesOnLaunch else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            self?.checkForUpdates(interactive: false)
        }
    }

    private func checkForUpdates(interactive: Bool) {
        guard !updateCheckInFlight else { return }
        updateCheckInFlight = true
        if interactive {
            preferences.updateStatusText = t("Checking GitHub Releases…", "正在檢查 GitHub Releases…", "正在检查 GitHub Releases…")
            preferences.updateCheckBusy = true
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.updateCheckInFlight = false
                self.preferences.updateCheckBusy = false
            }
            let store = AppPreferencesStore()
            let skip = interactive ? "" : store.skippedUpdateVersion
            let status = await AppUpdater.checkLatest(skippedTag: skip)
            store.lastUpdateCheck = Date()
            let current = AppUpdater.currentVersion()
            switch status {
            case .updateAvailable(let release):
                self.preferences.updateStatusText = self.t(
                    "Update available: \(release.tagName)",
                    "有可用更新：\(release.tagName)",
                    "发现新版本：\(release.tagName)"
                )
                let ctrl = UpdateWindowController(
                    release: release,
                    currentVersion: current,
                    language: self.preferences.appLanguage,
                    onSkipVersion: { tag in
                        AppPreferencesStore().skippedUpdateVersion = tag
                    },
                    onQuitForInstall: {
                        NSApp.terminate(nil)
                    }
                )
                self.updateWindow = ctrl
                ctrl.show()
            case .skipped(let release):
                self.preferences.updateStatusText = self.t(
                    "Skipped \(release.tagName) (current v\(current.description)).",
                    "已略過 \(release.tagName)（目前 v\(current.description)）。",
                    "已跳过 \(release.tagName)（当前 v\(current.description)）。"
                )
            case .upToDate:
                self.preferences.updateStatusText = self.t(
                    "Up to date (v\(current.description)).",
                    "已是最新版本（v\(current.description)）。",
                    "已是最新版本（v\(current.description)）。"
                )
            case .failed(let msg):
                self.preferences.updateStatusText = self.t(
                    "Could not check updates: \(msg)",
                    "無法檢查更新：\(msg)",
                    "无法检查更新：\(msg)"
                )
            }
        }
    }

    private func persistPanelSnapPosition() {
        guard panel.isVisible, let area = panel.screen?.visibleFrame else { return }
        let rel = (panel.frame.midX - area.minX) / max(1, area.width)
        let snap: BarSnapPosition = rel < 0.33 ? .topLeft : (rel > 0.67 ? .topRight : .topCenter)
        AppPreferencesStore().barSnapPosition = snap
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
        guard event.type == .keyDown, !isRecordingShortcut else { return false }
        let binding = AppPreferencesStore().shortcutBinding
        guard let wantedCode = binding.keyCode, event.keyCode == wantedCode else { return false }
        // Mask strictly to primary modifiers so Caps Lock / Function / Numeric Pad never break the hotkey.
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        var expected: NSEvent.ModifierFlags = []
        if binding.modifiers.contains(.control) { expected.insert(.control) }
        if binding.modifiers.contains(.option) { expected.insert(.option) }
        if binding.modifiers.contains(.shift) { expected.insert(.shift) }
        if binding.modifiers.contains(.command) { expected.insert(.command) }
        return flags == expected
    }

    @objc func show() {
        if let setup = startSetup { setup.show(); return }
        let wasVisible = panel.isVisible
        if let area = activeScreen()?.visibleFrame {
            let snap = AppPreferencesStore().barSnapPosition
            let x: CGFloat
            switch snap {
            case .topLeft: x = area.minX + 16
            case .topRight: x = area.maxX - panel.frame.width - 16
            case .topCenter: x = area.midX - panel.frame.width / 2
            }
            let targetOrigin = CGPoint(x: x, y: area.maxY - 18 - panel.frame.height)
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
        ScreenEdgeGlowController.shared.showStartupPulse(on: activeScreen())
    }

    private func presentPanel(activate: Bool = true) {
        if let setup = startSetup { setup.show(); return }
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
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            layout.focusRequest += 1
        } else {
            panel.orderFrontRegardless()
        }
    }

    private func withdrawPanel() {
        let ownsForeground = NSWorkspace.shared.frontmostApplication?.processIdentifier
            == Int32(ProcessInfo.processInfo.processIdentifier)
        // A visible floating bar can survive switching to another app.
        // Restore only when this panel actually owns focus; never reactivate
        // its stale original owner over the user's new foreground app.
        let restore = ownsForeground ? (lastExternalKeyboardOwner ?? keyboardOwnerBeforePanel) : nil
        keyboardOwnerBeforePanel = nil
        panel.orderOut(nil)
        panel.alphaValue = 1
        session.noteKeyboardWindow(nil)
        session.setOverlayKeyboardOwnership(false)
        session.noteKeyboardTransition()
        if let app = restore, !app.isTerminated { app.activate() }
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
        if let setup = startSetup { setup.show(); return }
        if ProcessInfo.processInfo.environment["BLINKDIVE_AUTOVOICE"] == nil {
            show()
        }
        session.testModel()
    }

    @objc func openSettings() {
        if let setup = startSetup { setup.show(); return }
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

    private func layoutActivityHud() {
        guard let area = activeScreen()?.visibleFrame else { return }
        activityPanel.contentView?.layoutSubtreeIfNeeded()
        let fitted = activityPanel.contentView?.fittingSize.width ?? 320
        let width = min(max(fitted + 8, 220), area.width - 32)
        let height: CGFloat = 40
        activityPanel.setFrame(NSRect(x: area.maxX - width - 16, y: area.maxY - 18 - height, width: width, height: height), display: true)
    }

    private func showActivityHud() {
        layoutActivityHud()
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
        let controller = StartSetupController(previewOnly: true) { NSApp.terminate(nil) }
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
