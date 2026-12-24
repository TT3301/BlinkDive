using System.Runtime.InteropServices;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Microsoft.Win32;

namespace BlinkDive;

public partial class StartSetup : Window
{
    private const int BarCount = 16;
    private const int TotalSteps = 6;

    private enum MicPermissionState
    {
        Allowed,
        DeniedSystem,
        DeniedDesktopApps,
        NoDevice
    }

    [DllImport("winmm.dll")]
    private static extern int waveInGetNumDevs();

    private readonly bool previewOnly;
    private readonly Grid[] steps;
    private readonly Border[] dots;
    private readonly Border[] waveBars = new Border[BarCount];
    private readonly double[] barLevels = new double[BarCount];
    private readonly DispatcherTimer micPollTimer;
    private readonly DispatcherTimer demoTimer;
    private readonly System.Diagnostics.Stopwatch playback = new();

    private int stepIndex;
    private int lang;
    private int selectedVoiceEngine;
    private bool isRecordingShortcut;
    private ShortcutBinding chosenShortcut = ShortcutBinding.BlinkDiveDefault;
    private RemoteVoiceRecorder? micTester;
    private CancellationTokenSource? micTestCts;
    private MicPermissionState lastMicState = MicPermissionState.Allowed;
    private bool? guideOverride;
    private bool permAnimRunning;
    private bool initialized, micVerified, micSignal, inputSelected, modelBusy, modelVerified, modelSkipped, shortcutVerified;
    private CancellationTokenSource? setupWork;
    private bool KeyboardOnly => KeyboardOnlySetup.IsChecked == true;
    private bool PrivacyChosen => ChatGPTAccount.HasCodexCredentialConsent() || ChatGPTAccount.HasDeclinedCodexCredentials();
    private bool VoiceReady => KeyboardOnly || (micVerified && ProbeMicPermission() == MicPermissionState.Allowed &&
        LocalWhisperAsr.IsModelDownloaded(Math.Clamp(Preferences.Read("WhisperModelTier", 0), 0, LocalWhisperAsr.Models.Length - 1)));
    private Storyboard? permGuideStoryboard;

