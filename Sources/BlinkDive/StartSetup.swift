import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import DiveCore
import SwiftUI
import Speech
import ScreenCaptureKit

/// Skydive-aligned 5-step interactive onboarding for macOS.
/// Zero Keychain or ~/.codex/auth.json reads happen before explicit user consent.
@MainActor
final class StartSetupController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let onFinished: () -> Void
    private let previewOnly: Bool

    init(previewOnly: Bool = false, onFinished: @escaping () -> Void) {
        self.previewOnly = previewOnly
        self.onFinished = onFinished
    }

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let root = StartSetupView(previewOnly: previewOnly, finish: { [weak self] in self?.finish() })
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
        window?.delegate = nil
        window = nil
        // Closing the first-run guide is quitting, never completing it.
        NSApp.terminate(nil)
    }

    private func finish() {
        if !previewOnly && UserDefaults.standard.string(forKey: AppPreferencesStore.appLanguageKey) == nil {
            AppPreferencesStore().appLanguage = .english
        }
        if !previewOnly {
            guard Desktop.isAccessibilityTrusted(), Desktop.isScreenRecordingTrusted() else { return }
            let preferences = AppPreferencesStore()
            preferences.sawStartSetup = true
            preferences.completedStartSetup = true
            guard !preferences.requiresStartSetup else { return }
        }
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        onFinished()
    }
}

private struct StartSetupView: View {
    let previewOnly: Bool
    let finish: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step = 0
    @State private var lang: AppUILanguage = StartSetupView.initialLanguage()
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

