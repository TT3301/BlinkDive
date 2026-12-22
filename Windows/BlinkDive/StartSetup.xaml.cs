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
    private const int TotalSteps = 5;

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
    private readonly DispatcherTimer waveIdleTimer;

    private int stepIndex;
    private int lang;
    private int demoAct;
    private int demoTick;
    private bool demoPlaying = true;
    private int selectedVoiceEngine;
    private bool isRecordingShortcut;
    private ShortcutBinding chosenShortcut = ShortcutBinding.BlinkDiveDefault;
    private RemoteVoiceRecorder? micTester;
    private CancellationTokenSource? micTestCts;
    private MicPermissionState lastMicState = MicPermissionState.Allowed;
    private bool? guideOverride;
    private bool permAnimRunning;
    private Storyboard? permGuideStoryboard;

    public StartSetup(bool previewOnly = false)
    {
        this.previewOnly = previewOnly;
        InitializeComponent();

        lang = Preferences.Read("AppLanguage", 0);
        Width = Math.Min(Width, SystemParameters.WorkArea.Width - 24);
        Height = Math.Min(Height, SystemParameters.WorkArea.Height - 24);
        ApplyTheme();

        steps = [Step0, Step1, Step2, Step3, Step4];
        dots = [Dot0, Dot1, Dot2, Dot3, Dot4];

        string savedShortcut = Preferences.ReadString("ShortcutBinding");
        if (ShortcutConfig.TryParse(savedShortcut, Preferences.ReadString("ShortcutBindingSource"), out var parsed) && parsed != null)
            chosenShortcut = parsed;

        micPollTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1200) };
        micPollTimer.Tick += (_, _) => RefreshMicPermission(fromPoll: true);

        demoTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(2600) };
        demoTimer.Tick += (_, _) =>
        {
            if (!demoPlaying || stepIndex != 0) return;
            demoAct = (demoAct + 1) % 3;
            PlayDemoAct(demoAct);
        };

        waveIdleTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(110) };
        waveIdleTimer.Tick += (_, _) => AnimateDemoWaveTick();

        BuildWaveformBars();

        ContinuousToggle.IsChecked = Preferences.Read("ContinuousVoice", 1) == 1;
        selectedVoiceEngine = Math.Clamp(Preferences.Read("LiveVoice", 0), 0, 2);
        ApplyLocale();
        RefreshEngineCards();
        RefreshCodexCard();
        RefreshShortcutPreview();
        RefreshMicPermission(fromPoll: false);
        UpdateStepVisuals(animate: false);
        SetupSnow.IsEnabledSnow = Preferences.Read("ChristmasSnow", 0) == 1;

        if (Animate)
        {
            StartAmbientAuras();
            PlayDemoAct(0);
            demoTimer.Start();
            waveIdleTimer.Start();
        }
        else
        {
            PlayDemoAct(1);
        }
    }

    private bool Animate => SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast;

    private void ApplyTheme()
    {
        bool light = Preferences.IsLightTheme(Preferences.Read("Theme", 0));
        void Set(string key, string day, string night)
        {
            var b = new SolidColorBrush((Color)ColorConverter.ConvertFromString(light ? day : night));
            b.Freeze();
            Resources[key] = b;
        }

        Set("Canvas", "#FFFFFF", "#151518");
        Set("Group", "#F5F5F7", "#222226");
        Set("Hover", "#EAEAEF", "#2D2D33");
        Set("Line", "#DCDCE2", "#34343B");
        Set("Ink", "#111113", "#F5F5F7");
        Set("Secondary", "#5A5A63", "#A8A8B3");
        Set("PrimaryBg", "#111113", "#FFFFFF");
        Set("PrimaryFg", "#FFFFFF", "#0A0A0C");
        Set("Accent", "#087A4B", "#3ECF8E");
        Set("AccentSky", "#0284C7", "#38BDF8");
        Set("ToggleOff", "#C7C7CE", "#3F3F46");
        Set("Warning", "#925304", "#FDE68A");
        Set("Error", "#B42318", "#FECACA");
        // Mini-desktop stage stays moody & legible in both modes (just like Skydive hero card)
        Set("StageBg", "#11131C", "#0C0E14");
        Set("StageLine", "#2A2F42", "#262B3C");
        Set("MockWinBg", "#1C202E", "#171A24");
        Set("MockRowBg", "#262B3D", "#202432");
        Set("MockInk", "#F4F5F8", "#F4F5F8");
        Set("MockMuted", "#9BA3B8", "#9BA3B8");
    }

    internal static bool ShouldShow() => Preferences.Read("SawStartSetup", 0) != 1;
    internal static void MarkSeen() => SavePref("SawStartSetup", 1);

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
            PlayDemoAct(demoAct);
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
        CloseBtn.ToolTip = T("Skip setup", "略過引導", "跳过引导");

        S0Eyebrow.Text = T("MEET BLINKDIVE", "認識 BLINKDIVE", "认识 BLINKDIVE");
        S0Title.Text = T("Talk or type. Watch it act on your desktop.", "說一句或打一行，直接幫你操作桌面。", "说一句或打一行，直接帮你操作桌面。");
        S0Subtitle.Text = T(
            "A calm floating companion that sits at the top of your screen and stays ready in your system tray.",
            "安靜浮動在螢幕上方的智慧夥伴，關閉視窗時常駐右下角系統匣隨時待命。",
            "安静浮动在屏幕顶部的智能伙伴，关闭窗口时常驻右下角托盘随时待命。");
        MockAppTitle.Text = T("Display settings", "顯示設定", "显示设置");
        MockRowTitle.Text = T("Dark Mode", "深色模式", "深色模式");
        MockRowSub.Text = T("Reduce glare while working at night", "降低夜間工作時的螢幕眩光", "降低夜间工作时的屏幕眩光");
        StageTrayBadge.Text = T("Closing hides to tray · Right-click → Quit", "關閉縮小至系統匣 · 右鍵圖示結束", "关闭最小化到托盘 · 右键图标退出");
        ActBtn0.Content = T("1 · Summon", "1 · 喚起", "1 · 唤起");
        ActBtn1.Content = T("2 · Speak", "2 · 說話", "2 · 说话");
        ActBtn2.Content = T("3 · Watch & stop", "3 · 執行與停止", "3 · 执行与停止");
        PlayPauseDemoBtn.Content = demoPlaying ? T("Pause", "暫停", "暂停") : T("Play", "播放", "播放");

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
            "BlinkDive never reads your Codex login before you choose. You decide right here.",
            "BlinkDive 絕不會在啟動前偷偷讀取你的 Codex 登入憑證，一切由你在這裡決定。",
            "BlinkDive 绝不会在启动前读取你的 Codex 登录凭证，一切由你在这里决定。");
        ShieldLocal.Text = T("Local DPAPI only", "僅限本機 DPAPI", "仅限本地 DPAPI");
        ShieldNoUpload.Text = T("Never uploaded to BlinkDive", "絕不上傳至 BlinkDive", "绝不上传到 BlinkDive");
        ShieldDirect.Text = T("Direct to OpenAI only", "僅直連 OpenAI", "仅直连 OpenAI");
        CodexPurposeText.Text = CodexPrivacy.CredentialPurposes(lang);
        AllowCodexBtn.Content = T("Allow local Codex read", "允許讀取本機 Codex", "允许读取本地 Codex");
        SkipCodexBtn.Content = T("Skip / keep local", "略過 / 僅用本機", "跳过 / 仅用本地");
        LocalTitle.Text = T("BlinkDive Live (Local Whisper)", "BlinkDive Live（本機離線 Whisper）", "BlinkDive Live（本地离线 Whisper）");
        CodexTitle.Text = T("Codex Voice (ChatGPT transcription)", "Codex 語音（ChatGPT 轉寫）", "Codex 语音（ChatGPT 转写）");
        GeminiTitle.Text = T("Gemini Live (bring your own API key)", "Gemini Live（使用自己的 API 金鑰）", "Gemini Live（使用自己的 API 密钥）");
        GeminiSub.Text = T("Configure your Gemini API key later in Settings.", "之後可隨時在設定頁面填入 Gemini API 金鑰。", "之后可随时在设置页面填写 Gemini API 密钥。");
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
        ReadyLabelStop.Text = T("Stop", "停止", "停止");
        ReadyTryHint.Text = T(
            "Try saying: “Open Notepad and type hello” or “Switch to Dark Mode”",
            "試試說：「開啟記事本並輸入你好」或「切換到深色模式」",
            "试试说：“打开记事本并输入你好”或“切换到深色模式”");

        BackBtn.Content = T("Back", "上一步", "上一步");
    }

    private void StartAmbientAuras()
    {
        var ease = new SineEase { EasingMode = EasingMode.EaseInOut };
        var auraOp = new DoubleAnimation(0.32, 0.72, TimeSpan.FromMilliseconds(1800))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = ease
        };
        StageAura.BeginAnimation(OpacityProperty, auraOp);
        DemoOrbAura.BeginAnimation(OpacityProperty, new DoubleAnimation(0.25, 0.85, TimeSpan.FromMilliseconds(1200))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = ease
        });
        ReadyAura.BeginAnimation(OpacityProperty, new DoubleAnimation(0.35, 0.85, TimeSpan.FromMilliseconds(1400))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = ease
        });
    }

    private void AnimateDemoWaveTick()
    {
        if (stepIndex != 0 || !demoPlaying) return;
        demoTick++;
        Border[] bars = [Dw0, Dw1, Dw2, Dw3, Dw4];
        for (int i = 0; i < bars.Length; i++)
        {
            double wave = Math.Abs(Math.Sin((demoTick * 0.55) + i * 0.95));
            bars[i].Height = demoAct == 1 ? 4 + wave * 11 : (demoAct == 2 ? 4 + wave * 6 : 4);
        }
    }

    private void ActClicked(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string s } && int.TryParse(s, out int act))
        {
            demoAct = Math.Clamp(act, 0, 2);
            PlayDemoAct(demoAct);
        }
    }

    private void ToggleDemoPlayback(object sender, RoutedEventArgs e)
    {
        demoPlaying = !demoPlaying;
        PlayPauseDemoBtn.Content = demoPlaying ? T("Pause", "暫停", "暂停") : T("Play", "播放", "播放");
    }

    private void PlayDemoAct(int act)
    {
        Button[] btns = [ActBtn0, ActBtn1, ActBtn2];
        for (int i = 0; i < btns.Length; i++)
            btns[i].BorderBrush = (Brush)Resources[i == act ? "AccentSky" : "Line"];

        var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
        if (act == 0)
        {
            DemoTranscript.Text = T($"Press {chosenShortcut.Format()}", $"按下 {chosenShortcut.Format()}", $"按下 {chosenShortcut.Format()}");
            DemoDoneBadge.Visibility = Visibility.Collapsed;
            MockToggleTrack.Background = new SolidColorBrush(Color.FromRgb(82, 82, 91));
            if (MockToggleKnob.RenderTransform is TranslateTransform kt) kt.X = 0;
            DemoRing.Opacity = 0;
            DemoCursor.Opacity = 0;
        }
        else if (act == 1)
        {
            DemoTranscript.Text = T("“Turn on Dark Mode”", "「開啟深色模式」", "“开启深色模式”");
            DemoDoneBadge.Visibility = Visibility.Collapsed;
            MockToggleTrack.Background = new SolidColorBrush(Color.FromRgb(82, 82, 91));
            if (MockToggleKnob.RenderTransform is TranslateTransform kt) kt.X = 0;
            DemoRing.Opacity = 0;
            DemoCursor.Opacity = Animate ? 1 : 0;
            if (Animate && DemoCursor.RenderTransform is TranslateTransform ct)
            {
                ct.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(220, 506, TimeSpan.FromMilliseconds(900)) { EasingFunction = ease });
                ct.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(82, 168, TimeSpan.FromMilliseconds(900)) { EasingFunction = ease });
            }
        }
        else
        {
            DemoTranscript.Text = T("Dark Mode enabled · Esc × 2 stops", "已開啟深色模式 · 連按 Esc 停止", "已开启深色模式 · 连按 Esc 停止");
            DemoDoneBadge.Visibility = Visibility.Visible;
            MockToggleTrack.Background = new SolidColorBrush(Color.FromRgb(62, 207, 142));
            if (MockToggleKnob.RenderTransform is TranslateTransform kt)
            {
                if (Animate) kt.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(0, 18, TimeSpan.FromMilliseconds(260)) { EasingFunction = ease });
                else kt.X = 18;
            }
            if (Animate && DemoRing.RenderTransform is ScaleTransform rs)
            {
                DemoRing.BeginAnimation(OpacityProperty, new DoubleAnimation(0.0, 0.95, TimeSpan.FromMilliseconds(320)) { EasingFunction = ease });
                rs.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.55, 1.0, TimeSpan.FromMilliseconds(420)) { EasingFunction = ease });
                rs.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(0.55, 1.0, TimeSpan.FromMilliseconds(420)) { EasingFunction = ease });
            }
            else
            {
                DemoRing.Opacity = 0.95;
            }
        }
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
        if (stepIndex > 0)
        {
            isRecordingShortcut = false;
            stepIndex--;
            UpdateStepVisuals(animate: true);
        }
    }

    private void NextClicked(object sender, RoutedEventArgs e)
    {
        isRecordingShortcut = false;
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
            dots[i].Width = active ? 28 : 10;
            dots[i].Background = (Brush)Resources[active ? "AccentSky" : (i < stepIndex ? "Accent" : "Line")];
        }

        BackBtn.Visibility = stepIndex > 0 ? Visibility.Visible : Visibility.Collapsed;
        NextBtn.Content = stepIndex == TotalSteps - 1
            ? T("Start using BlinkDive", "開始使用 BlinkDive", "开始使用 BlinkDive")
            : T("Continue", "繼續", "继续");

        if (stepIndex == 1 && MicPermissionGuide.Visibility == Visibility.Visible) StartPermissionDemoAnimation();
        else StopPermissionDemoAnimation();

        if (stepIndex == 4) RefreshShortcutPreview();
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
        if (state != lastMicState) guideOverride = null;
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
                    MicStatus.Text = fromPoll ? T("Permission granted — ready", "已取得權限，可以測試", "已获得权限，可以测试") : T("Ready to test", "準備測試", "准备测试");
                    MicHint.Text = T("Say a quick phrase to watch the live waveform react.", "說一句話看看下方即時波形跳動。", "说一句话看看下方实时波形跳动。");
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
        if (micTester != null) { StopMicTest(); return; }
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
            if (micTester == tester) UpdateWaveform(level);
        }));
        micTester = tester;
        TestMicBtn.Content = T("Stop test", "停止測試", "停止测试");
        MicStatus.Text = T("Listening live…", "正在即時偵測…", "正在实时检测…");
        MicHint.Text = T("Speak normally — watch the green bars react.", "請正常說話，觀察波形跳動。", "请正常说话，观察波形跳动。");
        bool failed = false;
        try
        {
            await tester.RecordUtteranceAsync(cts.Token);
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
        if (tester != null && !failed && lastMicState == MicPermissionState.Allowed)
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
            ChatGPTAccount.GrantCodexVoiceConsent();
        }
        selectedVoiceEngine = 2;
        if (!previewOnly) SavePref("LiveVoice", 2);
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
        selectedVoiceEngine = engine;
        if (!previewOnly) SavePref("LiveVoice", selectedVoiceEngine);
    }

    private void RefreshEngineCards()
    {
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
        bool consented = ChatGPTAccount.HasCodexCredentialConsent();
        BadgeCodexText.Text = consented ? T("Allowed", "已允許", "已允许") : (hasFile ? T("Detected", "已偵測", "已检测") : "ChatGPT");
        BadgeCodexText.Foreground = (Brush)Resources[consented ? "Accent" : "Secondary"];
        CodexSub.Text = consented
            ? T("Opted in — uses ChatGPT Voice directly (never uploaded to BlinkDive).", "已同意授權，直連 ChatGPT 語音轉寫（絕不上傳至 BlinkDive）。", "已同意授权，直连 ChatGPT 语音转写（绝不上传到 BlinkDive）。")
            : T("Only reads ~/.codex/auth.json if you click Allow above.", "唯有點擊上方「允許」後才會讀取 ~/.codex/auth.json。", "仅在点击上方“允许”后才会读取 ~/.codex/auth.json。");
    }

    private void RefreshShortcutPreview()
    {
        SetupShortcutPreview.Text = chosenShortcut.Format();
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
        if (!previewOnly) MarkSeen();
        try { DialogResult = false; }
        catch (InvalidOperationException) { }
        Close();
    }

    private void Finish(object sender, RoutedEventArgs e)
    {
        StopMicTest();
        if (!previewOnly)
        {
            MarkSeen();
            SavePref("AppLanguage", lang);
            SavePref("ContinuousVoice", ContinuousToggle.IsChecked == true ? 1 : 0);
            SavePref("LiveVoice", selectedVoiceEngine);
            SavePrefString("ShortcutBinding", chosenShortcut.Serialize());
            SavePrefString("ShortcutBindingSource", chosenShortcut.Source);
        }
        try { DialogResult = true; }
        catch (InvalidOperationException) { }
        Close();
    }

    private void OnWindowClosed(object? sender, EventArgs e)
    {
        micPollTimer.Stop();
        demoTimer.Stop();
        waveIdleTimer.Stop();
        StopPermissionDemoAnimation();
        StopMicTest();
    }
}