    public StartSetup(bool previewOnly = false)
    {
        this.previewOnly = previewOnly;
        InitializeComponent();
        dusk = Sky.Background;

        lang = Preferences.Read("AppLanguage", 1);
        if (lang is < 0 or > 3) lang = 1;
        Width = Math.Min(Width, SystemParameters.WorkArea.Width - 24);
        Height = Math.Min(Height, SystemParameters.WorkArea.Height - 24);
        ApplyTheme();

        steps = [Step0, Step1, Step2, Step3, StepModels, Step4];
        dots = [Dot0, Dot1, Dot2, Dot3, Dot4, Dot5];

        string savedShortcut = Preferences.ReadString("ShortcutBinding");
        if (ShortcutConfig.TryParse(savedShortcut, Preferences.ReadString("ShortcutBindingSource"), out var parsed) && parsed != null)
            chosenShortcut = parsed;

        micPollTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1200) };
        micPollTimer.Tick += (_, _) => RefreshMicPermission(fromPoll: true);

        demoTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(16) };
        demoTimer.Tick += (_, _) => DrawScene();
        SizeChanged += (_, _) => LayoutScene();
        BuildKeyboard();
        BuildWaveformBars();

        ContinuousToggle.IsChecked = Preferences.Read("ContinuousVoice", 1) == 1;
        selectedVoiceEngine = 0;
        KeyboardOnlySetup.IsChecked = Preferences.ReadString("SetupInputMode") == "keyboard";
        SetupProvider.ItemsSource = ProviderCatalog.All.Where(x => !x.IsChatGpt && !x.IsJev && !string.IsNullOrWhiteSpace(x.Api)).ToArray();
        SetupProvider.SelectedIndex = 0;
        initialized = true;
        ApplyLocale();
        RefreshEngineCards();
        RefreshCodexCard();
        RefreshShortcutPreview();
        RefreshMicPermission(fromPoll: false);
        UpdateStepVisuals(animate: false);
        SetupSnow.IsEnabledSnow = Preferences.Read("ChristmasSnow", 0) == 1;

        PlayPauseDemoBtn.Visibility = Animate ? Visibility.Visible : Visibility.Collapsed;
    }

    private bool Animate { get; } = Preferences.Read("Motion", 1) == 1 &&
        SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast;

    private void ApplyTheme()
    {
        bool light = SystemParameters.HighContrast && SystemColors.WindowColor.R > 128;
        void Set(string key, string day, string night)
        {
            var b = new SolidColorBrush((Color)ColorConverter.ConvertFromString(light ? day : night));
            b.Freeze();
            Resources[key] = b;
        }

        Set("Canvas", "#FFFFFF", "#242526");
        Set("Group", "#F5F5F7", "#222226");
        Set("Hover", "#EAEAEF", "#2D2D33");
        Set("Line", "#DCDCE2", "#34343B");
        Set("Ink", "#111113", "#F5F5F7");
        Set("Secondary", "#5A5A63", "#CED0D6");
        Set("PrimaryBg", "#111113", "#78D5FF");
        Set("PrimaryFg", "#FFFFFF", "#0A0A0C");
        Set("Accent", "#087A4B", "#3ECF8E");
        Set("AccentSky", "#0284C7", "#38BDF8");
        Set("ToggleOff", "#C7C7CE", "#3F3F46");
        Set("Warning", "#925304", "#FDE68A");
        Set("Error", "#B42318", "#FECACA");
    }

    internal static bool ShouldShow() => SetupGate.RequiresGuide(
        Preferences.Read("CompletedStartSetup", 0),
        Preferences.Read("AppLanguage", -1),
        ShortcutConfig.TryParse(Preferences.ReadString("ShortcutBinding"),
            Preferences.ReadString("ShortcutBindingSource"), out var binding) && binding?.IsValid == true);
    private static void MarkCompleted()
    {
        SavePref("SawStartSetup", 1);
        SavePref("CompletedStartSetup", 1);
    }

    private static void SavePref(string name, int value)
    {
        try { Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", name, value); }
        catch (Exception) { }
    }

    private static void SavePrefString(string name, string value)
    {
        try { Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", name, value); }
        catch (Exception) { }
    }

    private string T(string en, string zhHant, string zhHans) => AppUiLocale.T(lang, en, zhHant, zhHans);

    private void HeaderDrag(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left)
        {
            try { DragMove(); }
            catch (InvalidOperationException) { }
        }
    }

    private void LangPicked(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string s } && int.TryParse(s, out int picked))
        {
            lang = picked;
            if (!previewOnly) SavePref("AppLanguage", lang);
            ApplyLocale();
            RefreshEngineCards();
            RefreshCodexCard();
            RefreshMicPermission(fromPoll: false);

            UpdateStepVisuals(animate: false);
        }
    }

    private void ApplyLocale()
    {
        int resolved = AppUiLocale.Resolve(lang);
        LangEnBtn.Foreground = (Brush)Resources[resolved == 1 ? "Ink" : "Secondary"];
        LangHantBtn.Foreground = (Brush)Resources[resolved == 2 ? "Ink" : "Secondary"];
        LangHansBtn.Foreground = (Brush)Resources[resolved == 3 ? "Ink" : "Secondary"];
        LangEnBtn.FontWeight = resolved == 1 ? FontWeights.SemiBold : FontWeights.Normal;
        LangHantBtn.FontWeight = resolved == 2 ? FontWeights.SemiBold : FontWeights.Normal;
        LangHansBtn.FontWeight = resolved == 3 ? FontWeights.SemiBold : FontWeights.Normal;

        Title = T("Welcome to BlinkDive", "歡迎使用 BlinkDive", "欢迎使用 BlinkDive");
        CloseBtn.ToolTip = T("Close setup without finishing", "關閉引導（未完成）", "关闭引导（未完成）");

        S0Title.Text = Title;
        S0Subtitle.Text = T("Type a request or say it aloud. Watch BlinkDive work on your desktop.",
            "打字或說出你的需求，看 BlinkDive 在桌面上操作。", "打字或说出你的需求，看 BlinkDive 在桌面上操作。");
        TrayOpen.Text = T("Open BlinkDive", "開啟 BlinkDive", "打开 BlinkDive");
        TrayQuit.Text = T("Quit BlinkDive", "結束 BlinkDive", "退出 BlinkDive");
        UpdatePlaybackButton();
        string pauseKey = PauseKeyConfig.Label(UserTakeover.CurrentPauseKey());
        ReadyKeyPause.Text = pauseKey;
        S0LockHint.Text = T(
            $"AI control locks your keyboard and mouse. Press {pauseKey} to pause and take over or Esc to stop. Guide mode leaves you in control.",
            $"AI 操作時會鎖定鍵盤與滑鼠。按 {pauseKey} 暫停接管，按 Esc 停止。引導模式不會鎖定鍵鼠。",
            $"AI 操作时会锁定键盘和鼠标。按 {pauseKey} 暂停接管，按 Esc 停止。引导模式不会锁定键鼠。");

        PermGuideTitle.Text = T("Enable microphone access", "開啟麥克風權限", "打开麦克风权限");
        TestMicBtn.Content = micTester == null ? T("Test mic", "測試麥克風", "测试麦克风") : T("Stop test", "停止測試", "停止测试");
        S1Title.Text = T("Microphone & permissions", "麥克風與權限", "麦克风与权限");
        S1Subtitle.Text = T(
            "Test your microphone live. Local Whisper keeps offline voice audio on this PC.",
            "即時測試麥克風音量。離線 Whisper 語音完全保留在這台電腦上。",
            "实时测试麦克风音量。离线 Whisper 语音完全保留在这台电脑上。");
        OpenPrivacyBtn.Content = T("Open Windows Privacy", "開啟 Windows 隱私設定", "打开 Windows 隐私设置");
        PermRow1.Text = T("1. Microphone access", "1. 麥克風存取權限", "1. 麦克风访问权限");
        PermRow2.Text = T("2. Let desktop apps access microphone", "2. 允許傳統桌面應用程式使用麥克風", "2. 允许桌面应用访问麦克风");

        S2Title.Text = T("Privacy & Codex credentials", "隱私與 Codex 憑證", "隐私与 Codex 凭证");
        S2Subtitle.Text = T(
            "Without your permission, BlinkDive only checks whether the file exists.",
            "在你允許前，BlinkDive 只會檢查檔案是否存在。",
            "在你允许前，BlinkDive 只会检查文件是否存在。");
        CodexCardHeading.Text = T("~/.codex/auth.json (optional)", "~/.codex/auth.json（選用）", "~/.codex/auth.json（可选）");
        ShieldLocal.Text = T("Local DPAPI only", "僅限本機 DPAPI", "仅限本地 DPAPI");
        ShieldNoUpload.Text = T("Never uploaded to BlinkDive", "絕不上傳至 BlinkDive", "绝不上传到 BlinkDive");
        ShieldDirect.Text = T("Direct to OpenAI only", "僅直連 OpenAI", "仅直连 OpenAI");
        CodexPurposeText.Text = T(
            "Allow BlinkDive to read this file to sign in to ChatGPT for multi-step planning and answers. You can separately select Codex Voice to send audio to ChatGPT for transcription. Skip to keep using local commands without these features.",
            "允許 BlinkDive 讀取這個檔案，登入 ChatGPT 進行多步驟規劃與問答。你也可以另外選用 Codex 語音，將音訊傳送至 ChatGPT 轉寫。略過後仍可使用本機指令。",
            "允许 BlinkDive 读取这个文件，登录 ChatGPT 进行多步规划与问答。你也可以单独选择 Codex 语音，将音频发送至 ChatGPT 转写。跳过后仍可使用本地指令。");
        AllowCodexBtn.Content = T("Allow local Codex read", "允許讀取本機 Codex", "允许读取本地 Codex");
        SkipCodexBtn.Content = T("Skip / keep local", "略過 / 僅用本機", "跳过 / 仅用本地");
        CodexSettingsHint.Text = T(
            "You can enable or disable this later in Settings → Models.",
            "之後可隨時在「設定 → 模型」重新開啟或關閉。",
            "之后可随时在“设置 → 模型”重新开启或关闭。");
        LocalTitle.Text = T("BlinkDive Live (Local Whisper)", "BlinkDive Live（本機離線 Whisper）", "BlinkDive Live（本地离线 Whisper）");
        CodexTitle.Text = T("Codex Voice (ChatGPT transcription)", "Codex 語音（ChatGPT 轉寫）", "Codex 语音（ChatGPT 转写）");
        GeminiTitle.Text = T("Gemini Live (bring your own API key)", "Gemini Live（使用自己的 API 金鑰）", "Gemini Live（使用自己的 API 密钥）");
        GeminiSub.Text = T("Optional cloud voice can be configured in Settings after setup.", "可在完成引導後於設定中選用雲端語音。", "可在完成引导后于设置中选用云端语音。");
        ContinuousLabel.Text = T("Continuous hands-free conversation", "連續免持對話", "连续免提对话");

        S3Title.Text = T("Choose your global shortcut", "設定全域快捷鍵", "设置全局快捷键");
        S3Subtitle.Text = T(
            "Pick a Skydive preset, record your own, or optionally import from ChatGPT desktop settings.",
            "選擇 Skydive 預設、自訂錄製，或在允許後從 ChatGPT 桌面設定匯入快捷鍵。",
            "选择 Skydive 默认、自定义录制，或在允许后从 ChatGPT 桌面设置导入快捷键。");
        SetupPresetSkydive.Content = T("Skydive (Ctrl+Shift+Space)", "Skydive 預設 (Ctrl+Shift+Space)", "Skydive 默认 (Ctrl+Shift+Space)");
        SetupPresetBlinkDive.Content = T("BlinkDive (Ctrl+Alt+Space)", "BlinkDive 預設 (Ctrl+Alt+Space)", "BlinkDive 默认 (Ctrl+Alt+Space)");
        SetupRecordBtn.Content = isRecordingShortcut ? T("Press keys…", "請按快捷鍵…", "请按快捷键…") : T("Record custom…", "自訂錄製…", "自定义录制…");
        SetupImportChatGPTBtn.Content = T("Allow & import from ChatGPT", "允許並從 ChatGPT 匯入", "允许并从 ChatGPT 导入");
        if (!isRecordingShortcut)
        {
            SetupShortcutNote.Text = T(
                "We never read ChatGPT's local config files unless you click Import.",
                "除非你點擊「匯入」，否則 BlinkDive 絕不會讀取 ChatGPT 本機設定檔。",
                "除非你点击“导入”，否则 BlinkDive 绝不会读取 ChatGPT 本地配置文件。");
        }

        S4Title.Text = T("You’re all set", "準備就緒", "准备就绪");
        S4Subtitle.Text = T(
            "BlinkDive lives quietly in your system tray. Closing the window hides it — right-click the tray icon → Quit to exit.",
            "BlinkDive 會常駐在右下角系統匣。關閉視窗只會縮小隱藏；在圖示上按右鍵選擇「結束」才會退出。",
            "BlinkDive 会常驻在右下角托盘。关闭窗口只会最小化隐藏；右键托盘图标选择“退出”才会退出。");
        ReadyLabelSummon.Text = T("Open bar", "喚起輸入列", "唤起输入栏");
        ReadyLabelVoice.Text = T("Talk", "語音", "语音");
        ReadyLabelPause.Text = T("Pause & take over", "暫停接管", "暂停接管");
        ReadyLabelStop.Text = T("Stop", "停止", "停止");
        ReadyLockHint.Text = S0LockHint.Text;

        BackBtn.Content = T("Back", "上一步", "上一步");
        KeyboardOnlySetup.Content = T("Use keyboard only (voice off)", "僅使用鍵盤（關閉語音）", "仅使用键盘（关闭语音）");
        ModelHeading.Text = T("Connect a model", "連接模型", "连接模型");
        ModelDescription.Text = T("Test and save your model here, or explicitly continue with local commands only.", "在此測試並儲存模型，或先使用本機指令。", "在此测试并保存模型，或先使用本地指令。");
        SetupModelTest.Content = T("Test & save", "測試並儲存", "测试并保存");
        SetupModelSkip.Content = T("Skip model for now", "暫時略過模型", "暂时跳过模型");
    }

    private void BuildWaveformBars()
    {
        WaveBars.Children.Clear();
        for (int i = 0; i < BarCount; i++)
        {
            double baseHeight = i is 0 or BarCount - 1 ? 6 : 8;
            var bar = new Border
            {
                Width = 4,
                Height = baseHeight,
                CornerRadius = new CornerRadius(2),
                Margin = new Thickness(4, 0, 4, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Background = new SolidColorBrush(Color.FromRgb(100, 116, 139))
            };
            waveBars[i] = bar;
            barLevels[i] = baseHeight;
            WaveBars.Children.Add(bar);
        }
    }

    private void BackClicked(object sender, RoutedEventArgs e)
    {
        if (stepIndex > 0 && !modelBusy)
        {
            isRecordingShortcut = false;
            stepIndex--;
            UpdateStepVisuals(animate: true);
        }
    }

    private async void NextClicked(object sender, RoutedEventArgs e)
    {
        if (modelBusy) return;
        isRecordingShortcut = false;
        if (!previewOnly)
        {
            if (stepIndex == 1 && !KeyboardOnly)
            {
                if (!micVerified || ProbeMicPermission() != MicPermissionState.Allowed)
                { MicHint.Text = T("Test your microphone with real speech, or choose keyboard only.", "請實際測試麥克風，或選擇僅鍵盤。", "请实际测试麦克风，或选择仅键盘。"); return; }
                int tier = Math.Clamp(Preferences.Read("WhisperModelTier", 0), 0, LocalWhisperAsr.Models.Length - 1);
                modelBusy = true; NextBtn.IsEnabled = false; BackBtn.IsEnabled = false;
                using var cts = new CancellationTokenSource(); setupWork = cts;
                try
                {
                    MicHint.Text = "Preparing local speech recognition…";
                    await LocalWhisperAsr.EnsureModelDownloadedAsync(tier, percent => Dispatcher.InvokeAsync(() => MicHint.Text = $"Preparing local speech recognition: {percent}%"), cts.Token);
                    if (!VoiceReady) { MicHint.Text = "Speech setup is not ready. Try again."; return; }
                }
                catch { MicHint.Text = "Speech setup failed. Retry or choose keyboard only."; return; }
                finally { setupWork = null; modelBusy = false; NextBtn.IsEnabled = true; BackBtn.IsEnabled = true; }
            }
            if (stepIndex == 1) inputSelected = true;
            if (stepIndex == 2 && !PrivacyChosen) { CodexConsentStateText.Text = T("Choose Allow or Keep off before continuing.", "請先選擇允許或保持關閉。", "请先选择允许或保持关闭。"); CodexConsentStateText.Visibility = Visibility.Visible; return; }
            if (stepIndex == 3 && !VerifyShortcut()) return;
            if (stepIndex == 4 && !modelVerified && !modelSkipped) { SetupModelStatus.Text = "Test and save a model, or explicitly skip."; return; }
        }
        if (stepIndex < TotalSteps - 1)
        {
            stepIndex++;
            UpdateStepVisuals(animate: true);
        }
        else
        {
            Finish(sender, e);
        }
    }

    private void UpdateStepVisuals(bool animate)
    {
        StartScene();
        if (stepIndex != 1 && micTester != null) StopMicTest();
        if (stepIndex == 1) micPollTimer.Start();
        else micPollTimer.Stop();

        for (int i = 0; i < TotalSteps; i++)
        {
            bool active = i == stepIndex;
            steps[i].Visibility = active ? Visibility.Visible : Visibility.Collapsed;
            if (active)
            {
                if (animate && Animate)
                {
                    var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
                    steps[i].BeginAnimation(OpacityProperty, new DoubleAnimation(0.0, 1.0, TimeSpan.FromMilliseconds(220)) { EasingFunction = ease });
                    if (steps[i].RenderTransform is TranslateTransform tt)
                        tt.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(12, 0, TimeSpan.FromMilliseconds(240)) { EasingFunction = ease });
                }
                else
                {
                    steps[i].Opacity = 1;
                }
            }
            double width = active ? 28 : 10;
            if (animate && Animate)
                dots[i].BeginAnimation(WidthProperty, new DoubleAnimation(width, TimeSpan.FromMilliseconds(220)));
            else dots[i].Width = width;
            dots[i].Background = (Brush)Resources[active ? "AccentSky" : (i < stepIndex ? "Accent" : "Line")];
        }

        BackBtn.Visibility = stepIndex > 0 ? Visibility.Visible : Visibility.Collapsed;
        NextBtn.Content = stepIndex == TotalSteps - 1
            ? T("Start using BlinkDive", "開始使用 BlinkDive", "开始使用 BlinkDive")
            : T("Continue", "繼續", "继续");

        if (stepIndex == 1 && MicPermissionGuide.Visibility == Visibility.Visible) StartPermissionDemoAnimation();
        else StopPermissionDemoAnimation();

        if (stepIndex == 5)
        {
            RefreshShortcutPreview();
            SetupReadySummary.Text = (KeyboardOnly ? T("Keyboard only", "僅鍵盤", "仅键盘") : T("Microphone and local speech configured", "麥克風及本機語音已設定", "麦克风及本地语音已配置")) + " · " +
                (modelVerified ? T("Model verified", "模型已驗證", "模型已验证") : T("Local commands only", "僅本機指令", "仅本地指令"));
        }
    }

    private static MicPermissionState ProbeMicPermission()
    {
        try
        {
            static bool IsDenied(RegistryKey root, string path)
            {
                using var k = root.OpenSubKey(path);
                return k?.GetValue("Value") is string v && v.Equals("Deny", StringComparison.OrdinalIgnoreCase);
            }
            const string micRoot = @"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";
            const string nonPackaged = micRoot + @"\NonPackaged";
            if (IsDenied(Registry.LocalMachine, micRoot) || IsDenied(Registry.CurrentUser, micRoot))
                return MicPermissionState.DeniedSystem;
            if (IsDenied(Registry.LocalMachine, nonPackaged) || IsDenied(Registry.CurrentUser, nonPackaged))
                return MicPermissionState.DeniedDesktopApps;
        }
        catch (Exception) { }
        try { if (waveInGetNumDevs() <= 0) return MicPermissionState.NoDevice; }
        catch (Exception) { }
        return MicPermissionState.Allowed;
    }

    private void RefreshMicPermission(bool fromPoll)
    {
        var state = ProbeMicPermission();
        if (state != lastMicState) { guideOverride = null; if (state != MicPermissionState.Allowed) micVerified = false; }
        TestMicBtn.IsEnabled = !KeyboardOnly && !modelBusy;
        lastMicState = state;
        var emerald = Color.FromRgb(62, 207, 142);
        var amber = Color.FromRgb(245, 158, 11);
        var rose = Color.FromRgb(248, 113, 113);

        switch (state)
        {
            case MicPermissionState.Allowed:
                MicPermDot.Fill = new SolidColorBrush(emerald);
                MicPermBadgeText.Text = T("Allowed", "已允許", "已允许");
                MicPermBadgeText.Foreground = (Brush)Resources["Accent"];
                MicPermBadge.Background = new SolidColorBrush(Color.FromArgb(26, 62, 207, 142));
                MicPermBadge.BorderBrush = new SolidColorBrush(Color.FromArgb(90, 62, 207, 142));
                if (micTester == null)
                {
                    if (KeyboardOnly) {
                        MicStatus.Text=T("Keyboard only","僅鍵盤","仅键盘");
                        MicHint.Text=T("Voice is not configured.","未設定語音。","未配置语音。");
                    } else if (micVerified) {
                        MicStatus.Text=T("Speech verified","語音已驗證","语音已验证");
                        MicHint.Text=T("Offline recognition succeeded.","本機語音辨識成功。","本地语音识别成功。");
                    } else {
                        MicStatus.Text = fromPoll ? T("Permission granted — ready", "已取得權限，可以測試", "已获得权限，可以测试") : T("Ready to test", "準備測試", "准备测试");
                        MicHint.Text = T("Say a quick phrase to watch the live waveform react.", "說一句話看看下方即時波形跳動。", "说一句话看看下方实时波形跳动。");
                    }
                }
                break;
            case MicPermissionState.DeniedSystem:
            case MicPermissionState.DeniedDesktopApps:
                MicPermDot.Fill = new SolidColorBrush(amber);
                MicPermBadgeText.Text = T("Permission needed", "需要權限", "需要权限");
                MicPermBadgeText.Foreground = (Brush)Resources["Warning"];
                MicPermBadge.Background = new SolidColorBrush(Color.FromArgb(30, 245, 158, 11));
                MicPermBadge.BorderBrush = new SolidColorBrush(Color.FromArgb(110, 245, 158, 11));
                if (micTester == null)
                {
                    MicStatus.Text = T("Permission required", "尚未開啟麥克風權限", "尚未开启麦克风权限");
                    MicHint.Text = T("Follow the animated guide below to allow microphone access.", "請依照下方動畫開啟麥克風權限。", "请按下方动画开启麦克风权限。");
                }
                break;
            case MicPermissionState.NoDevice:
                MicPermDot.Fill = new SolidColorBrush(rose);
                MicPermBadgeText.Text = T("No microphone", "未偵測到麥克風", "未检测到麦克风");
                MicPermBadgeText.Foreground = (Brush)Resources["Error"];
                MicPermBadge.Background = new SolidColorBrush(Color.FromArgb(26, 248, 113, 113));
                MicPermBadge.BorderBrush = new SolidColorBrush(Color.FromArgb(95, 248, 113, 113));
                if (micTester == null)
                {
                    MicStatus.Text = T("No microphone detected", "找不到麥克風裝置", "找不到麦克风设备");
                    MicHint.Text = T("Plug in a mic or type commands anytime.", "接上麥克風即可測試，也可以隨時打字控制。", "接上麦克风即可测试，也可以随时打字控制。");
                }
                break;
        }

        bool showGuide = guideOverride ?? (state != MicPermissionState.Allowed);
        MicPermissionGuide.Visibility = showGuide ? Visibility.Visible : Visibility.Collapsed;
        GuideToggleBtn.Content = showGuide ? T("Hide guide", "收起教學", "收起引导") : T("Show guide", "查看教學", "查看引导");
        if (showGuide && stepIndex == 1) StartPermissionDemoAnimation();
        else StopPermissionDemoAnimation();
    }

    private void TogglePermissionGuide(object sender, RoutedEventArgs e)
    {
        bool show = MicPermissionGuide.Visibility != Visibility.Visible;
        guideOverride = show;
        MicPermissionGuide.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        GuideToggleBtn.Content = show ? T("Hide guide", "收起教學", "收起引导") : T("Show guide", "查看教學", "查看引导");
        if (show && stepIndex == 1) StartPermissionDemoAnimation();
        else StopPermissionDemoAnimation();
    }

    private void OpenMicPrivacy(object sender, RoutedEventArgs e)
    {
        try { Process.Start(new ProcessStartInfo("ms-settings:privacy-microphone") { UseShellExecute = true }); }
        catch (Exception) { }
    }

    private void StartPermissionDemoAnimation()
    {
        if (permAnimRunning || !Animate) return;
        permAnimRunning = true;
        var offColor = ((SolidColorBrush)Resources["ToggleOff"]).Color;
        var onColor = Color.FromRgb(62, 207, 142);

        PermTrack1.Background = new SolidColorBrush(offColor);
        PermTrack2.Background = new SolidColorBrush(offColor);

        var sb = new Storyboard { RepeatBehavior = RepeatBehavior.Forever, Duration = TimeSpan.FromSeconds(3.2) };

        void AddToggle(Border track, System.Windows.Shapes.Ellipse knob, double startSec)
        {
            var slide = new DoubleAnimationUsingKeyFrames();
            slide.KeyFrames.Add(new DiscreteDoubleKeyFrame(0, KeyTime.FromTimeSpan(TimeSpan.Zero)));
            slide.KeyFrames.Add(new EasingDoubleKeyFrame(18, KeyTime.FromTimeSpan(TimeSpan.FromSeconds(startSec + 0.35)))
            {
                EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
            });
            slide.KeyFrames.Add(new DiscreteDoubleKeyFrame(18, KeyTime.FromTimeSpan(TimeSpan.FromSeconds(2.7))));
            slide.KeyFrames.Add(new DiscreteDoubleKeyFrame(0, KeyTime.FromTimeSpan(TimeSpan.FromSeconds(3.0))));
            Storyboard.SetTarget(slide, knob);
            Storyboard.SetTargetProperty(slide, new PropertyPath("(UIElement.RenderTransform).(TranslateTransform.X)"));
            sb.Children.Add(slide);

            var colorAnim = new ColorAnimationUsingKeyFrames();
            colorAnim.KeyFrames.Add(new DiscreteColorKeyFrame(offColor, KeyTime.FromTimeSpan(TimeSpan.Zero)));
            colorAnim.KeyFrames.Add(new LinearColorKeyFrame(onColor, KeyTime.FromTimeSpan(TimeSpan.FromSeconds(startSec + 0.35))));
            colorAnim.KeyFrames.Add(new DiscreteColorKeyFrame(onColor, KeyTime.FromTimeSpan(TimeSpan.FromSeconds(2.7))));
            colorAnim.KeyFrames.Add(new DiscreteColorKeyFrame(offColor, KeyTime.FromTimeSpan(TimeSpan.FromSeconds(3.0))));
            Storyboard.SetTarget(colorAnim, track);
            Storyboard.SetTargetProperty(colorAnim, new PropertyPath("(Border.Background).(SolidColorBrush.Color)"));
            sb.Children.Add(colorAnim);
        }

        AddToggle(PermTrack1, PermKnob1, 0.35);
        AddToggle(PermTrack2, PermKnob2, 1.15);
        permGuideStoryboard = sb;
        sb.Begin(this, isControllable: true);
    }

    private void StopPermissionDemoAnimation()
    {
        if (!permAnimRunning) return;
        permAnimRunning = false;
        permGuideStoryboard?.Stop(this);
        permGuideStoryboard = null;
        if (PermKnob1.RenderTransform is TranslateTransform t1) t1.X = 0;
        if (PermKnob2.RenderTransform is TranslateTransform t2) t2.X = 0;
        PermTrack1.Background = (Brush)Resources["ToggleOff"];
        PermTrack2.Background = (Brush)Resources["ToggleOff"];
    }

    private async void ToggleMicTest(object sender, RoutedEventArgs e)
    {
        if (micTester != null) { micTester.StopAndSubmit(); return; }
        if (modelBusy || KeyboardOnly || previewOnly) return;
        micVerified = false; micSignal = false;
        var state = ProbeMicPermission();
        if (state is MicPermissionState.DeniedSystem or MicPermissionState.DeniedDesktopApps)
        {
            RefreshMicPermission(fromPoll: false);
            return;
        }
        var cts = new CancellationTokenSource();
        micTestCts = cts;
        RemoteVoiceRecorder? tester = null;
        tester = new RemoteVoiceRecorder(level => Dispatcher.InvokeAsync(() =>
        {
            if (micTester == tester) { if (level >= 4) micSignal = true; UpdateWaveform(level); }
        }));
        micTester = tester;
        TestMicBtn.Content = T("Stop test", "停止測試", "停止测试");
        MicStatus.Text = T("Listening live…", "正在即時偵測…", "正在实时检测…");
        MicHint.Text = T("Speak normally — watch the green bars react.", "請正常說話，觀察波形跳動。", "请正常说话，观察波形跳动。");
        bool failed = false;
        try
        {
            byte[]? audio = await tester.RecordUtteranceAsync(cts.Token);
            if (audio == null || !micSignal || cts.IsCancellationRequested) return;
            modelBusy = true; NextBtn.IsEnabled = false; BackBtn.IsEnabled = false;
            int tier = Math.Clamp(Preferences.Read("WhisperModelTier", 0), 0, LocalWhisperAsr.Models.Length - 1);
            int speechLanguage = lang == 2 ? 2 : lang == 3 ? 2 : 1;
            MicStatus.Text = "Testing offline speech recognition…";
            string recognized = await LocalWhisperAsr.TranscribePcm16Async(audio, tier, speechLanguage,
                status => Dispatcher.InvokeAsync(() => MicHint.Text = status), cts.Token);
            micVerified = !string.IsNullOrWhiteSpace(recognized);
            if (!micVerified) { failed = true; MicHint.Text = "No words recognized. Please retry."; }
            else { MicHint.Text = "Speech recognized successfully."; SavePref("SpeechLanguage", speechLanguage); }
        }
        catch (OperationCanceledException) { }
        catch (Exception err)
        {
            failed = true;
            MicStatus.Text = T("Microphone unavailable", "無法使用麥克風", "无法使用麦克风");
            MicHint.Text = err.Message;
        }
        finally
        {
            modelBusy = false; NextBtn.IsEnabled = true; BackBtn.IsEnabled = true;
            if (micTester == tester) StopMicTest(failed);
            else tester.Dispose();
        }
    }

    private void UpdateWaveform(int level)
    {
        double norm = Math.Clamp(level / 38.0, 0.0, 1.0);
        for (int i = 0; i < BarCount - 1; i++) barLevels[i] = barLevels[i + 1];
        barLevels[^1] = 8 + norm * 42;
        for (int i = 0; i < BarCount; i++)
        {
            double weight = 0.55 + 0.45 * Math.Sin((i / (double)(BarCount - 1)) * Math.PI);
            waveBars[i].Height = Math.Max(6, barLevels[i] * weight);
            byte alpha = (byte)Math.Clamp(95 + (int)(norm * 160), 95, 255);
            waveBars[i].Background = norm > 0.14
                ? new SolidColorBrush(Color.FromArgb(alpha, 56, 189, 248))
                : new SolidColorBrush(Color.FromRgb(100, 116, 139));
        }
    }

    private void StopMicTest(bool failed = false)
    {
        var cts = micTestCts; micTestCts = null;
        var tester = micTester; micTester = null;
        cts?.Cancel(); cts?.Dispose(); tester?.Dispose();
        TestMicBtn.Content = T("Test mic", "測試麥克風", "测试麦克风");
        if (tester != null && !failed && micVerified && lastMicState == MicPermissionState.Allowed)
        {
            MicStatus.Text = T("Test complete", "測試完成", "测试完成");
            MicHint.Text = T("Click Test mic to check again anytime.", "隨時可再次點擊測試麥克風。", "随时可再次点击测试麦克风。");
        }
        for (int i = 0; i < BarCount; i++)
        {
            barLevels[i] = 8;
            waveBars[i].Height = i is 0 or BarCount - 1 ? 6 : 8;
            waveBars[i].Background = new SolidColorBrush(Color.FromRgb(100, 116, 139));
        }
    }

    private void RefreshCodexCard()
    {
        // Metadata-only existence check — NEVER reads ~/.codex/auth.json or DPAPI secrets before consent!
        bool fileExists = CodexPrivacy.AuthFileExists();
        bool consented = ChatGPTAccount.HasCodexCredentialConsent();
        if (consented)
        {
            CodexDetectText.Text = T("Allowed", "已允許", "已允许");
            CodexDetectText.Foreground = (Brush)Resources["Accent"];
            CodexConsentStateText.Text = T(
                "Local read allowed (never uploaded to BlinkDive). You can revoke anytime in Settings.",
                "已允許本機讀取（絕不上傳至 BlinkDive），可隨時於設定撤銷。",
                "已允许本地读取（绝不上传到 BlinkDive），可随时在设置中撤销。");
            CodexConsentStateText.Visibility = Visibility.Visible;
        }
        else if (ChatGPTAccount.HasDeclinedCodexCredentials())
        {
            CodexDetectText.Text = T("Kept off", "維持關閉", "保持关闭");
            CodexDetectText.Foreground = (Brush)Resources["Secondary"];
            CodexConsentStateText.Visibility = Visibility.Collapsed;
        }
        else if (fileExists)
        {
            CodexDetectText.Text = T("Detected · not read", "已偵測 · 尚未讀取", "已检测 · 尚未读取");
            CodexDetectText.Foreground = (Brush)Resources["AccentSky"];
            CodexConsentStateText.Visibility = Visibility.Collapsed;
        }
        else
        {
            CodexDetectText.Text = T("Not found locally", "未偵測到本機檔案", "未检测到本地文件");
            CodexDetectText.Foreground = (Brush)Resources["Secondary"];
            CodexConsentStateText.Visibility = Visibility.Collapsed;
        }
    }

    private void AllowCodexClicked(object sender, RoutedEventArgs e)
    {
        if (!previewOnly)
        {
            ChatGPTAccount.GrantCodexCredentialConsent();
        }
        RefreshCodexCard();
        RefreshEngineCards();
    }

    private void SkipCodexClicked(object sender, RoutedEventArgs e)
    {
        if (!previewOnly)
        {
            ChatGPTAccount.DeclineCodexCredentials();
            ChatGPTAccount.RevokeCodexVoiceConsent();
        }
        selectedVoiceEngine = 0;
        if (!previewOnly) SavePref("LiveVoice", 0);
        CodexConsentStateText.Text = T(
            "Skipped — BlinkDive will not read ~/.codex/auth.json.",
            "已略過，BlinkDive 不會讀取 ~/.codex/auth.json。",
            "已跳过，BlinkDive 不会读取 ~/.codex/auth.json。");
        CodexConsentStateText.Foreground = (Brush)Resources["Secondary"];
        CodexConsentStateText.Visibility = Visibility.Visible;
        CodexDetectText.Text = T("Kept off", "維持關閉", "保持关闭");
        RefreshEngineCards();
    }

    private void SelectVoice(object sender, RoutedEventArgs e)
    {
        int engine = sender == CardCodex ? 2 : sender == CardGemini ? 1 : 0;
        if (engine == selectedVoiceEngine) return;
        if (engine == 2 && !previewOnly && ChatGPTAccount.HasCodexCredentialConsent())
            ChatGPTAccount.GrantCodexVoiceConsent();
        selectedVoiceEngine = engine;
        if (!previewOnly) SavePref("LiveVoice", selectedVoiceEngine);
    }

    private void RefreshEngineCards()
    {
        bool consented = ChatGPTAccount.HasCodexCredentialConsent();
        CardCodex.IsEnabled = false;
        CardGemini.IsEnabled = false;
        selectedVoiceEngine = 0;
        if (selectedVoiceEngine == 2 && (!consented || !ChatGPTAccount.HasCodexVoiceConsent()))
            selectedVoiceEngine = 0;
        CardLocal.IsChecked = selectedVoiceEngine == 0;
        CardCodex.IsChecked = selectedVoiceEngine == 2;
        CardGemini.IsChecked = selectedVoiceEngine == 1;

        bool hasWhisper = LocalWhisperAsr.HasReadyModel();
        var spec = LocalWhisperAsr.FindAnyDownloadedModel();
        BadgeLocalText.Text = hasWhisper ? T("Ready", "就緒", "就绪") : T("Offline", "離線", "离线");
        LocalSub.Text = hasWhisper && spec != null
            ? T($"{spec.DisplayName} ready on disk. Audio stays private.", $"{spec.DisplayName} 已就緒，音訊完全保留於本機。", $"{spec.DisplayName} 已就绪，音频完全保留在本地。")
            : T("Audio stays 100% on this PC. Auto-downloads Whisper on first use.", "音訊 100% 留在本機，首次使用會自動下載 Whisper。", "音频 100% 留在本地，首次使用自动下载 Whisper。");

        bool hasFile = CodexPrivacy.AuthFileExists();
        BadgeCodexText.Text = consented ? T("Allowed", "已允許", "已允许") : (hasFile ? T("Detected", "已偵測", "已检测") : "ChatGPT");
        BadgeCodexText.Foreground = (Brush)Resources[consented ? "Accent" : "Secondary"];
        CodexSub.Text = consented
            ? T("Select to send your audio to ChatGPT for transcription.", "選取後允許傳送音訊至 ChatGPT 轉寫。", "选择后允许发送音频至 ChatGPT 转写。")
            : T("Only reads ~/.codex/auth.json if you click Allow above.", "唯有點擊上方「允許」後才會讀取 ~/.codex/auth.json。", "仅在点击上方“允许”后才会读取 ~/.codex/auth.json。");
    }

    private void RefreshShortcutPreview()
    {
        SetupShortcutPreview.Text = chosenShortcut.Format();
        HighlightKeys();
        ReadyKeySummon.Text = chosenShortcut.Format(spaced: false);
    }

    private void ApplySkydivePreset(object sender, RoutedEventArgs e)
    {
        isRecordingShortcut = false;
        chosenShortcut = ShortcutBinding.SkydiveDefault;
        RefreshShortcutPreview();
        SetupRecordBtn.Content = T("Record custom…", "自訂錄製…", "自定义录制…");
        SetupShortcutNote.Text = T(
            "Applied Skydive default (Ctrl + Shift + Space). If ChatGPT is running with the same key, you can change it anytime in Settings.",
            "已套用 Skydive 預設（Ctrl + Shift + Space）。若與 ChatGPT 衝突，可隨時在設定更改。",
            "已应用 Skydive 默认（Ctrl + Shift + Space）。若与 ChatGPT 冲突，可随时在设置更改。");
    }

    private void ApplyBlinkDivePreset(object sender, RoutedEventArgs e)
    {
        isRecordingShortcut = false;
        chosenShortcut = ShortcutBinding.BlinkDiveDefault;
        RefreshShortcutPreview();
        SetupRecordBtn.Content = T("Record custom…", "自訂錄製…", "自定义录制…");
        SetupShortcutNote.Text = T(
            "Applied BlinkDive default (Ctrl + Alt + Space) — won't conflict with ChatGPT.",
            "已套用 BlinkDive 預設（Ctrl + Alt + Space），不會與 ChatGPT 預設衝突。",
            "已应用 BlinkDive 默认（Ctrl + Alt + Space），不会与 ChatGPT 默认冲突。");
    }

    private void ToggleSetupRecord(object sender, RoutedEventArgs e)
    {
        isRecordingShortcut = !isRecordingShortcut;
        SetupRecordBtn.Content = isRecordingShortcut ? T("Press keys…", "請按快捷鍵…", "请按快捷键…") : T("Record custom…", "自訂錄製…", "自定义录制…");
        if (isRecordingShortcut)
            SetupShortcutNote.Text = T("Hold Ctrl/Alt/Shift/Win and press a key. Press Esc to cancel.", "按住 Ctrl/Alt/Shift/Win 搭配任意按鍵，按 Esc 取消。", "按住 Ctrl/Alt/Shift/Win 搭配任意按键，按 Esc 取消。");
    }

    private void ImportChatGPTShortcutClicked(object sender, RoutedEventArgs e)
    {
        isRecordingShortcut = false;
        if (!previewOnly) SavePref("AllowChatGPTShortcutImport", 1);
        var result = ShortcutConfig.TryImportFromChatGPT(lang);
        if (result.Found && result.Binding != null)
        {
            chosenShortcut = result.Binding;
            RefreshShortcutPreview();
        }
        SetupShortcutNote.Text = result.Message;
    }

    private void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (isRecordingShortcut)
        {
            Key actualKey = e.Key == Key.System ? e.SystemKey : e.Key;
            e.Handled = true;
            if (actualKey == Key.Escape)
            {
                isRecordingShortcut = false;
                SetupRecordBtn.Content = T("Record custom…", "自訂錄製…", "自定义录制…");
                SetupShortcutNote.Text = T("Recording cancelled.", "已取消錄製。", "已取消录制。");
                return;
            }
            if (actualKey is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or
                Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin or Key.System)
                return;
            var mods = ShortcutModifiers.None;
            var kbMods = Keyboard.Modifiers;
            if (kbMods.HasFlag(ModifierKeys.Control)) mods |= ShortcutModifiers.Ctrl;
            if (kbMods.HasFlag(ModifierKeys.Alt)) mods |= ShortcutModifiers.Alt;
            if (kbMods.HasFlag(ModifierKeys.Shift)) mods |= ShortcutModifiers.Shift;
            if (kbMods.HasFlag(ModifierKeys.Windows)) mods |= ShortcutModifiers.Win;
            string? keyName = Preferences.KeyToShortcutName(actualKey);
            if (mods != ShortcutModifiers.None && keyName != null)
            {
                var candidate = new ShortcutBinding(mods, keyName, "custom");
                if (candidate.IsValid)
                {
                    chosenShortcut = candidate;
                    isRecordingShortcut = false;
                    SetupRecordBtn.Content = T("Record custom…", "自訂錄製…", "自定义录制…");
                    RefreshShortcutPreview();
                    SetupShortcutNote.Text = T($"Set to {candidate.Format()}.", $"已設定為 {candidate.Format()}。", $"已设置为 {candidate.Format()}。");
                    return;
                }
            }
            SetupShortcutNote.Text = T("Pick a modifier + valid key.", "請選擇修飾鍵搭配有效按鍵。", "请选择修饰键搭配有效按键。");
            return;
        }
        if (e.Key == Key.Escape)
        {
            CloseClicked(sender, e);
            e.Handled = true;
        }
    }

    private void CloseClicked(object sender, RoutedEventArgs e)
    {
        StopMicTest();
        try { DialogResult = false; }
        catch (InvalidOperationException) { Close(); }
    }

    private void InputModeChanged(object sender, RoutedEventArgs e)
    {
        if (!initialized) return;
        inputSelected = false;
        if (KeyboardOnly) StopMicTest();
        RefreshMicPermission(fromPoll:false);
    }

    private bool VerifyShortcut()
    {
        var hwnd = new System.Windows.Interop.WindowInteropHelper(this).Handle;
        if (Owner != null && chosenShortcut.IsValid && chosenShortcut.Serialize() == Preferences.ReadString("ShortcutBinding"))
        { shortcutVerified = true; return true; }
        if (chosenShortcut.IsValid && chosenShortcut.VirtualKey is { } vk &&
            Native.RegisterHotKey(hwnd, 716, chosenShortcut.Win32Modifiers, vk))
        {
            Native.UnregisterHotKey(hwnd, 716);
            shortcutVerified = true; return true;
        }
        shortcutVerified = false;
        SetupShortcutNote.Text = T("This shortcut is unavailable. Choose a different one.", "此快捷鍵無法使用，請更換。", "此快捷键无法使用，请更换。");
        return false;
    }

    private void SetupProviderChanged(object sender, SelectionChangedEventArgs e)
    {
        if (SetupProvider.SelectedItem is not ProviderInfo provider || SetupModelId == null) return;
        SetupModelId.Text = provider.Models.FirstOrDefault() ?? "";
        SetupModelUrl.Text = provider.Api;
        SetupModelKey.Clear();
        ModelFieldChanged(sender, e);
    }

    private void ModelFieldChanged(object sender, RoutedEventArgs e)
    {
        if (!initialized || modelBusy) return;
        modelVerified = false; modelSkipped = false;
        SetupModelStatus.Text = "";
    }

    private void SkipSetupModel(object sender, RoutedEventArgs e)
    {
        if (modelBusy) return;
        modelSkipped = true; modelVerified = false;
        SetupModelKey.Clear();
        modelSkipped = true;
        SetupModelStatus.Text = T("Model skipped. Local commands remain available.", "已略過模型，仍可使用本機指令。", "已跳过模型，仍可使用本地指令。");
    }

    private async void TestSetupModel(object sender, RoutedEventArgs e)
    {
        if (modelBusy || previewOnly || SetupProvider.SelectedItem is not ProviderInfo info) return;
        string key = SetupModelKey.Password.Trim(), rawUrl = SetupModelUrl.Text.Trim(), modelId = SetupModelId.Text.Trim();
        if (info.RequiresKey && key.Length == 0) { SetupModelStatus.Text = "Enter your provider API key."; return; }
        modelBusy = true; modelVerified = false; modelSkipped = false;
        SetupProvider.IsEnabled = SetupModelId.IsEnabled = SetupModelUrl.IsEnabled = SetupModelKey.IsEnabled = false;
        BackBtn.IsEnabled = NextBtn.IsEnabled = SetupModelTest.IsEnabled = SetupModelSkip.IsEnabled = false;
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(25)); setupWork = cts;
        try {
            var proto = info.IsAnthropic ? ProviderProtocol.Anthropic : ProviderProtocol.OpenAI;
            string endpoint = ProviderCatalog.NormalizeEndpoint(rawUrl, proto);
            using var client = new ChatModel(endpoint, modelId, false, key, proto, info.Name);
            SetupModelStatus.Text = "Testing connection with a sample request…";
            var plan = await client.PlanAsync("Start a blank document", ["New Document", "Open", "Export"], cts.Token);
            if (plan.Steps is not { Length: 1 } || plan.Steps[0] != "New Document") throw new InvalidOperationException("Model did not select the requested control.");
            cts.Token.ThrowIfCancellationRequested();
            if (key.Length > 0 && !SecretStore.SaveExplicitProvider(info, rawUrl, key)) throw new InvalidOperationException("Secure storage failed.");
            SavePrefString($"ProviderModel:{info.Id}", modelId);
            SavePrefString($"ProviderUrl:{info.Id}", rawUrl);
            SavePrefString("ActiveProviderId", info.Id);
            SavePrefString("ActiveProviderModel", modelId);
            SavePrefString("ActiveProviderUrl", rawUrl);
            SavePrefString("SetupVerifiedProvider", info.Id);
            if (Preferences.ReadString("ActiveProviderId") != info.Id || Preferences.ReadString("ActiveProviderModel") != modelId || Preferences.ReadString("ActiveProviderUrl") != rawUrl)
                throw new InvalidOperationException("Could not save the model.");
            SetupModelKey.Clear(); modelVerified = true;
            SetupModelStatus.Text = T("Connection verified and saved.", "連線已驗證並儲存。", "连接已验证并保存。");
        } catch { SetupModelStatus.Text = T("Model connection or secure save failed. Check settings and retry.", "模型連線或安全儲存失敗，請檢查後重試。", "模型连接或安全保存失败，请检查后重试。"); }
        finally {
            setupWork = null; modelBusy = false;
            SetupProvider.IsEnabled = SetupModelId.IsEnabled = SetupModelUrl.IsEnabled = SetupModelKey.IsEnabled = true;
            BackBtn.IsEnabled = NextBtn.IsEnabled = SetupModelTest.IsEnabled = SetupModelSkip.IsEnabled = true;
        }
    }

    private void Finish(object sender, RoutedEventArgs e)
    {
        StopMicTest();
        if (!previewOnly)
        {
            if (!SetupGate.CanFinish(inputSelected, VoiceReady, PrivacyChosen, shortcutVerified && VerifyShortcut(), modelVerified, modelSkipped))
            {
                MessageBox.Show(T("Setup is incomplete. Return to the unfinished step.", "引導未完成，請回到尚未完成的步驟。", "引导未完成，请回到未完成的步骤。"));
                return;
            }
            SavePrefString("SetupInputMode", KeyboardOnly ? "keyboard" : "voice");
            SavePrefString("SetupModelChoice", modelVerified ? "verified" : "skipped");
            if (modelSkipped) { SavePrefString("ActiveProviderId", ""); SavePrefString("ActiveProviderModel", ""); SavePrefString("ActiveProviderUrl", ""); SavePrefString("SetupVerifiedProvider", ""); }
            SavePref("AppLanguage", lang);
            SavePref("ContinuousVoice", !KeyboardOnly && ContinuousToggle.IsChecked == true ? 1 : 0);
            SavePref("LiveVoice", selectedVoiceEngine);
            SavePrefString("ShortcutBinding", chosenShortcut.Serialize());
            SavePrefString("ShortcutBindingSource", chosenShortcut.Source);
            if (Preferences.ReadString("SetupInputMode") != (KeyboardOnly ? "keyboard" : "voice") ||
                Preferences.ReadString("SetupModelChoice") != (modelVerified ? "verified" : "skipped"))
            { MessageBox.Show("Could not save setup preferences."); return; }
            MarkCompleted();
            if (ShouldShow())
            {
                MessageBox.Show(T("Setup could not be saved. Please try again.", "無法儲存引導設定，請重試。", "无法保存引导设置，请重试。"));
                return;
            }
        }
        try { DialogResult = true; }
        catch (InvalidOperationException) { Close(); }
    }

    private void OnWindowClosed(object? sender, EventArgs e)
    {
        setupWork?.Cancel();
        micPollTimer.Stop();
        demoTimer.Stop();
        playback.Stop();
        StopPermissionDemoAnimation();
        StopMicTest();
    }
}
