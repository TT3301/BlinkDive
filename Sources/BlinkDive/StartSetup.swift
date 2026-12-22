import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import DiveCore
import SwiftUI

/// Skydive-aligned 5-step interactive onboarding for macOS.
/// Zero Keychain or ~/.codex/auth.json reads happen before explicit user consent.
@MainActor
final class StartSetupController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let onFinished: () -> Void

    init(onFinished: @escaping () -> Void) {
        self.onFinished = onFinished
    }

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let root = StartSetupView(finish: { [weak self] in self?.finish() })
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        let size = NSSize(width: 740, height: 612)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "BlinkDive"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.contentView = hosting
        win.isReleasedWhenClosed = false
        win.isOpaque = true
        win.backgroundColor = .windowBackgroundColor
        win.delegate = self
        win.center()
        window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        finish()
    }

    private func finish() {
        AppPreferencesStore().sawStartSetup = true
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        onFinished()
    }
}

private struct StartSetupView: View {
    let finish: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step = 0
    @State private var lang: AppUILanguage = AppPreferencesStore().appLanguage
    @State private var demoAct = 0
    @State private var demoPlaying = true
    @State private var waveTick = 0
    @State private var auraPulse = false

    @State private var accessibility = Desktop.isAccessibilityTrusted()
    @State private var screen = Desktop.isScreenRecordingTrusted()
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

    @State private var codexAllowed = CodexPrivacy.hasCredentialConsent()
    @State private var codexDeclined = CodexPrivacy.hasDeclinedCredentials()
    @State private var codexVoiceOptIn = AppPreferencesStore().codexVoiceAssist

    @State private var chosenShortcut: ShortcutBinding = AppPreferencesStore().shortcutBinding
    @State private var isRecording = false
    @State private var shortcutNote = ""
    @State private var recorderMonitor: Any?