    @State private var screenVerified = false
    @State private var voiceVerified = false
    @State private var inputMode = ""
    @State private var setupBusy = false
    @State private var permissionNote = ""
    @State private var modelAPI = ModelAPI(rawValue: UserDefaults.standard.string(forKey:"PlannerAPI") ?? "") ?? .chat
    @State private var modelName = UserDefaults.standard.string(forKey:"PlannerModel") ?? ""
    @State private var modelEndpoint = ModelSettings.savedEndpoint(.standard)
    @State private var modelKey = ""
    @State private var modelVerified = false
    @State private var modelSkipped = false
    @State private var modelNote = ""
    @State private var setupWork: Task<Void, Never>?
    private let lastStep = 5
    private let skyBlue = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
    private let emerald = Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255)

    private static func initialLanguage() -> AppUILanguage {
        if !AppPreferencesStore().sawStartSetup { return .english }
        return AppPreferencesStore().appLanguage
    }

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
            ZStack {
                Group {
                    switch step {
                    case 0: welcomeStep
                    case 1: permissionsStep.padding(.horizontal, 30).padding(.top, 60)
                    case 2: privacyCodexStep.padding(.horizontal, 30).padding(.top, 60)
                    case 3: shortcutStep
                    case 4: modelsStep.padding(.horizontal, 32).padding(.top, 54)
                    default: readyStep
                    }
                }
                .id(step)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)
                ))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(reduceMotion ? .none : .easeInOut(duration: 0.26), value: step)

            footerNav
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .overlay(alignment: .top) { Rectangle().fill(lineColor).frame(height: 1) }
        }
        .frame(width: 740, height: 612)
        .overlay(alignment: .topTrailing) {
            topChrome.padding(.horizontal, 24).padding(.top, 26)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(canvasBg)
        .onAppear {
            if !previewOnly && !AppPreferencesStore().sawStartSetup { AppPreferencesStore().appLanguage = lang }
            refreshPermissions()
        }
        .onDisappear {
            stopRecording()
            setupWork?.cancel()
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
    }

    // MARK: - Top Chrome

    private var topChrome: some View {
        HStack(spacing: 10) {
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
            if !previewOnly { AppPreferencesStore().appLanguage = choice }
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

    // MARK: - Welcome

    private var welcomeStep: some View {
        VStack(spacing: 0) {
            SetupSky {
                SetupCommand(
                    placeholder: t("Control computer", "控制電腦", "控制电脑"),
                    command: t("Open Safari and find a flight", "開啟 Safari 搜尋航班", "打开 Safari 搜索航班"),
                    listening: t("Listening…", "聆聽中…", "正在聆听…"),
                    open: t("Show BlinkDive", "顯示 BlinkDive", "显示 BlinkDive"),
                    quit: t("Quit BlinkDive", "結束 BlinkDive", "退出 BlinkDive")
                ) {
                    setupBirdGlyph(size: 20)
                }
            }
            .frame(height: 371)
            VStack(spacing: 10) {
                Text(t("Welcome to BlinkDive", "歡迎使用 BlinkDive", "欢迎使用 BlinkDive"))
                    .font(.system(size: 25, weight: .semibold))
                Text(t("Speak or type to control your Mac.", "用語音或文字操作你的 Mac。", "用语音或文字操作你的 Mac。"))
                    .font(.system(size: 16))
                Text(t("Closing the bar keeps BlinkDive in the menu bar. Click its icon to reopen it or quit.",
                       "關閉輸入列後，點選上方選單列的圖示即可重新開啟或結束 BlinkDive。",
                       "关闭输入栏后，点击顶部菜单栏的图标即可重新打开或退出 BlinkDive。"))
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 480)
            }
            .multilineTextAlignment(.center)
            .frame(maxHeight: .infinity)
        }
    }

    private let pauseKey = AppPreferencesStore().pauseKey.displayLabel

    private var controlHint: String {
        t("AI control locks your keyboard and mouse. Press \(pauseKey) to pause and take over or Esc to stop. Guide mode leaves you in control.",
          "AI 操作時會鎖定鍵盤與滑鼠。按 \(pauseKey) 暫停接管，按 Esc 停止。引導模式不會鎖定鍵鼠。",
          "AI 操作时会锁定键盘和鼠标。按 \(pauseKey) 暂停接管，按 Esc 停止。引导模式不会锁定键鼠。")
    }

    // MARK: - Step 1: Permissions + Draggable Icon

    private var permissionsStep: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(t("Allow macOS permissions", "開啟 macOS 權限", "开启 macOS 权限"))
                    .font(.system(size: 24, weight: .semibold))
                Text(t(
                    "Verify accessibility and screen capture, then choose and test your input mode.",
                    "驗證輔助使用與螢幕擷取，再選擇並測試輸入模式。",
                    "验证辅助功能和屏幕捕获，再选择并测试输入模式。"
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
                    guard !previewOnly else { return }
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    openPrivacy("Privacy_Accessibility")
                }
                Divider().overlay(lineColor)
                permissionRow(
                    title: t("Screen Recording", "螢幕錄製", "屏幕录制"),
                    detail: t("Lets BlinkDive read labels inside the front window.", "讓 BlinkDive 能辨識目前視窗的文字與控制項。", "让 BlinkDive 能识别当前窗口的文字与控件。"),
                    granted: screen && screenVerified
                ) {
                    guard !previewOnly else { return }
                    if !screen {
                        _ = CGRequestScreenCaptureAccess()
                        openPrivacy("Privacy_ScreenCapture")
                    } else { verifySetupScreen() }
                }
                Divider().overlay(lineColor)
                permissionRow(
                    title: t("Microphone", "麥克風", "麦克风"),
                    detail: t("Used only while you press voice dictation.", "僅在你啟動語音聽寫時使用。", "仅在你启动语音听写时使用。"),
                    granted: voiceVerified && microphone
                ) {
                    verifySetupVoice()
                }
            }
            .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(lineColor, lineWidth: 1))

            HStack(spacing: 12) {
                Button(t("Verify screen capture", "驗證螢幕擷取", "验证屏幕捕获")) { verifySetupScreen() }
                    .disabled(!screen || setupBusy)
                Button(t("Test voice input", "測試語音輸入", "测试语音输入")) { verifySetupVoice() }
                    .disabled(setupBusy)
                Button(t("Keyboard only", "僅鍵盤", "仅键盘")) {
                    inputMode = "keyboard"; voiceVerified = false
                    permissionNote = t("Keyboard mode selected; voice is not configured.", "已選擇僅鍵盤，未設定語音。", "已选择仅键盘，未配置语音。")
                }.disabled(setupBusy)
                Button(t("Relaunch", "重新啟動", "重新启动")) { Desktop.relaunchApp() }
                    .disabled(previewOnly || setupBusy)
            }
            .buttonStyle(.bordered)
            Text(permissionNote).font(.system(size: 12)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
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
                    "Without your permission, BlinkDive only checks whether the file exists.",
                    "在你允許前，BlinkDive 只會檢查檔案是否存在。",
                    "在你允许前，BlinkDive 只会检查文件是否存在。"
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
                    "Allow BlinkDive to read this file to sign in to ChatGPT for multi-step planning and answers. You can separately enable Codex Voice to send audio to ChatGPT for transcription. Skip to keep using local commands without these features.",
                    "允許 BlinkDive 讀取這個檔案，登入 ChatGPT 進行多步驟規劃與問答。你也可以另外開啟 Codex 語音，將音訊傳送至 ChatGPT 轉寫。略過後仍可使用本機指令。",
                    "允许 BlinkDive 读取这个文件，登录 ChatGPT 进行多步规划与问答。你也可以单独开启 Codex 语音，将音频发送至 ChatGPT 转写。跳过后仍可使用本地指令。"
                ))
                .font(.system(size: 12.2))
                .lineSpacing(3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button(t("Allow local Codex read", "允許讀取本機 Codex", "允许读取本地 Codex")) {
                        if !previewOnly { CodexPrivacy.grantCredentialConsent() }
                        codexAllowed = true
                        codexDeclined = false
                    }
                    .buttonStyle(.borderedProminent)
                    Button(t("Skip / keep local", "略過 / 僅用本機", "跳过 / 仅用本地")) {
                        if !previewOnly {
                            CodexPrivacy.declineCredentials()
                            CodexPrivacy.revokeVoiceConsent()
                        }
                        codexAllowed = false
                        codexDeclined = true
                        codexVoiceOptIn = false
                        if !previewOnly { AppPreferencesStore().codexVoiceAssist = false }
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
                    if !previewOnly {
                        AppPreferencesStore().codexVoiceAssist = enabled
                        if enabled { CodexPrivacy.grantVoiceConsent() }
                        else { CodexPrivacy.revokeVoiceConsent() }
                    }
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
            .disabled(!codexAllowed || inputMode == "keyboard")

            Text(t(
                "You can enable or disable this later in Settings → Models.",
                "之後可隨時在「設定 → 模型」重新開啟或關閉。",
                "之后可随时在“设置 → 模型”重新开启或关闭。"
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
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
        VStack(spacing: 0) {
            SetupSky {
                SetupKeyboard(shortcut: chosenShortcut).offset(y: 21)
            }
            .frame(height: 342)
            VStack(spacing: 11) {
                Text(t("Press \(chosenShortcut.displaySymbols) to open BlinkDive",
                       "按 \(chosenShortcut.displaySymbols) 開啟 BlinkDive",
                       "按 \(chosenShortcut.displaySymbols) 打开 BlinkDive"))
                    .font(.system(size: 21, weight: .semibold))

                HStack(spacing: 8) {
                    Button(t("Skydive (⌃ Space)", "Skydive 預設 (⌃ Space)", "Skydive 默认 (⌃ Space)")) {
                        stopRecording()
                        chosenShortcut = .skydiveDefault
                        if !previewOnly { AppPreferencesStore().shortcutBinding = .skydiveDefault }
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
                        if !previewOnly { AppPreferencesStore().shortcutBinding = .blinkDiveDefault }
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
                        guard !previewOnly else { return }
                        AppPreferencesStore().allowChatGPTShortcutImport = true
                        let imported = ChatGPTShortcutImporter.importIfPermitted()
                        if imported.found, let binding = imported.binding {
                            chosenShortcut = binding
                            if !previewOnly { AppPreferencesStore().shortcutBinding = binding }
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
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: - Step 4: Ready

    private var readyStep: some View {
        VStack(spacing: 0) {
            SetupSky(daylight: true) {
                SetupLanding { setupBirdGlyph(size: 40) }
            }
            .frame(height: 352)
            VStack(spacing: 10) {
                Text(t("BlinkDive is ready", "BlinkDive 已準備就緒", "BlinkDive 已准备就绪"))
                    .font(.system(size: 25, weight: .semibold))
                Text(previewOnly ? t("Preview · settings are not applied", "預覽 · 不會套用設定", "预览 · 不会应用设置") : (inputMode == "keyboard" ? t("Keyboard only", "僅鍵盤", "仅键盘") : t("Voice input verified", "語音輸入已驗證", "语音输入已验证")) + " · " +
                    (modelVerified ? t("Model verified", "模型已驗證", "模型已验证") : t("Local commands only", "僅本機指令", "仅本地指令")))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    keycapSummary(chosenShortcut.displaySymbols, t("Open bar", "喚起輸入列", "唤起输入栏"))
                    if inputMode != "keyboard" { keycapSummary("⌘ D", t("Talk", "語音", "语音")) }
                    keycapSummary(pauseKey, t("Pause & take over", "暫停接管", "暂停接管"))
                    keycapSummary("Esc", t("Stop", "停止", "停止"))
                }
                Text(controlHint)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 550)
            }
            .frame(maxHeight: .infinity)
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
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) {
                        step -= 1
                    }
                }
                .buttonStyle(.bordered)
                .disabled(setupBusy)
            } else {
                Text(t("Setup required", "必須完成引導", "必须完成引导"))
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
            .animation(reduceMotion ? .none : .easeInOut(duration: 0.26), value: step)
            Spacer()
            Button {
                stopRecording()
                refreshPermissions()
                guard canAdvance else { return }
                if step >= lastStep {
                    if !previewOnly {
                        AppPreferencesStore().appLanguage = lang
                        AppPreferencesStore().shortcutBinding = chosenShortcut
                        AppPreferencesStore().liveVoice = .blinkdive
                        let defaults = UserDefaults.standard
                        defaults.set(inputMode, forKey: "SetupInputMode")
                        defaults.set(modelVerified ? "verified" : "skipped", forKey: "SetupModelChoice")
                        if inputMode == "keyboard" { AppPreferencesStore().codexVoiceAssist = false }
                        if modelSkipped {
                            for key in ModelSettings.preferenceKeys { defaults.removeObject(forKey: key) }
                            defaults.removeObject(forKey: "InstaBoxPlannerEndpoint")
                        }
                    }
                    finish()
                } else {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) {
                        step += 1
                    }
                }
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
            .disabled(!canAdvance)
        }
    }

    private var permissionsComplete: Bool {
        accessibility && screen && screenVerified &&
        (inputMode == "keyboard" || (inputMode == "voice" && voiceVerified && microphone &&
             SFSpeechRecognizer.authorizationStatus() == .authorized))
    }

    private var canAdvance: Bool {
        if setupBusy { return false }
        if previewOnly { return true }
        switch step {
        case 1: return permissionsComplete
        case 2: return codexAllowed || codexDeclined
        case 3: return chosenShortcut.isValid && !isRecording
        case 4: return modelVerified || modelSkipped
        case 5: return permissionsComplete && (codexAllowed || codexDeclined) &&
            chosenShortcut.isValid && (modelVerified || modelSkipped)
        default: return true
        }
    }

    private func verifySetupScreen() {
        guard !previewOnly, !setupBusy, Desktop.isScreenRecordingTrusted() else { return }
        setupBusy = true; screenVerified = false
        permissionNote = t("Checking actual screen capture…", "正在驗證螢幕擷取…", "正在验证屏幕捕获…")
        setupWork = Task { @MainActor in
            defer { setupBusy = false }
            do {
                guard let id = NSApp.keyWindow?.windowNumber,
                      let window = try await SCShareableContent.current.windows.first(where: {
                          $0.windowID == UInt32(id) && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
                      }) else { permissionNote = "Setup window is unavailable. Retry after relaunch."; return }
                let config = SCStreamConfiguration()
                config.width = 160; config.height = 120; config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
                try Task.checkCancellation()
                screenVerified = image.width > 0 && image.height > 0 && Desktop.isScreenRecordingTrusted()
                permissionNote = screenVerified ? t("Screen capture verified.", "螢幕擷取已驗證。", "屏幕捕获已验证。") : "Screen capture unavailable."
            } catch { permissionNote = t("Screen capture failed. Allow access in System Settings, then relaunch and retry.", "螢幕擷取失敗。請允許權限、重新啟動後再試。", "屏幕捕获失败。请允许权限、重新启动后重试。") }
        }
    }

    private func verifySetupVoice() {
        guard !previewOnly, !setupBusy else { return }
        setupBusy = true; voiceVerified = false; inputMode = ""
        permissionNote = t("Allow microphone and speech recognition, then speak normally.", "允許麥克風與語音辨識後，請正常說話。", "允许麦克风和语音识别后，请正常说话。")
        setupWork = Task { @MainActor in
            defer { setupBusy = false }
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            let speech: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
            }
            refreshPermissions()
            guard allowed, speech == .authorized, AudioInput.hasAvailableDevice,
                  AudioInjection.path == nil, !Task.isCancelled else {
                permissionNote = t("Voice access or microphone unavailable. Retry or choose keyboard only.", "語音權限或麥克風不可用。請重試或選擇僅鍵盤。", "语音权限或麦克风不可用。请重试或选择仅键盘。"); return
            }
            let dictation = Dictation()
            defer { dictation.stop() }
            let language = lang == .zhHans ? "zh-Hans-CN" : lang == .zhHant ? "zh-Hant-TW" : "en-US"
            UserDefaults.standard.set(language, forKey: "SpeechLanguage")
            var recognized = false
            var failed = false
            do {
                try await dictation.start(update: { text, final, _ in
                    if final && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { recognized = true }
                }, failure: { _ in failed = true })
                for _ in 0..<150 {
                    try await Task.sleep(for: .milliseconds(100))
                    if recognized || failed { break }
                }
                guard recognized && !failed else {
                    permissionNote = t("No completed speech recognition. Please speak and retry.", "未完成語音辨識，請說話並重試。", "未完成语音识别，请说话并重试。"); return
                }
                voiceVerified = true; inputMode = "voice"
                permissionNote = t("Speech recognition verified.", "語音辨識已驗證。", "语音识别已验证。")
            } catch { permissionNote = "Microphone or speech recognition test failed. Try again." }
        }
    }

    private var modelsStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(t("Connect a model", "連接模型", "连接模型")).font(.system(size: 24, weight: .semibold))
                Text(t("Test a model with a sample request. No private screen content is sent. Or skip to use local commands.", "以範例請求測試模型，不傳送私人螢幕內容。亦可先使用本機指令。", "用示例请求测试模型，不发送私人屏幕内容。也可以先使用本地指令。"))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                Picker("API", selection: $modelAPI) {
                    ForEach(ModelAPI.allCases, id: \.self) { Text($0.title).tag($0) }
                }.onChange(of: modelAPI) { _, value in modelEndpoint = value.defaultEndpoint; invalidateModel() }
                TextField("Model ID", text: $modelName).onChange(of: modelName) { _, _ in invalidateModel() }
                TextField("API endpoint", text: $modelEndpoint).onChange(of: modelEndpoint) { _, _ in invalidateModel() }
                SecureField("API key (if required)", text: $modelKey).onChange(of: modelKey) { _, _ in invalidateModel() }
                HStack {
                    Button(t("Test & save", "測試並儲存", "测试并保存")) { verifySetupModel() }.buttonStyle(.borderedProminent)
                    Button(t("Skip model for now", "暫時略過模型", "暂时跳过模型")) {
                        modelSkipped = true; modelVerified = false
                        modelNote = t("Model skipped. Local commands remain available.", "已略過模型，仍可使用本機指令。", "已跳过模型，仍可使用本地指令。")
                    }
                }
                Text(modelNote).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .padding(20).frame(maxWidth: 560)
            .disabled(setupBusy)
        }.frame(maxWidth: 610)
    }

    private func invalidateModel() {
        guard !setupBusy else { return }
        modelVerified = false; modelSkipped = false; modelNote = ""
    }

    private func verifySetupModel() {
        guard !previewOnly, !setupBusy else { return }
        setupBusy = true; modelVerified = false; modelSkipped = false
        let api = modelAPI, name = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = modelEndpoint.trimmingCharacters(in: .whitespacesAndNewlines), key = modelKey.trimmingCharacters(in: .whitespacesAndNewlines)
        modelNote = t("Testing connection…", "正在測試連線…", "正在测试连接…")
        setupWork = Task { @MainActor in
            defer { setupBusy = false }
            do {
                // The user explicitly pressed Test & save. Reuse a previous key only
                // for the exact configured endpoint, under its existing consent.
                let saved = UserDefaults.standard
                let reuse = key.isEmpty && saved.bool(forKey:"PlannerRequiresKey") &&
                    ModelSettings.savedEndpoint(saved) == endpoint
                let resolvedKey = reuse ? KeychainStore.loadPlannerKey(endpoint:endpoint) : key
                if reuse && resolvedKey.isEmpty { modelNote = "Enter the model API key again."; return }
                let planner = try Planner(model: name, api: api, endpoint: endpoint, apiKey: resolvedKey, onTiming: Timings.network)
                let samples = ["New Document", "Open", "Export"].map { DiveCore.Label($0, .zero, actionRole: "AXButton") }
                let result = try await planner.plan(goal: "Start a blank document", labels: samples, mode: .target)
                try Task.checkCancellation()
                guard case .propose(let plan) = result, plan.clicks.first == "New Document" else {
                    modelNote = t("Model replied but chose the wrong control. Check model settings.", "模型已回覆，但選錯控制項。請檢查模型。", "模型已回复，但选错控件。请检查模型。"); return
                }
                if !key.isEmpty && !KeychainStore.saveExplicitPlannerKey(key, endpoint: endpoint) {
                    modelNote = "Secure key storage failed. Retry."; return
                }
                let defaults = UserDefaults.standard
                defaults.set(name, forKey: "PlannerModel")
                defaults.set(api.rawValue, forKey: "PlannerAPI")
                defaults.set(endpoint, forKey: "PlannerEndpoint")
                defaults.set(!resolvedKey.isEmpty, forKey: "PlannerRequiresKey")
                defaults.set(true, forKey: "PlanUnmatchedRequests")
                defaults.set(endpoint, forKey: "SetupVerifiedEndpoint")
                defaults.removeObject(forKey: "InstaBoxPlannerEndpoint")
                modelVerified = true
                modelNote = t("Model verified and saved.", "模型已驗證並儲存。", "模型已验证并保存。")
            } catch { modelNote = t("Connection or model validation failed. Check your settings and retry.", "連線或模型驗證失敗，請檢查後重試。", "连接或模型验证失败，请检查后重试。") }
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
                if !previewOnly { AppPreferencesStore().shortcutBinding = candidate }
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
        if !screen { screenVerified = false }
        if !microphone { voiceVerified = false }
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