    private let lastStep = 4
    private let skyBlue = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
    private let indigo = Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255)
    private let emerald = Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255)

    private func t(_ en: String, _ zhHant: String, _ zhHans: String) -> String {
        switch lang.resolved {
        case .zhHant: return zhHant
        case .zhHans: return zhHans
        default: return en
        }
    }

    private var canvasBg: Color {
        colorScheme == .dark ? Color(red: 21 / 255, green: 21 / 255, blue: 24 / 255) : .white
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color(red: 34 / 255, green: 34 / 255, blue: 38 / 255) : Color(red: 245 / 255, green: 245 / 255, blue: 247 / 255)
    }

    private var lineColor: Color {
        colorScheme == .dark ? Color(red: 52 / 255, green: 52 / 255, blue: 59 / 255) : Color(red: 220 / 255, green: 220 / 255, blue: 226 / 255)
    }

    var body: some View {
        VStack(spacing: 0) {
            topChrome
                .padding(.horizontal, 28)
                .padding(.top, 26)
                .padding(.bottom, 12)

            Group {
                switch step {
                case 0: choreographyStep
                case 1: permissionsStep
                case 2: privacyCodexStep
                case 3: shortcutStep
                default: readyStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 30)
            .animation(reduceMotion ? .none : .easeOut(duration: 0.24), value: step)

            footerNav
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .overlay(alignment: .top) { Rectangle().fill(lineColor).frame(height: 1) }
        }
        .frame(width: 740, height: 612)
        .background(canvasBg)
        .onAppear {
            refreshPermissions()
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                    auraPulse = true
                }
            }
        }
        .onDisappear {
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
        .task(id: step == 1) {
            guard step == 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1000))
                refreshPermissions()
            }
        }
        .task(id: demoPlaying && step == 0) {
            guard demoPlaying && step == 0 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2500))
                guard !Task.isCancelled, demoPlaying, step == 0 else { return }
                withAnimation(reduceMotion ? .none : .easeOut(duration: 0.35)) {
                    demoAct = (demoAct + 1) % 3
                }
            }
        }
        .task(id: demoPlaying && step == 0 && !reduceMotion) {
            guard demoPlaying && step == 0 && !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                waveTick += 1
            }
        }
    }

    // MARK: - Top Chrome

    private var topChrome: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(red: 11 / 255, green: 12 / 255, blue: 16 / 255))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                setupBirdGlyph(size: 17)
            }
            .frame(width: 28, height: 28)
            Text("BlinkDive")
                .font(.system(size: 14.5, weight: .semibold))
            Spacer()
            HStack(spacing: 2) {
                langPill("EN", .english)
                langPill("繁", .zhHant)
                langPill("简", .zhHans)
            }
            .padding(2)
            .background(cardBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(lineColor, lineWidth: 1))
        }
    }

    private func langPill(_ title: String, _ choice: AppUILanguage) -> some View {
        let active = lang.resolved == choice
        return Button {
            lang = choice
            AppPreferencesStore().appLanguage = choice
        } label: {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? canvasBg : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 0: Skydive Choreography Stage

    private var choreographyStep: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(t("MEET BLINKDIVE", "認識 BLINKDIVE", "认识 BLINKDIVE"))
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.3)
                    .foregroundStyle(skyBlue)
                Text(t("Talk or type. Watch it act on your Mac.", "說一句或打一行，直接幫你操作 Mac。", "说一句或打一行，直接帮你操作 Mac。"))
                    .font(.system(size: 25, weight: .semibold))
                Text(t(
                    "A calm floating companion that lives in your menu bar and moves straight to the control you mean.",
                    "安靜浮動在螢幕上方的智慧夥伴，關閉視窗時常駐選單列隨時待命。",
                    "安静浮动在屏幕顶部的智能伙伴，关闭窗口时常驻菜单栏随时待命。"
                ))
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 540)
            }

            // Animated mini macOS stage
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(red: 12 / 255, green: 14 / 255, blue: 20 / 255))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(red: 42 / 255, green: 47 / 255, blue: 66 / 255), lineWidth: 1))

                // Ambient Skydive sky-blue/indigo aura
                Ellipse()
                    .fill(RadialGradient(colors: [skyBlue.opacity(0.45), indigo.opacity(0.22), .clear], center: .center, startRadius: 10, endRadius: 165))
                    .frame(width: 340, height: 220)
                    .offset(y: -85)
                    .opacity(reduceMotion ? 0.5 : (auraPulse ? 0.85 : 0.38))

                // Mini Settings Window
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Circle().fill(Color.white.opacity(0.24)).frame(width: 8, height: 8)
                        Circle().fill(Color.white.opacity(0.24)).frame(width: 8, height: 8)
                        Circle().fill(Color.white.opacity(0.24)).frame(width: 8, height: 8)
                        Text(t("System Settings · Displays", "系統設定 · 顯示器", "系统设置 · 显示器"))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .padding(.leading, 6)
                        Spacer()
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t("Dark Mode", "深色模式", "深色模式"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white)
                            Text(t("Reduce glare while working at night", "降低夜間工作時的螢幕眩光", "降低夜间工作时的屏幕眩光"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.white.opacity(0.58))
                        }
                        Spacer()
                        ZStack(alignment: demoAct == 2 ? .trailing : .leading) {
                            Capsule()
                                .fill(demoAct == 2 ? emerald : Color(red: 82 / 255, green: 82 / 255, blue: 91 / 255))
                                .frame(width: 40, height: 22)
                            Circle()
                                .fill(.white)
                                .frame(width: 16, height: 16)
                                .padding(3)
                        }
                        .overlay {
                            if demoAct == 2 {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(skyBlue, lineWidth: 2.2)
                                    .padding(-5)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(red: 32 / 255, green: 36 / 255, blue: 50 / 255), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 150, height: 8)
                        .padding(.horizontal, 12)
                        .padding(.top, 2)
                }
                .padding(14)
                .frame(width: 410, height: 148)
                .background(Color(red: 23 / 255, green: 26 / 255, blue: 36 / 255), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
                .offset(y: 44)

                // Floating top-center pill
                VStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(RadialGradient(colors: [skyBlue.opacity(0.75), indigo.opacity(0.35), .clear], center: .center, startRadius: 6, endRadius: 28))
                            .frame(width: 52, height: 52)
                            .scaleEffect(reduceMotion ? 1 : (auraPulse ? 1.15 : 0.92))
                        Circle()
                            .fill(Color(red: 11 / 255, green: 12 / 255, blue: 16 / 255))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 1.2))
                            .frame(width: 38, height: 38)
                        setupBirdGlyph(size: 18)
                    }
                    HStack(spacing: 9) {
                        HStack(spacing: 2.5) {
                            ForEach(0..<5, id: \.self) { i in
                                let phase = abs(sin(Double(waveTick) * 0.5 + Double(i) * 0.9))
                                let h: CGFloat = demoAct == 1 ? (5 + CGFloat(phase) * 10) : (demoAct == 2 ? (4 + CGFloat(phase) * 5) : 4)
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(i == 2 ? indigo : skyBlue)
                                    .frame(width: 2.5, height: h)
                            }
                        }
                        .frame(height: 15)
                        Text(demoTranscript)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white)
                        if demoAct == 2 {
                            Text("✓")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(emerald)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(emerald.opacity(0.2), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color(red: 12 / 255, green: 13 / 255, blue: 18 / 255).opacity(0.92), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
                }
                .offset(y: -86)

                // Gliding pointer
                if demoAct >= 1 {
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                        .offset(x: demoAct == 1 ? 120 : 158, y: demoAct == 1 ? 18 : 42)
                }

                // Menu-bar resident badge
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(t("Closing hides to menu bar · Quit from icon", "關閉隱藏至選單列 · 從圖示結束", "关闭隐藏到菜单栏 · 从图标退出"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.white.opacity(0.76))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .padding(10)
                    }
                }
            }
            .frame(height: 274)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            // Act controls
            HStack(spacing: 8) {
                actPill(0, t("1 · Summon", "1 · 喚起", "1 · 唤起"))
                actPill(1, t("2 · Speak", "2 · 說話", "2 · 说话"))
                actPill(2, t("3 · Watch & stop", "3 · 執行與停止", "3 · 执行与停止"))
                Button(demoPlaying ? t("Pause", "暫停", "暂停") : t("Play", "播放", "播放")) {
                    demoPlaying.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var demoTranscript: String {
        switch demoAct {
        case 0: return t("Press \(chosenShortcut.displaySymbols)", "按下 \(chosenShortcut.displaySymbols)", "按下 \(chosenShortcut.displaySymbols)")
        case 1: return t("“Turn on Dark Mode”", "「開啟深色模式」", "“开启深色模式”")
        default: return t("Dark Mode enabled · Esc × 2 stops", "已開啟深色模式 · 連按 Esc 停止", "已开启深色模式 · 连按 Esc 停止")
        }
    }

    private func actPill(_ idx: Int, _ label: String) -> some View {
        let active = demoAct == idx
        return Button {
            withAnimation(reduceMotion ? .none : .easeOut(duration: 0.3)) { demoAct = idx }
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(cardBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(active ? skyBlue : lineColor, lineWidth: active ? 1.4 : 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 1: Permissions + Draggable Icon

    private var permissionsStep: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(t("Allow macOS permissions", "開啟 macOS 權限", "开启 macOS 权限"))
                    .font(.system(size: 24, weight: .semibold))
                Text(t(
                    "Grant each permission when ready. Typing still works even if you skip the microphone.",
                    "依需要開啟權限。略過麥克風仍可隨時打字操作。",
                    "按需要开启权限。跳过麦克风仍可随时打字操作。"
                ))
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }

            VStack(spacing: 0) {
                permissionRow(
                    title: t("Accessibility", "輔助使用", "辅助功能"),
                    detail: t("Lets BlinkDive click buttons and type text.", "讓 BlinkDive 能點擊按鈕與輸入文字。", "让 BlinkDive 能点击按钮与输入文字。"),
                    granted: accessibility
                ) {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    openPrivacy("Privacy_Accessibility")
                }
                Divider().overlay(lineColor)
                permissionRow(
                    title: t("Screen Recording", "螢幕錄製", "屏幕录制"),
                    detail: t("Lets BlinkDive read labels inside the front window.", "讓 BlinkDive 能辨識目前視窗的文字與控制項。", "让 BlinkDive 能识别当前窗口的文字与控件。"),
                    granted: screen
                ) {
                    _ = CGRequestScreenCaptureAccess()
                    openPrivacy("Privacy_ScreenCapture")
                }
                Divider().overlay(lineColor)
                permissionRow(
                    title: t("Microphone", "麥克風", "麦克风"),
                    detail: t("Used only while you press voice dictation.", "僅在你啟動語音聽寫時使用。", "仅在你启动语音听写时使用。"),
                    granted: microphone
                ) {
                    Task { microphone = await AVCaptureDevice.requestAccess(for: .audio) }
                }
            }
            .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(lineColor, lineWidth: 1))

            // Skydive-style draggable app icon card
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 11 / 255, green: 12 / 255, blue: 16 / 255))
                        .frame(width: 46, height: 46)
                    setupBirdGlyph(size: 24)
                }
                .onDrag {
                    NSItemProvider(object: Bundle.main.bundleURL as NSURL)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(t("Missing from System Settings?", "清單中找不到 BlinkDive？", "列表中找不到 BlinkDive？"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(t(
                        "Drag this BlinkDive icon directly into the Accessibility or Screen Recording list.",
                        "直接將左側圖示拖進「輔助使用」或「螢幕錄製」清單即可加入。",
                        "直接将左侧图标拖进“辅助功能”或“屏幕录制”列表即可添加。"
                    ))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
            .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(skyBlue.opacity(0.6)))
        }
        .frame(maxWidth: 590)
    }

    private func permissionRow(title: String, detail: String, granted: Bool, allow: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(granted ? emerald : Color.secondary.opacity(0.35))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text(t("Ready", "已允許", "已允许"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(emerald)
            } else {
                Button(t("Allow", "允許", "允许"), action: allow)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - Step 2: Privacy & Codex Credentials (Opt-In)

    private var privacyCodexStep: some View {
        let authExists = CodexPrivacy.codexAuthFileExists()
        return VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(t("Privacy & Codex credentials", "隱私與 Codex 憑證", "隐私与 Codex 凭证"))
                    .font(.system(size: 24, weight: .semibold))
                Text(t(
                    "BlinkDive never reads your Keychain or Codex login before you choose here.",
                    "BlinkDive 絕不會在啟動前讀取你的鑰匙圈或 Codex 登入，一切由你在這裡決定。",
                    "BlinkDive 绝不会在启动前读取你的钥匙串或 Codex 登录，一切由你在这里决定。"
                ))
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }

            HStack(spacing: 8) {
                shieldPill(t("Local Keychain only", "僅限本機鑰匙圈", "仅限本地钥匙串"))
                shieldPill(t("Never uploaded to BlinkDive", "絕不上傳至 BlinkDive", "绝不上传到 BlinkDive"))
                shieldPill(t("OpenAI endpoints only", "僅直連 OpenAI", "仅直连 OpenAI"))
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("~/.codex/auth.json")
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                    Spacer()
                    Text(codexAllowed
                         ? t("Allowed", "已允許", "已允许")
                         : (codexDeclined
                            ? t("Kept off", "維持關閉", "保持关闭")
                            : (authExists
                               ? t("Detected · not read", "已偵測 · 尚未讀取", "已检测 · 尚未读取")
                               : t("Not found locally", "未偵測到本機檔案", "未检测到本地文件"))))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(codexAllowed ? emerald : (authExists && !codexDeclined ? skyBlue : Color.secondary))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(canvasBg, in: Capsule())
                        .overlay(Capsule().strokeBorder(lineColor, lineWidth: 1))
                }

                Text(t(
                    "Used only for:\n• ChatGPT account login (multi-step planning & answers)\n• Codex Voice (high-accuracy neural transcription)\n\nNever uploaded: BlinkDive has no backend server or telemetry. Tokens are sent only as Authorization headers directly to OpenAI / ChatGPT when you actively use those features.",
                    "僅用於以下功能：\n• ChatGPT 帳號登入（多步驟規劃與問答）\n• Codex 語音（高精度神經語音辨識）\n\n絕不上傳：BlinkDive 沒有後端伺服器，也不收集遙測資料。權杖只會在你主動使用這些功能時，作為 Authorization 標頭直接傳送給 OpenAI / ChatGPT。",
                    "仅用于以下功能：\n• ChatGPT 账号登录（多步骤规划与问答）\n• Codex 语音（高精度神经语音识别）\n\n绝不上传：BlinkDive 没有后端服务器，也不收集遥测数据。令牌仅在你主动使用这些功能时，作为 Authorization 请求头直接发送给 OpenAI / ChatGPT。"
                ))
                .font(.system(size: 12.2))
                .lineSpacing(3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button(t("Allow local Codex read", "允許讀取本機 Codex", "允许读取本地 Codex")) {
                        CodexPrivacy.grantCredentialConsent()
                        codexAllowed = true
                        codexDeclined = false
                    }
                    .buttonStyle(.borderedProminent)
                    Button(t("Skip / keep local", "略過 / 僅用本機", "跳过 / 仅用本地")) {
                        CodexPrivacy.declineCredentials()
                        CodexPrivacy.revokeVoiceConsent()
                        codexAllowed = false
                        codexDeclined = true
                        codexVoiceOptIn = false
                        AppPreferencesStore().codexVoiceAssist = false
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(18)
            .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(lineColor, lineWidth: 1))

            Toggle(isOn: Binding(
                get: { codexVoiceOptIn },
                set: { enabled in
                    codexVoiceOptIn = enabled
                    AppPreferencesStore().codexVoiceAssist = enabled
                    if enabled { CodexPrivacy.grantVoiceConsent() }
                    else { CodexPrivacy.revokeVoiceConsent() }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Allow Codex Voice second-pass transcription", "允許 Codex 語音進行第二路校正", "允许 Codex 语音进行第二路校正"))
                        .font(.system(size: 13, weight: .medium))
                    Text(t("Sends utterance audio directly to ChatGPT only after you finish speaking. Local offline voice still runs first.", "僅在說完一句話後直接送至 ChatGPT 校正，本機離線辨識仍優先執行。", "仅在说完一句话后直接送至 ChatGPT 校正，本地离线识别仍优先执行。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(lineColor, lineWidth: 1))
            .disabled(!codexAllowed)
        }
        .frame(maxWidth: 600)
    }

    private func shieldPill(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(cardBg, in: Capsule())
            .overlay(Capsule().strokeBorder(lineColor, lineWidth: 1))
    }

    // MARK: - Step 3: Shortcut & ChatGPT Import (Opt-In)

    private var shortcutStep: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(t("Choose your global shortcut", "設定全域快捷鍵", "设置全局快捷键"))
                    .font(.system(size: 24, weight: .semibold))
                Text(t(
                    "Pick a Skydive preset, record your own, or optionally import from ChatGPT desktop settings.",
                    "選擇 Skydive 預設、自訂錄製，或在允許後從 ChatGPT 桌面設定匯入快捷鍵。",
                    "选择 Skydive 默认、自定义录制，或在允许后从 ChatGPT 桌面设置导入快捷键。"
                ))
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            }

            VStack(spacing: 16) {
                Text(chosenShortcut.displaySymbols)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(canvasBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(skyBlue, lineWidth: 1.6))

                HStack(spacing: 8) {
                    Button(t("Skydive (⌃ Space)", "Skydive 預設 (⌃ Space)", "Skydive 默认 (⌃ Space)")) {
                        stopRecording()
                        chosenShortcut = .skydiveDefault
                        AppPreferencesStore().shortcutBinding = .skydiveDefault
                        shortcutNote = t(
                            "Applied Skydive default (⌃ Space). Change anytime in Settings if it conflicts with ChatGPT.",
                            "已套用 Skydive 預設（⌃ Space），若與 ChatGPT 衝突可隨時更換。",
                            "已应用 Skydive 默认（⌃ Space），若与 ChatGPT 冲突可随时更换。"
                        )
                    }
                    .buttonStyle(.bordered)
                    Button(t("BlinkDive (⌃ ⌥ Space)", "BlinkDive 預設 (⌃ ⌥ Space)", "BlinkDive 默认 (⌃ ⌥ Space)")) {
                        stopRecording()
                        chosenShortcut = .blinkDiveDefault
                        AppPreferencesStore().shortcutBinding = .blinkDiveDefault
                        shortcutNote = t(
                            "Applied BlinkDive default (⌃ ⌥ Space) — avoids conflicts with ChatGPT.",
                            "已套用 BlinkDive 預設（⌃ ⌥ Space），避免與 ChatGPT 預設衝突。",
                            "已应用 BlinkDive 默认（⌃ ⌥ Space），避免与 ChatGPT 默认冲突。"
                        )
                    }
                    .buttonStyle(.bordered)
                }

                HStack(spacing: 8) {
                    Button(isRecording
                           ? t("Press keys…", "請按快捷鍵…", "请按快捷键…")
                           : t("Record custom…", "自訂錄製…", "自定义录制…")) {
                        if isRecording { stopRecording() }
                        else { startRecording() }
                    }
                    .buttonStyle(.bordered)
                    Button(t("Allow & import from ChatGPT", "允許並從 ChatGPT 匯入", "允许并从 ChatGPT 导入")) {
                        stopRecording()
                        AppPreferencesStore().allowChatGPTShortcutImport = true
                        let imported = ChatGPTShortcutImporter.importIfPermitted()
                        if imported.found, let binding = imported.binding {
                            chosenShortcut = binding
                            AppPreferencesStore().shortcutBinding = binding
                            shortcutNote = t(
                                "Imported \(binding.displaySymbols) from ChatGPT configuration.",
                                "已從 ChatGPT 設定匯入 \(binding.displaySymbols)。",
                                "已从 ChatGPT 设置导入 \(binding.displaySymbols)。"
                            )
                        } else {
                            shortcutNote = t(
                                "No exported ChatGPT shortcut found locally. Use Skydive default (⌃ Space) or record your own.",
                                "找不到可匯入的 ChatGPT 快捷鍵設定檔。請套用 Skydive 預設（⌃ Space）或自行錄製。",
                                "未找到可导入的 ChatGPT 快捷键配置文件。请应用 Skydive 默认（⌃ Space）或自行录制。"
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                Text(shortcutNote.isEmpty
                     ? t("We never read ChatGPT's local config files unless you click Import.", "除非你點擊「匯入」，否則絕不會讀取 ChatGPT 本機設定檔。", "除非你点击“导入”，否则绝不会读取 ChatGPT 本地配置文件。")
                     : shortcutNote)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
            .padding(24)
            .frame(maxWidth: 540)
            .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(lineColor, lineWidth: 1))
        }
    }

    // MARK: - Step 4: Ready

    private var readyStep: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [skyBlue.opacity(0.6), emerald.opacity(0.35), .clear], center: .center, startRadius: 8, endRadius: 46))
                    .frame(width: 92, height: 92)
                    .scaleEffect(reduceMotion ? 1 : (auraPulse ? 1.12 : 0.94))
                Circle()
                    .fill(Color(red: 11 / 255, green: 12 / 255, blue: 16 / 255))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1.5))
                    .frame(width: 64, height: 64)
                setupBirdGlyph(size: 30)
            }

            VStack(spacing: 6) {
                Text(t("You’re all set", "準備就緒", "准备就绪"))
                    .font(.system(size: 26, weight: .semibold))
                Text(t(
                    "BlinkDive stays quietly in your menu bar. Closing windows hides it — click the menu bar icon → Quit to exit.",
                    "BlinkDive 會常駐在上方選單列。關閉視窗只會隱藏；從選單列圖示點擊「結束」才會真正退出。",
                    "BlinkDive 会常驻在顶部菜单栏。关闭窗口只会隐藏；从菜单栏图标点击“退出”才会真正退出。"
                ))
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 500)
            }

            HStack(spacing: 10) {
                keycapSummary(chosenShortcut.displaySymbols, t("Open bar", "喚起輸入列", "唤起输入栏"))
                keycapSummary("⌘ D", t("Talk", "語音", "语音"))
                keycapSummary("Esc × 2", t("Stop", "停止", "停止"))
            }

            Text(t(
                "Try saying: “Open Safari and go to apple.com” or “Switch to Dark Mode”",
                "試試說：「開啟 Safari 前往 apple.com」或「切換到深色模式」",
                "试试说：“打开 Safari 前往 apple.com”或“切换到深色模式”"
            ))
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(lineColor, lineWidth: 1))
        }
    }

    private func keycapSummary(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Text(keys)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(lineColor, lineWidth: 1))
    }

    // MARK: - Footer

    private var footerNav: some View {
        HStack {
            if step > 0 {
                Button(t("Back", "上一步", "上一步")) {
                    stopRecording()
                    step -= 1
                }
                .buttonStyle(.bordered)
            } else {
                Button(t("Skip", "略過", "跳过"), action: finish)
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(0...lastStep, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? skyBlue : (index < step ? emerald : lineColor))
                        .frame(width: index == step ? 28 : 10, height: 5)
                }
            }
            Spacer()
            Button {
                stopRecording()
                if step >= lastStep { finish() }
                else { step += 1 }
            } label: {
                Text(step == lastStep
                     ? t("Start using BlinkDive", "開始使用 BlinkDive", "开始使用 BlinkDive")
                     : t("Continue", "繼續", "继续"))
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Helpers

    private func setupBirdGlyph(size: CGFloat) -> some View {
        Group {
            if let url = Bundle.main.url(forResource: "BirdMark", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: "bird.fill")
                    .font(.system(size: size * 0.72))
                    .foregroundStyle(.white)
            }
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        shortcutNote = t(
            "Hold ⌃, ⌥, ⇧, or ⌘ and press a key. Press Esc to cancel.",
            "按住 ⌃、⌥、⇧ 或 ⌘ 搭配按鍵，按 Esc 取消。",
            "按住 ⌃、⌥、⇧ 或 ⌘ 搭配按键，按 Esc 取消。"
        )
        recorderMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopRecording()
                shortcutNote = t("Recording cancelled.", "已取消錄製。", "已取消录制。")
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            var mods: ShortcutModifiers = []
            if flags.contains(.control) { mods.insert(.control) }
            if flags.contains(.option) { mods.insert(.option) }
            if flags.contains(.shift) { mods.insert(.shift) }
            if flags.contains(.command) { mods.insert(.command) }
            guard !mods.isEmpty, let keyName = ShortcutBinding.keyName(forKeyCode: event.keyCode) else {
                shortcutNote = t("Pick a modifier + valid key.", "請選擇修飾鍵搭配有效按鍵。", "请选择修饰键搭配有效按键。")
                return nil
            }
            let candidate = ShortcutBinding(modifiers: mods, key: keyName, source: "custom")
            if candidate.isValid {
                chosenShortcut = candidate
                AppPreferencesStore().shortcutBinding = candidate
                stopRecording()
                shortcutNote = t("Set to \(candidate.displaySymbols).", "已設定為 \(candidate.displaySymbols)。", "已设置为 \(candidate.displaySymbols)。")
            } else {
                shortcutNote = t("That system shortcut is reserved.", "這個系統快捷鍵已被保留。", "该系统快捷键已被保留。")
            }
            return nil
        }
    }

    private func stopRecording() {
        if let mon = recorderMonitor {
            NSEvent.removeMonitor(mon)
            recorderMonitor = nil
        }
        isRecording = false
    }

    private func refreshPermissions() {
        accessibility = Desktop.isAccessibilityTrusted()
        screen = Desktop.isScreenRecordingTrusted()
        microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
