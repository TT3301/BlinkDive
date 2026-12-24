using Microsoft.Win32;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace BlinkDive;

public sealed record ProviderListItem(
    string Id,
    string Name,
    string Subtitle,
    string Initials,
    string StatusBadge,
    Visibility ConnectedDotVisibility);

public sealed record DiagnosticItem(
    string Title,
    string Detail,
    string StatusText,
    string IconGlyph,
    Brush DotBrush,
    string ActionLabel,
    string ActionId,
    Visibility ActionVisibility);

public partial class Preferences : Window
{
    private const string RegistryKeyPath = @"HKEY_CURRENT_USER\Software\BlinkDive";
    private WindowState? beforeFullScreen;
    private bool shuttingDown;
    private bool applyingTheme;
    private string selectedCategory = "Popular";
    private string? activeProviderId;
    private int selectedIconColor;
    private Color diyBrushColor = Colors.White;
    private double diyBrushWidth = 4.0;
    private System.Windows.Shapes.Polyline? activeDiyStroke;
    private readonly List<System.Windows.Shapes.Polyline> diyStrokes = [];
    internal ProviderInfo? SelectedProvider { get; private set; }
    internal bool SuppressKeyPersistence { get; private set; }
    internal int SelectedIconColor => selectedIconColor;
    internal int SelectedBarTopper => Math.Clamp(BarTopper.SelectedIndex, 0, 4);
    internal int SelectedAppLanguage => Math.Clamp(AppLanguage.SelectedIndex, 0, 3);

    internal event Action<ProviderInfo>? ProviderSelected;
    internal event Action? SponsorClicked;
    internal event Action? DiagnosticsRequested;
    internal event Action<string>? DiagnosticActionClicked;
    internal event Action<string>? InstaBoxModelUseRequested;
    internal event Action? CustomizationChanged;
    internal event Func<ShortcutBinding, (bool Ok, string Message)>? ShortcutChangeRequested;
    internal event Action<bool>? RecordingShortcutChanged;
    internal event Action? CheckUpdatesRequested;
    internal event Action? ResetMemoryRequested;
    internal event Action<bool>? LaunchAtLoginChanged;
    internal event Action? QuitRequested;
    internal event Action? SetupGuideCompleted;
    internal event Action? ResetAllDataRequested;
    internal event Action? CodexConsentChanged;

    private bool isRecordingShortcut;
    private ShortcutBinding currentShortcut = ShortcutBinding.BlinkDiveDefault;

    internal void UpdateShortcutDisplay(ShortcutBinding binding, string? status = null)
    {
        currentShortcut = binding;
        BarShortcutValue.Text = binding.Format();
        Sections.ApplyTemplate();
        if (Sections.Template?.FindName("SidebarShortcutText", Sections) is TextBlock sidebar)
            sidebar.Text = $"{binding.Format(spaced: false)} · Ctrl+D";
        if (status != null)
        {
            ShortcutStatusText.Text = status;
            ShortcutStatusText.Visibility = status.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    internal void SetUpdateStatus(string text, bool busy = false)
    {
        UpdateStatusText.Text = text;
        CheckUpdatesBtn.IsEnabled = !busy;
    }

    private void SetShortcutRecording(bool recording)
    {
        isRecordingShortcut = recording;
        RecordingShortcutChanged?.Invoke(recording);
        RecordShortcutBtn.Content = recording
            ? T("Press keys…", "請按快捷鍵…", "请按快捷键…")
            : T("Record", "錄製", "录制");
        if (recording)
        {
            ShortcutStatusText.Text = T(
                "Press a modifier (Ctrl/Alt/Shift/Win) + key. Press Esc to cancel.",
                "請按下修飾鍵（Ctrl/Alt/Shift/Win）搭配按鍵，按 Esc 取消。",
                "请按下修饰键（Ctrl/Alt/Shift/Win）搭配按键，按 Esc 取消。");
            ShortcutStatusText.Visibility = Visibility.Visible;
        }
    }

    internal void RefreshCodexPrivacyUi()
    {
        int lang = SelectedAppLanguage;
        bool consented = ChatGPTAccount.HasCodexCredentialConsent();
        bool voiceConsented = ChatGPTAccount.HasCodexVoiceConsent();
        bool hasFile = CodexPrivacy.AuthFileExists();
        CodexVoiceConsent.IsChecked = voiceConsented;
        if (consented)
        {
            CodexPrivacyStatus.Text = AppUiLocale.T(
                lang,
                "Allowed · Local ~/.codex/auth.json read enabled. Tokens stay in Windows DPAPI and are never uploaded to BlinkDive.",
                "已授權 · 可讀取本機 ~/.codex/auth.json。憑證只會保存在 Windows DPAPI，絕不會上傳至 BlinkDive。",
                "已授权 · 可读取本地 ~/.codex/auth.json。凭证仅保存在 Windows DPAPI，绝不会上传到 BlinkDive。");
            CodexAllowBtn.Visibility = Visibility.Collapsed;
            CodexRevokeBtn.Visibility = Visibility.Visible;
        }
        else
        {
            CodexPrivacyStatus.Text = hasFile
                ? AppUiLocale.T(
                    lang,
                    "Off (local Codex login detected, not read). Never uploaded to BlinkDive. Used only for ChatGPT login & Codex Voice if allowed.",
                    "未授權（偵測到本機 Codex 登入檔，尚未讀取）。絕不上傳至 BlinkDive；僅在允許後用於 ChatGPT 登入與 Codex 語音。",
                    "未授权（检测到本地 Codex 登录文件，尚未读取）。绝不上传到 BlinkDive；仅在允许后用于 ChatGPT 登录与 Codex 语音。")
                : AppUiLocale.T(
                    lang,
                    "Off · Never uploaded to BlinkDive. Allow only if you sign in via Codex CLI (~/.codex/auth.json).",
                    "未授權 · 絕不上傳至 BlinkDive。若使用 Codex CLI 登入（~/.codex/auth.json），可在此允許讀取。",
                    "未授权 · 绝不上传到 BlinkDive。若使用 Codex CLI 登录（~/.codex/auth.json），可在此允许读取。");
            CodexAllowBtn.Visibility = Visibility.Visible;
            CodexRevokeBtn.Visibility = Visibility.Collapsed;
        }
    }

    internal void ReloadAfterSetupGuide()
    {
        AppLanguage.SelectedIndex = Math.Clamp(Read("AppLanguage", 1), 0, 3);
        ContinuousVoice.IsChecked = Read("ContinuousVoice", 1) == 1;
        LiveVoice.SelectedIndex = Math.Clamp(Read("LiveVoice", 0), 0, 2);
        ActionSpeed.SelectedIndex = FrontWindow.ResolveActionSpeed();
        KeepFocusMode.SelectedIndex = Math.Clamp(Read("KeepFocusMode", 0), 0, 2);
        ScreenEdgeGlow.IsChecked = Read("ScreenEdgeGlow", 1) != 0;
        HideUserCursor.IsChecked = Read("HideUserCursorWhileControlling", 1) != 0;
        PauseControlKey.SelectedIndex = Math.Clamp(Read("PauseControlKey", 0), 0, 4);
        ObserveWhilePaused.IsChecked = Read("ObserveScreenWhilePaused", 1) != 0;
        CustomInstructions.Text = ReadString("CustomInstructions");
        ChristmasSnow.IsChecked = Read("ChristmasSnow", 0) == 1;
        Snow.IsEnabledSnow = ChristmasSnow.IsChecked == true;
        AutoCheckUpdates.IsChecked = Read("CheckUpdatesOnLaunch", 1) != 0;
        LaunchAtLogin.IsChecked = Read("LaunchAtLogin", 0) == 1;
        ApplyAppLanguage();
        RefreshCodexPrivacyUi();
        ShowLiveChoice(requestConsent: false);
    }

    internal void LoadSavedGeminiKey(string key)
    {
        SuppressKeyPersistence = true;
        try { GeminiKey.Password = key; }
        finally { SuppressKeyPersistence = false; }
    }

    internal void LoadSavedInstaBoxKey(string key)
    {
        SuppressKeyPersistence = true;
        try { InstaBoxKey.Password = key; }
        finally { SuppressKeyPersistence = false; }
    }

    internal void ClearInstaBoxKeyFromMemory()
    {
        SuppressKeyPersistence = true;
        try { InstaBoxKey.Clear(); }
        finally { SuppressKeyPersistence = false; }
    }

    internal void LoadSavedInstaBoxServerToken(string token)
    {
        SuppressKeyPersistence = true;
        try { InstaBoxServerToken.Password = token; }
        finally { SuppressKeyPersistence = false; }
    }

    internal void ClearInstaBoxServerTokenFromMemory()
    {
        SuppressKeyPersistence = true;
        try { InstaBoxServerToken.Clear(); }
        finally { SuppressKeyPersistence = false; }
    }

    private void ClearGeminiKeyFromMemory()
    {
        SuppressKeyPersistence = true;
        try { GeminiKey.Clear(); }
        finally { SuppressKeyPersistence = false; }
    }

    private readonly bool preview;
    private double directoryOffset;

    public Preferences() : this(preview: false) { }

    internal Preferences(bool preview)
    {
        this.preview = preview;
        InitializeComponent();
        var work = SystemParameters.WorkArea;
        MinWidth = Math.Min(MinWidth, work.Width);
        MinHeight = Math.Min(MinHeight, work.Height);
        Width = Math.Min(Width, work.Width);
        Height = Math.Min(Height, work.Height);
        Theme.SelectedIndex = Math.Clamp(Read("Theme", 0), 0, 2);
        AppLanguage.SelectedIndex = Math.Clamp(Read("AppLanguage", 1), 0, 3);
        selectedIconColor = Math.Clamp(Read("IconColor", 0), 0, IconColorPalette.Swatches.Length - 1);
        BarTopper.SelectedIndex = Math.Clamp(Read("BarTopper", 0), 0, 4);
        ChristmasSnow.IsChecked = Read("ChristmasSnow", 0) == 1;
        Snow.IsEnabledSnow = ChristmasSnow.IsChecked == true;
        TrayIcon.SelectedIndex = Math.Clamp(Read("TrayIcon", 0), 0, 1);
        SetupIconColorSwatches();
        SetupDiyStudio();
        Motion.IsChecked = Read("Motion", 1) == 1;
        Speak.IsChecked = Read("Speak", 0) == 1;
        ConfirmBeforeRunning.IsChecked = Read("RunDirectCommands", 1) != 1;
        GuideMode.IsChecked = Read("GuideMode", 0) == 1;
        ExperienceLearning.IsChecked = Read("ExperienceLearning", 1) == 1;
        ActionSpeed.SelectedIndex = FrontWindow.ResolveActionSpeed();
        KeepFocusMode.SelectedIndex = Math.Clamp(Read("KeepFocusMode", 0), 0, 2);
        ScreenEdgeGlow.IsChecked = Read("ScreenEdgeGlow", 1) != 0;
        HideUserCursor.IsChecked = Read("HideUserCursorWhileControlling", 1) != 0;
        PauseControlKey.SelectedIndex = Math.Clamp(Read("PauseControlKey", 0), 0, 4);
        ObserveWhilePaused.IsChecked = Read("ObserveScreenWhilePaused", 1) != 0;
        CustomInstructions.Text = ReadString("CustomInstructions");
        LaunchAtLogin.IsChecked = Read("LaunchAtLogin", 0) == 1;
        AutoCheckUpdates.IsChecked = Read("CheckUpdatesOnLaunch", 1) != 0;
        UpdateVersionText.Text = $"BlinkDive v{UpdateChecker.CurrentVersion()}";
        ContinuousVoice.IsChecked = Read("ContinuousVoice", 1) == 1;
        SingleButton.IsChecked = Read("SingleButton", 0) == 1;
        VisionUrl.Text = ReadString("VisionUrl");
        VisionModel.Text = ReadString("VisionModel");
        AsrUrl.Text = ReadString("AsrUrl");
        InstaBoxSandbox.Text = ReadString("InstaBoxSandbox");
        string savedPort = ReadString("InstaBoxPort");
        InstaBoxPort.Text = string.IsNullOrWhiteSpace(savedPort) ? "8000" : savedPort;
        LiveVoice.SelectedIndex = Math.Clamp(Read("LiveVoice", 0), 0, 2);
        SpeechLanguage.SelectedIndex = Math.Clamp(Read("SpeechLanguage", 0), 0, 2);
        WhisperModelTier.SelectedIndex = Math.Clamp(Read("WhisperModelTier", 0), 0, LocalWhisperAsr.Models.Length - 1);
        InstaBoxModelPreset.SelectedIndex = 0;
        InstaBoxDeployTier.SelectedIndex = 0;
        if (InstaBoxAddModelBox.Items.Count > 2) InstaBoxAddModelBox.SelectedIndex = 2;
        SeedInstaBoxGpuChoices();
        ApplyAppLanguage();
        RefreshWhisperStatus();
        RefreshCodexPrivacyUi();
        ShowLiveChoice(requestConsent: false);
        UpdateDirectHint();

        ConfirmBeforeRunning.Click += (_, _) =>
        {
            Save("RunDirectCommands", ConfirmBeforeRunning.IsChecked == false ? 1 : 0);
            UpdateDirectHint();
        };
        GuideMode.Click += (_, _) => Save("GuideMode", GuideMode.IsChecked == true ? 1 : 0);
        ExperienceLearning.Click += (_, _) =>
        {
            bool on = ExperienceLearning.IsChecked == true;
            Save("ExperienceLearning", on ? 1 : 0);
            if (!preview) DesktopExperience.Shared.Enabled = on;
        };
        ActionSpeed.SelectionChanged += (_, _) =>
        {
            int idx = Math.Clamp(ActionSpeed.SelectedIndex, 0, 2);
            Save("ActionSpeed", idx);
            Save("SlowPointer", idx == 1 ? 1 : 0); // Keep legacy key synced
        };
        KeepFocusMode.SelectionChanged += (_, _) => Save("KeepFocusMode", Math.Clamp(KeepFocusMode.SelectedIndex, 0, 2));
        ScreenEdgeGlow.Click += (_, _) => Save("ScreenEdgeGlow", ScreenEdgeGlow.IsChecked == true ? 1 : 0);
        HideUserCursor.Click += (_, _) => Save("HideUserCursorWhileControlling", HideUserCursor.IsChecked == true ? 1 : 0);
        PauseControlKey.SelectionChanged += (_, _) => Save("PauseControlKey", Math.Clamp(PauseControlKey.SelectedIndex, 0, 4));
        ObserveWhilePaused.Click += (_, _) => Save("ObserveScreenWhilePaused", ObserveWhilePaused.IsChecked == true ? 1 : 0);
        CustomInstructions.TextChanged += (_, _) => SaveString("CustomInstructions", CustomInstructions.Text);
        ResetMemoryBtn.Click += (_, _) =>
        {
            ResetMemoryRequested?.Invoke();
            ResetMemoryStatus.Text = T("Local conversation memory cleared.", "已清除本機對話記憶。", "已清除本地对话记忆。");
        };
        LaunchAtLogin.Click += (_, _) =>
        {
            bool on = LaunchAtLogin.IsChecked == true;
            Save("LaunchAtLogin", on ? 1 : 0);
            LaunchAtLoginChanged?.Invoke(on);
        };
        AutoCheckUpdates.Click += (_, _) => Save("CheckUpdatesOnLaunch", AutoCheckUpdates.IsChecked == true ? 1 : 0);
        CheckUpdatesBtn.Click += (_, _) => CheckUpdatesRequested?.Invoke();
        QuitAppBtn.Click += (_, _) => QuitRequested?.Invoke();
        RecordShortcutBtn.Click += (_, _) => SetShortcutRecording(!isRecordingShortcut);
        SkydivePresetBtn.Click += (_, _) => ApplyShortcutPreset(ShortcutBinding.SkydiveDefault);
        BlinkDivePresetBtn.Click += (_, _) => ApplyShortcutPreset(ShortcutBinding.BlinkDiveDefault);
        ImportChatGPTShortcutBtn.Click += (_, _) =>
        {
            Save("AllowChatGPTShortcutImport", 1);
            var imported = ShortcutConfig.TryImportFromChatGPT(SelectedAppLanguage);
            if (imported.Found && imported.Binding != null)
                ApplyShortcutPreset(imported.Binding, imported.Message);
            else
                UpdateShortcutDisplay(currentShortcut, imported.Message);
        };
        CodexConsentAllowBtn.Click += (_, _) =>
        {
            ChatGPTAccount.GrantCodexCredentialConsent();
            RefreshCodexPrivacyUi();
            ShowLiveChoice(requestConsent: false);
            CodexConsentChanged?.Invoke();
        };
        CodexConsentDeclineBtn.Click += (_, _) =>
        {
            ChatGPTAccount.DeclineCodexCredentials();
            ChatGPTAccount.RevokeCodexVoiceConsent();
            RefreshCodexPrivacyUi();
            LiveVoice.SelectedIndex = 0; // Fall back gently to local offline voice
            ShowLiveChoice(requestConsent: false);
        };
        CodexVoiceConsent.Click += (_, _) =>
        {
            if (CodexVoiceConsent.IsChecked == true) ChatGPTAccount.GrantCodexVoiceConsent();
            else ChatGPTAccount.RevokeCodexVoiceConsent();
            RefreshCodexPrivacyUi();
            ShowLiveChoice(requestConsent: false);
            DiagnosticsRequested?.Invoke();
        };
        CodexAllowBtn.Click += (_, _) =>
        {
            ChatGPTAccount.GrantCodexCredentialConsent();
            RefreshCodexPrivacyUi();
            ShowLiveChoice(requestConsent: false);
            CodexConsentChanged?.Invoke();
        };
        CodexRevokeBtn.Click += (_, _) =>
        {
            ChatGPTAccount.RevokeCodexCredentialConsent();
            ChatGPTAccount.RevokeCodexVoiceConsent();
            RefreshCodexPrivacyUi();
            ShowLiveChoice(requestConsent: false);
            CodexConsentChanged?.Invoke();
        };
        Deactivated += (_, _) => { if (isRecordingShortcut) SetShortcutRecording(false); };
        ContinuousVoice.Click += (_, _) => Save("ContinuousVoice", ContinuousVoice.IsChecked == true ? 1 : 0);
        SingleButton.Click += (_, _) => Save("SingleButton", SingleButton.IsChecked == true ? 1 : 0);
        VisionUrl.TextChanged += (_, _) => SaveString("VisionUrl", VisionUrl.Text.Trim());
        VisionModel.TextChanged += (_, _) => SaveString("VisionModel", VisionModel.Text.Trim());
        AsrUrl.TextChanged += (_, _) => SaveString("AsrUrl", AsrUrl.Text.Trim());
        InstaBoxSandbox.TextChanged += (_, _) => SaveString("InstaBoxSandbox", InstaBoxSandbox.Text.Trim());
        InstaBoxPort.TextChanged += (_, _) => SaveString("InstaBoxPort", InstaBoxPort.Text.Trim());
        Theme.SelectionChanged += (_, _) =>
        {
            Save("Theme", Theme.SelectedIndex);
            // Defer theme brush swap until after ComboBox popup closes to eliminate any UI stall.
            Dispatcher.BeginInvoke(ApplyTheme, System.Windows.Threading.DispatcherPriority.Background);
        };
        AppLanguage.SelectionChanged += (_, _) =>
        {
            Save("AppLanguage", AppLanguage.SelectedIndex);
            ApplyAppLanguage();
            RefreshCodexPrivacyUi();
            ShowLiveChoice(requestConsent: false);
            if (WhisperModelTier.IsEnabled) RefreshWhisperStatus();
            RefreshProviderList();
            CustomizationChanged?.Invoke();
        };
        BarTopper.SelectionChanged += (_, _) =>
        {
            Save("BarTopper", BarTopper.SelectedIndex);
            RefreshTopperMiniPreview();
            if (BarTopper.SelectedIndex == 4) SetDrawingPadVisible(true);
            CustomizationChanged?.Invoke();
        };
        ToggleSeasonalExtras.Click += (_, _) =>
        {
            bool show = SeasonalExtrasPanel.Visibility != Visibility.Visible;
            SeasonalExtrasPanel.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            int lang = SelectedAppLanguage;
            ToggleSeasonalExtras.Content = show
                ? AppUiLocale.T(lang, "Hide", "收起", "收起")
                : AppUiLocale.T(lang, "Show", "展開", "展开");
        };
        ChristmasSnow.Click += (_, _) =>
        {
            bool on = ChristmasSnow.IsChecked == true;
            Save("ChristmasSnow", on ? 1 : 0);
            Snow.IsEnabledSnow = on;
        };
        TrayIcon.SelectionChanged += (_, _) => Save("TrayIcon", TrayIcon.SelectedIndex);
        Motion.Click += (_, _) => Save("Motion", Motion.IsChecked == true ? 1 : 0);
        Speak.Click += (_, _) => Save("Speak", Speak.IsChecked == true ? 1 : 0);
        LiveVoice.SelectionChanged += (_, _) =>
        {
            Save("LiveVoice", LiveVoice.SelectedIndex);
            if (LiveVoice.SelectedIndex != 1) ClearGeminiKeyFromMemory();
            ShowLiveChoice(requestConsent: false);
        };
        SpeechLanguage.SelectionChanged += (_, _) => Save("SpeechLanguage", SpeechLanguage.SelectedIndex);
        WhisperModelTier.SelectionChanged += (_, _) =>
        {
            Save("WhisperModelTier", WhisperModelTier.SelectedIndex);
            RefreshWhisperStatus();
        };

        // Provider Directory search & category tabs (placeholder hides IMMEDIATELY on focus OR text)
        ProviderSearch.GotFocus += (_, _) => UpdateSearchPlaceholder();
        ProviderSearch.LostFocus += (_, _) => UpdateSearchPlaceholder();
        ProviderSearch.TextChanged += (_, _) =>
        {
            UpdateSearchPlaceholder();
            RefreshProviderList(resetScroll: true);
        };
        ClearProviderSearch.Click += (_, _) =>
        {
            ProviderSearch.Clear();
            ProviderSearch.Focus();
            UpdateSearchPlaceholder();
        };
        foreach (var chip in new[] { CatPopular, CatAll, CatChina, CatLocal, CatAgg, CatCloud })
        {
            chip.Checked += (_, _) =>
            {
                selectedCategory = chip.Tag as string ?? "Popular";
                RefreshProviderList(resetScroll: true);
            };
        }
        BackToProviders.Click += (_, _) => ShowProviderDirectory();
        ToggleVisionServer.Click += (_, _) =>
        {
            bool expand = VisionServerDetails.Visibility != Visibility.Visible;
            VisionServerDetails.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
            UpdateVisionButton();
        };
        RunDiagnosticsButton.Click += (_, _) => DiagnosticsRequested?.Invoke();
        Sections.SelectionChanged += (_, e) =>
        {
            if (e.Source == Sections && Sections.SelectedIndex == 4)
                DiagnosticsRequested?.Invoke();
        };
        ToggleInstaBox.Click += (_, _) =>
        {
            bool expand = InstaBoxPanel.Visibility != Visibility.Visible;
            InstaBoxPanel.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
            UpdateInstaBoxButton();
        };
        Done.Click += (_, _) => ShowFeedback("");
        Closing += (_, e) =>
        {
            ProviderApiKey.Clear();
            if (shuttingDown) return;
            e.Cancel = true;
            ExitFullScreen();
            Hide();
        };
        SourceInitialized += (_, _) => ApplyTheme();
        SystemEvents.UserPreferenceChanged += PreferenceChanged;
        ApplyTheme();
        RefreshProviderList();
    }

    private void OpenSponsor(object sender, RoutedEventArgs e) => SponsorClicked?.Invoke();

    private void SetupIconColorSwatches()
    {
        IconColorSwatches.Children.Clear();
        var brand = IconColorPalette.Swatches[Math.Clamp(selectedIconColor, 0, IconColorPalette.Swatches.Length - 1)];
        Resources["BrandColor"] = IconColorPalette.GetBrush(selectedIconColor);
        Resources["BrandInk"] = brand.UsesDarkGlyph ? Brushes.Black : Brushes.White;
        for (int i = 0; i < IconColorPalette.Swatches.Length; i++)
        {
            int idx = i;
            var sw = IconColorPalette.Swatches[i];
            bool selected = idx == selectedIconColor;
            var btn = new Button
            {
                Width = 28,
                Height = 28,
                MinWidth = 28,
                MinHeight = 28,
                Padding = new Thickness(0),
                Margin = new Thickness(4, 0, 0, 0),
                ToolTip = sw.Name,
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Cursor = Cursors.Hand,
                Content = new Border
                {
                    Width = 26,
                    Height = 26,
                    CornerRadius = new CornerRadius(13),
                    Background = new SolidColorBrush(sw.Color),
                    BorderBrush = selected ? new SolidColorBrush(Color.FromRgb(10, 132, 255)) : new SolidColorBrush(Color.FromArgb(120, 140, 140, 150)),
                    BorderThickness = new Thickness(selected ? 2.2 : 1),
                    Child = selected
                        ? new TextBlock
                        {
                            Text = "✓",
                            FontSize = 10,
                            FontWeight = FontWeights.Bold,
                            Foreground = sw.UsesDarkGlyph ? Brushes.Black : Brushes.White,
                            HorizontalAlignment = HorizontalAlignment.Center,
                            VerticalAlignment = VerticalAlignment.Center
                        }
                        : null
                }
            };
            btn.Click += (_, _) =>
            {
                selectedIconColor = idx;
                Save("IconColor", idx);
                SetupIconColorSwatches();
                CustomizationChanged?.Invoke();
            };
            IconColorSwatches.Children.Add(btn);
        }
    }

    private void SetupDiyStudio()
    {
        RefreshTopperMiniPreview();
        DiySavedPreview.Source = BarTopperFactory.LoadCustomStickerBitmap();
        ToggleDiyPad.Click += (_, _) => SetDrawingPadVisible(DiyPadPanel.Visibility != Visibility.Visible);

        Color[] brushColors =
        [
            Colors.White,
            Color.FromRgb(239, 68, 68),
            Color.FromRgb(34, 197, 94),
            Color.FromRgb(250, 204, 21),
            Color.FromRgb(56, 189, 248),
            Colors.Black
        ];
        void RebuildPalette()
        {
            DiyBrushPalette.Children.Clear();
            foreach (var col in brushColors)
            {
                var c = col;
                bool active = diyBrushColor == c;
                var b = new Button
                {
                    Width = 22,
                    Height = 22,
                    MinWidth = 22,
                    MinHeight = 22,
                    Padding = new Thickness(0),
                    Margin = new Thickness(0, 0, 5, 0),
                    Background = Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Cursor = Cursors.Hand,
                    Content = new Border
                    {
                        Width = 17,
                        Height = 17,
                        CornerRadius = new CornerRadius(9),
                        Background = new SolidColorBrush(c),
                        BorderBrush = active ? new SolidColorBrush(Color.FromRgb(62, 207, 142)) : new SolidColorBrush(Color.FromArgb(130, 150, 150, 160)),
                        BorderThickness = new Thickness(active ? 2 : 1)
                    }
                };
                b.Click += (_, _) => { diyBrushColor = c; RebuildPalette(); };
                DiyBrushPalette.Children.Add(b);
            }
            foreach (double sz in new[] { 2.5, 4.5, 7.5 })
            {
                double s = sz;
                bool active = Math.Abs(diyBrushWidth - s) < 0.1;
                var b = new Button
                {
                    Width = 22,
                    Height = 22,
                    MinWidth = 22,
                    MinHeight = 22,
                    Padding = new Thickness(0),
                    Margin = new Thickness(3, 0, 0, 0),
                    Background = Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Cursor = Cursors.Hand,
                    Content = new System.Windows.Shapes.Ellipse
                    {
                        Width = s + 3.5,
                        Height = s + 3.5,
                        Fill = active ? new SolidColorBrush(Color.FromRgb(62, 207, 142)) : new SolidColorBrush(Color.FromRgb(140, 140, 150))
                    }
                };
                b.Click += (_, _) => { diyBrushWidth = s; RebuildPalette(); };
                DiyBrushPalette.Children.Add(b);
            }
        }
        RebuildPalette();

        DiyCanvas.MouseLeftButtonDown += (_, e) =>
        {
            DiyCanvas.CaptureMouse();
            var pt = e.GetPosition(DiyCanvas);
            activeDiyStroke = new System.Windows.Shapes.Polyline
            {
                Stroke = new SolidColorBrush(diyBrushColor),
                StrokeThickness = diyBrushWidth,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                StrokeLineJoin = PenLineJoin.Round
            };
            activeDiyStroke.Points.Add(pt);
            activeDiyStroke.Points.Add(new Point(pt.X + 0.2, pt.Y + 0.2));
            DiyCanvas.Children.Add(activeDiyStroke);
            diyStrokes.Add(activeDiyStroke);
        };
        DiyCanvas.MouseMove += (_, e) =>
        {
            if (activeDiyStroke == null || e.LeftButton != MouseButtonState.Pressed) return;
            var pt = e.GetPosition(DiyCanvas);
            if (pt.X >= 0 && pt.X <= DiyCanvas.Width && pt.Y >= 0 && pt.Y <= DiyCanvas.Height)
                activeDiyStroke.Points.Add(pt);
        };
        DiyCanvas.MouseLeftButtonUp += (_, _) =>
        {
            activeDiyStroke = null;
            DiyCanvas.ReleaseMouseCapture();
        };

        DiyUndo.Click += (_, _) =>
        {
            if (diyStrokes.Count == 0) return;
            var last = diyStrokes[^1];
            diyStrokes.RemoveAt(diyStrokes.Count - 1);
            DiyCanvas.Children.Remove(last);
        };
        DiyClear.Click += (_, _) =>
        {
            diyStrokes.Clear();
            DiyCanvas.Children.Clear();
        };
        DiyImport.Click += (_, _) =>
        {
            var dlg = new OpenFileDialog
            {
                Filter = "Images (*.png;*.jpg;*.jpeg;*.bmp;*.gif)|*.png;*.jpg;*.jpeg;*.bmp;*.gif",
                Title = "Select sticker image"
            };
            if (dlg.ShowDialog() == true)
            {
                try
                {
                    BarTopperFactory.ImportImageAsSticker(dlg.FileName, BarTopperFactory.CustomStickerPath);
                    DiySavedPreview.Source = BarTopperFactory.LoadCustomStickerBitmap();
                    BarTopper.SelectedIndex = 4;
                    DiyStatus.Text = AppUiLocale.T(SelectedAppLanguage, "Imported image applied above your bar!", "已匯入圖片並掛在輸入框上方！", "已导入图片并挂在输入框上方！");
                    CustomizationChanged?.Invoke();
                }
                catch (Exception err)
                {
                    DiyStatus.Text = err.Message;
                }
            }
        };
        DiySave.Click += (_, _) =>
        {
            if (diyStrokes.Count == 0) return;
            try
            {
                BarTopperFactory.SaveCanvasToPng(DiyCanvas, BarTopperFactory.CustomStickerPath);
                DiySavedPreview.Source = BarTopperFactory.LoadCustomStickerBitmap();
                BarTopper.SelectedIndex = 4;
                RefreshTopperMiniPreview();
                DiyStatus.Text = AppUiLocale.T(SelectedAppLanguage, "Saved! Perched above your command bar.", "已儲存並掛在輸入框上方！", "已保存并挂在输入框上方！");
                CustomizationChanged?.Invoke();
            }
            catch (Exception err)
            {
                DiyStatus.Text = err.Message;
            }
        };
    }

    private void RefreshTopperMiniPreview()
    {
        TopperMiniPreview.Content = BarTopperFactory.Build(SelectedBarTopper, scale: 0.68);
    }

    internal string T(string en, string traditional, string simplified) =>
        AppUiLocale.T(SelectedAppLanguage, en, traditional, simplified);

    private void ApplyShortcutPreset(ShortcutBinding binding, string? successOverride = null)
    {
        if (ShortcutChangeRequested != null)
        {
            var (ok, msg) = ShortcutChangeRequested.Invoke(binding);
            UpdateShortcutDisplay(ok ? binding : currentShortcut, ok && successOverride != null ? successOverride : msg);
        }
        else
        {
            SaveString("ShortcutBinding", binding.Serialize());
            SaveString("ShortcutBindingSource", binding.Source);
            UpdateShortcutDisplay(binding, successOverride ?? T($"Shortcut set to {binding.Format()}.", $"已設定快捷鍵為 {binding.Format()}。", $"已设置快捷键为 {binding.Format()}。"));
        }
    }

    private void ApplyAppLanguage()
    {
        int lang = SelectedAppLanguage;
        if (Sections.Items.Count >= 5)
        {
            ((TabItem)Sections.Items[0]).Header = AppUiLocale.T(lang, "General", "一般", "通用");
            ((TabItem)Sections.Items[1]).Header = AppUiLocale.T(lang, "Voice", "語音與控制", "语音与控制");
            ((TabItem)Sections.Items[2]).Header = AppUiLocale.T(lang, "Models", "AI 模型", "AI 模型");
            ((TabItem)Sections.Items[3]).Header = AppUiLocale.T(lang, "Connections", "連線與整合", "连接与集成");
            ((TabItem)Sections.Items[4]).Header = AppUiLocale.T(lang, "Status", "系統狀態", "系统状态");
        }
        GeneralTitle.Text = AppUiLocale.T(lang, "General", "一般", "通用");
        GeneralSubtitle.Text = AppUiLocale.T(lang, "Appearance, language, shortcuts, updates, and startup.", "外觀、語言、快捷鍵、更新與啟動行為。", "外观、语言、快捷键、更新与启动行为。");
        AppearanceHeading.Text = AppUiLocale.T(lang, "Appearance & Language", "外觀與語言", "外观与语言");
        ThemeRowTitle.Text = AppUiLocale.T(lang, "Theme", "主題外觀", "主题外观");
        ThemeRowDesc.Text = AppUiLocale.T(lang, "Choose light, dark, or match Windows.", "選擇淺色、深色或跟隨 Windows。", "选择浅色、深色或跟随 Windows。");
        AppLanguageTitle.Text = AppUiLocale.T(lang, "App language", "應用程式語言", "应用语言");
        AppLanguageDesc.Text = AppUiLocale.T(lang, "Switch the interface language immediately without restarting.", "立即切換介面語言，無需重新啟動。", "立即切换界面语言，无需重启。");
        IconColorTitle.Text = AppUiLocale.T(lang, "Icon color", "圖示顏色", "图标颜色");
        IconColorDesc.Text = AppUiLocale.T(lang, "Tint the floating bird medallion, command bar, and tray icon.", "自訂浮動小鳥徽章、輸入框與工作列圖示顏色。", "自定义浮动小鸟徽章、输入框与托盘图标颜色。");
        TrayIconTitle.Text = AppUiLocale.T(lang, "Tray icon", "系統匣圖示", "托盘图标");
        TrayIconDesc.Text = AppUiLocale.T(lang, "Icon shown in the Windows notification area.", "顯示在 Windows 右下角通知區域的圖示。", "显示在 Windows 右下角通知区域的图标。");
        MotionTitle.Text = AppUiLocale.T(lang, "Animations", "流暢動畫", "流畅动画");
        MotionDesc.Text = AppUiLocale.T(lang, "Smooth transitions and pointer glide.", "流暢轉場與游標滑動效果。", "流畅转场与光标滑动效果。");
        GuideRowTitle.Text = AppUiLocale.T(lang, "Onboarding guide", "開始引導", "开始引导");
        GuideRowDesc.Text = AppUiLocale.T(lang, "Replay animated walkthrough, mic test, permissions, and privacy consent.", "重新開啟互動引導動畫、麥克風測試、權限與隱私授權。", "重新打开互动引导动画、麦克风测试、权限与隐私授权。");
        ChristmasHeading.Text = AppUiLocale.T(lang, "Seasonal extras", "季節裝飾", "季节装饰");
        ToggleSeasonalExtras.Content = SeasonalExtrasPanel.Visibility == Visibility.Visible
            ? AppUiLocale.T(lang, "Hide", "收起", "收起")
            : AppUiLocale.T(lang, "Show", "展開", "展开");
        SnowRowTitle.Text = AppUiLocale.T(lang, "Merry Christmas · Snowfall", "聖誕快樂 · 下雪特效", "圣诞快乐 · 下雪特效");
        SnowRowDesc.Text = AppUiLocale.T(lang, "Gentle snowfall and winter snowdrift along the bottom edge.", "視窗中飄落柔和雪花並在底部堆起雪堆。", "窗口中飘落柔和雪花并在底部堆起雪堆。");
        TopperRowTitle.Text = AppUiLocale.T(lang, "Command bar topper", "輸入框上方掛件", "输入框上方挂件");
        TopperRowDesc.Text = AppUiLocale.T(lang, "Place a snowman, Santa hat, tree, or your own drawing above the input box.", "在輸入框與語音浮窗上方放置小雪人、聖誕帽、小聖誕樹或自己畫的貼紙。", "在输入框与语音浮窗上方放置小雪人、圣诞帽、小圣诞树或自己画的贴纸。");
        ShortcutsHeading.Text = AppUiLocale.T(lang, "Shortcuts", "快捷鍵", "快捷键");
        RecordShortcutBtn.Content = isRecordingShortcut
            ? T("Press keys…", "請按快捷鍵…", "请按快捷键…")
            : T("Record", "錄製", "录制");
        SkydivePresetBtn.Content = T("Skydive default (Ctrl+Shift+Space)", "Skydive 預設（Ctrl+Shift+Space）", "Skydive 默认（Ctrl+Shift+Space）");
        BlinkDivePresetBtn.Content = T("BlinkDive default (Ctrl+Alt+Space)", "BlinkDive 預設（Ctrl+Alt+Space）", "BlinkDive 默认（Ctrl+Alt+Space）");
        ImportChatGPTShortcutBtn.Content = T("Import from ChatGPT", "從 ChatGPT 匯入", "从 ChatGPT 导入");
        StartupHeading.Text = T("Behavior & Startup", "行為與啟動", "行为与启动");
        LaunchAtLoginTitle.Text = T("Launch at login", "開機自動啟動", "开机自动启动");
        LaunchAtLoginDesc.Text = T("Start BlinkDive quietly in the system tray when you sign in to Windows.", "登入 Windows 時自動在右下角系統匣待命。", "登录 Windows 时自动在右下角托盘待命。");
        TrayResidentTitle.Text = T("Always ready in system tray", "關閉時常駐系統匣", "关闭时常驻托盘");
        TrayResidentDesc.Text = T("Closing the bar hides it instead of quitting. Right-click the tray icon → Quit to exit.", "關閉視窗只會縮小至系統匣；在右下角圖示按右鍵「結束」才會真正退出。", "关闭窗口只会最小化到托盘；右键右下角图标选择“退出”才会真正退出。");
        QuitAppBtn.Content = T("Quit BlinkDive", "結束 BlinkDive", "退出 BlinkDive");
        UpdatesHeading.Text = T("Software updates", "軟體更新", "软件更新");
        CheckUpdatesBtn.Content = T("Check for updates", "檢查更新", "检查更新");
        AutoCheckUpdatesTitle.Text = T("Check on launch", "啟動時自動檢查更新", "启动时自动检查更新");
        AutoCheckUpdatesDesc.Text = T("Notify you when a new stable GitHub Release is available (never preview tags).", "有新的穩定版 GitHub Release 時通知並支援自動下載安裝（絕不偵測預覽版 tag）。", "有新的稳定版 GitHub Release 时通知并支持自动下载安装（绝不检测预览版 tag）。");
        ActionSpeedTitle.Text = T("Mouse & action speed", "滑鼠與操作速度", "鼠标与操作速度");
        ActionSpeedDesc.Text = T("Choose how smoothly the pointer glides before clicking.", "選擇游標移動到目標點擊前的滑動節奏。", "选择光标移动到目标点击前的滑动节奏。");
        ((ComboBoxItem)ActionSpeed.Items[0]).Content = T("Balanced", "平衡", "平衡");
        ((ComboBoxItem)ActionSpeed.Items[1]).Content = T("Deliberate", "沉穩易讀", "沉稳易读");
        ((ComboBoxItem)ActionSpeed.Items[2]).Content = T("Fast", "快速", "快速");
        KeepFocusTitle.Text = T("Keep focus in BlinkDive", "保持焦點在 BlinkDive", "保持焦点在 BlinkDive");
        KeepFocusDesc.Text = T("Control whether focus stays in the command bar while replying.", "設定回覆時是否將焦點留在浮動輸入列。", "设置回复时是否将焦点留在浮动输入栏。");
        ((ComboBoxItem)KeepFocusMode.Items[0]).Content = T("Automatic", "自動", "自动");
        ((ComboBoxItem)KeepFocusMode.Items[1]).Content = T("Always in bar", "留在輸入列", "留在输入栏");
        ((ComboBoxItem)KeepFocusMode.Items[2]).Content = T("Return to app", "回到原應用程式", "返回原应用");
        ScreenEdgeGlowTitle.Text = T("Screen-edge sky-blue glow", "螢幕邊框淺藍光", "屏幕边框浅蓝光");
        ScreenEdgeGlowDesc.Text = T("Show a soft blue glow around the screen while launching or controlling, and amber when paused.", "啟動或控制時在螢幕邊框顯示柔和淺藍光，暫停接管時轉為琥珀色。", "启动或控制时在屏幕边框显示柔和浅蓝光，暂停接管时转为琥珀色。");
        HideUserCursorTitle.Text = T("Hide real cursor while AI controls", "AI 操作時隱藏實體滑鼠", "AI 操作时隐藏真实鼠标");
        HideUserCursorDesc.Text = T("Temporarily hide your OS cursor and show the rounded AI pointer instead. Always restored on pause or exit.", "AI 操作期間暫時隱藏系統滑鼠，改顯示圓潤專屬小滑鼠；暫停或退出時立即恢復。", "AI 操作期间暂时隐藏系统鼠标，改显示圆润专属小鼠标；暂停或退出时立即恢复。");
        PauseControlKeyTitle.Text = T("Pause & take over key", "暫停並接管按鍵", "暂停并接管按键");
        PauseControlKeyDesc.Text = T("Single press pauses AI and returns your mouse (no chord needed). Press Esc to exit.", "單鍵即可立即暫停並歸還滑鼠（無需組合鍵）；按 Esc 退出。", "单键即可立即暂停并归还鼠标（无需组合键）；按 Esc 退出。");
        ((ComboBoxItem)PauseControlKey.Items[0]).Content = T("Space (Recommended)", "Space 空白鍵（推薦）", "Space 空格键（推荐）");
        ((ComboBoxItem)PauseControlKey.Items[1]).Content = T("Pause", "Pause 鍵", "Pause 键");
        ((ComboBoxItem)PauseControlKey.Items[2]).Content = "F8";
        ((ComboBoxItem)PauseControlKey.Items[3]).Content = "F9";
        ((ComboBoxItem)PauseControlKey.Items[4]).Content = "F6";
        ObserveWhilePausedTitle.Text = T("Watch screen locally while paused", "暫停期間背景辨識畫面", "暂停期间后台识别屏幕");
        ObserveWhilePausedDesc.Text = T("Observe window switches and visible text locally (never passwords) so AI resumes seamlessly without asking.", "在暫停由你操作時於本機辨識視窗切換與可見文字（跳過密碼欄），繼續時無縫銜接。", "在暂停由你操作时于本地识别窗口切换与可见文字（跳过密码框），继续时无缝衔接。");
        InstructionsHeading.Text = T("Personalization & memory", "個人化與記憶", "个性化与记忆");
        CustomInstructionsTitle.Text = T("Custom instructions", "自訂指令", "自定义指令");
        CustomInstructionsDesc.Text = T("Extra guidance included when planning desktop actions and answers.", "規劃桌面操作與回答時會附加的個人偏好說明。", "规划桌面操作与回答时会附加的个人偏好说明。");
        ResetMemoryTitle.Text = T("Conversation memory", "本機對話記憶", "本地对话记忆");
        ExperienceTitle.Text=T("Learn from tasks","從任務學習","从任务学习");
        ExperienceDesc.Text=T("Local outcome fingerprints are advisory; actions still verify the screen.","本機結果指紋僅供參考，仍須驗證畫面。","本地结果指纹仅供参考，仍须验证画面。");
        ExportExperienceBtn.Content=T("Export .bdive","匯出 .bdive","导出 .bdive");
        ImportExperienceBtn.Content=T("Import .bdive","匯入 .bdive","导入 .bdive");
        ClearExperienceBtn.Content=T("Clear","清除","清除");
        ResetAllDataBtn.Content = T("Reset…", "重設…", "重置…");
        ResetAllDataTitle.Text = T("Reset BlinkDive", "重設 BlinkDive", "重置 BlinkDive");
        ResetAllDataDesc.Text = T("Clear local preferences, saved connections and experience, then run setup again.", "清除本機設定、已儲存連線及經驗，再重新引導。", "清除本地设置、已保存连接及经验，再重新引导。");
        ResetMemoryStatus.Text = T("Clear short-term follow-up context kept locally in memory.", "清除僅保留於本機記憶體中的短期追問上下文。", "清除仅保留在本地内存中的短期追问上下文。");
        ResetMemoryBtn.Content = T("Reset memory", "重設記憶", "重置记忆");
        CodexPrivacyTitle.Text = T("Local Codex credentials (privacy-first)", "本機 Codex 憑證（隱私優先）", "本地 Codex 凭证（隐私优先）");
        CodexAllowBtn.Content = T("Allow local read", "允許本機讀取", "允许本地读取");
        CodexRevokeBtn.Content = T("Revoke", "撤銷授權", "撤销授权");
        CodexConsentBannerTitle.Text = CodexPrivacy.CredentialTitle(lang);
        CodexConsentBannerDesc.Text = CodexPrivacy.CredentialSummary(lang);
        CodexConsentAllowBtn.Content = T("Allow local read", "允許本機讀取", "允许本地读取");
        CodexConsentDeclineBtn.Content = T("Keep off", "暫不讀取", "暂不读取");
        CodexVoiceConsentTitle.Text = T("Send mic audio to ChatGPT Voice", "將麥克風音訊送至 ChatGPT 語音", "将麦克风音频送至 ChatGPT 语音");
        CodexVoiceConsentDesc.Text = CodexPrivacy.VoiceStatement(lang);
        Resources["SponsorLabel"] = T("Compute by InstaBox ↗", "算力贊助 InstaBox ↗", "算力赞助 InstaBox ↗");
        Title = T("BlinkDive Settings", "BlinkDive 設定", "BlinkDive 设置");
        ((ComboBoxItem)Theme.Items[0]).Content = T("System", "跟隨系統", "跟随系统");
        ((ComboBoxItem)Theme.Items[1]).Content = T("Light", "淺色", "浅色");
        ((ComboBoxItem)Theme.Items[2]).Content = T("Dark", "深色", "深色");
        ((ComboBoxItem)AppLanguage.Items[0]).Content = T("Auto (System)", "自動（系統）", "自动（系统）");
        ((ComboBoxItem)TrayIcon.Items[0]).Content = T("Bird", "小鳥", "小鸟");
        ((ComboBoxItem)TrayIcon.Items[1]).Content = T("Focus ring", "對焦環", "对焦环");
        DisconnectActive.Content = T("Disconnect", "中斷連線", "断开连接");
        AddCodex.Content = T("Add to Codex", "加入 Codex", "添加到 Codex");
        Pair.Content = Pairing.Visibility == Visibility.Visible ? T("Disconnect", "中斷連線", "断开连接") : T("Pair iPhone", "配對 iPhone", "配对 iPhone");
        DetailModelTitle.Text = T("Model", "模型", "模型");
        InstaBoxSummary.Text = T("Connect a cloud GPU for vision and speech.", "連接雲端 GPU，支援視覺與語音辨識。", "连接云端 GPU，支持视觉与语音识别。");
        Done.Content = T("Dismiss", "關閉提示", "关闭提示");
        SeasonalTitle.Text = T("Christmas DIY", "聖誕節 DIY", "圣诞节 DIY");
        SeasonalDesc.Text = T("Snowfall and command-bar toppers. Hidden until you open them.", "設定下雪效果和命令列上方的裝飾。", "设置下雪效果和命令栏上方的装饰。");
        InteractionHeading.Text = T("Interaction", "操作與引導", "操作与引导");
        OpenSetupGuide.Content = T("Open guide", "開啟引導", "打开引导");
        BarShortcut.Text = T("Toggle command bar", "顯示或隱藏命令列", "显示或隐藏命令栏");
        VoiceShortcut.Text = T("Start or stop voice", "開始或停止語音", "开始或停止语音");
        ConfirmShortcut.Text = T("Confirm previewed action", "確認預覽動作", "确认预览动作");
        StopShortcut.Text = T("Stop agent immediately", "立即停止", "立即停止");
        VoiceTitle.Text = T("Voice & control", "語音與控制", "语音与控制");
        VoiceSubtitle.Text = T("Speech recognition, safety confirmations, and live voice mode.", "設定語音辨識、安全確認和即時語音模式。", "设置语音识别、安全确认和实时语音模式。");
        SafetyHeading.Text = T("Execution safety", "執行安全", "执行安全");
        ConfirmTitle.Text = T("Confirm before running", "執行前確認", "执行前确认");
        ConfirmDesc.Text = T("Preview and approve actions before clicking or typing.", "點擊或輸入前，先預覽並確認動作。", "点击或输入前，先预览并确认操作。");
        DirectHint.Text = T("Direct commands run immediately. Sensitive actions still ask for confirmation.", "直接指令會立即執行，敏感操作仍需確認。", "直接指令会立即执行，敏感操作仍需确认。");
        GuideModeTitle.Text = T("Guide mode (highlight only)", "引導模式（僅標示）", "引导模式（仅标示）");
        GuideModeDesc.Text = T("Marks targets visually without clicking, typing, or scrolling.", "只標示目標，不會點擊、輸入或捲動。", "只标示目标，不会点击、输入或滚动。");
        SpeakTitle.Text = T("Speak replies aloud", "朗讀回覆", "朗读回复");
        SpeakDesc.Text = T("Read short answers aloud while using voice mode.", "在語音模式下朗讀簡短回答。", "在语音模式下朗读简短回答。");
        LiveHeading.Text = T("Live voice engine", "即時語音引擎", "实时语音引擎");
        SpeechTitle.Text = T("Speech recognition language", "語音辨識語言", "语音识别语言");
        ActiveSpeechEngineHint.Text = T("Language heard by BlinkDive Live.", "BlinkDive Live 辨識的語言。", "BlinkDive Live 识别的语言。");
        ((ComboBoxItem)SpeechLanguage.Items[0]).Content = T("Auto (System)", "自動（系統）", "自动（系统）");
        ((ComboBoxItem)SpeechLanguage.Items[1]).Content = T("English (US)", "英文（美國）", "英文（美国）");
        ((ComboBoxItem)SpeechLanguage.Items[2]).Content = T("中文 (Chinese)", "中文", "中文");
        VoiceModeTitle.Text = T("Voice mode", "語音模式", "语音模式");
        ContinuousTitle.Text = T("Continuous conversation", "連續對話", "连续对话");
        ContinuousDesc.Text = T("Keep the mic open across replies and actions until you say stop.", "回覆與操作期間保持麥克風開啟，直到你說「停止」。", "回复与操作期间保持麦克风开启，直到你说「停止」。");
        OfflineTitle.Text = T("Offline Whisper", "離線 Whisper", "离线 Whisper");
        ModelsTitle.Text = T("Models", "AI 模型", "AI 模型");
        ModelsSubtitle.Text = T("One active model drives voice and screen control. Switch anytime.", "使用同一個模型控制語音和桌面操作，隨時可切換。", "使用同一个模型控制语音和桌面操作，随时可切换。");
        DirectHeading.Text = T("Direct connections", "直接連線", "直接连接");
        MachineTitle.Text = T("GPU machines", "GPU 主機", "GPU 主机");
        RefreshInstaBoxMachines.Content = T("Refresh", "重新整理", "刷新");
        ProviderHeading.Text = T("API & Local Providers", "API 與本機供應商", "API 与本地提供商");
        ProviderSearchHint.Text = T("Search providers or models…", "搜尋供應商或模型…", "搜索提供商或模型…");
        NoProviders.Text = T("No matching providers. Try a different name or model.", "找不到相符的供應商，請試試其他名稱或模型。", "找不到匹配的提供商，请尝试其他名称或模型。");
        CatPopular.Content = T("Popular", "熱門", "热门");
        CatChina.Content = T("China", "中國", "中国");
        CatLocal.Content = T("Local", "本機", "本地");
        CatAgg.Content = T("Aggregators", "聚合平台", "聚合平台");
        CatCloud.Content = T("Cloud", "雲端", "云端");
        BackToProviders.Content = T("← All providers", "← 所有供應商", "← 所有提供商");
        OpenProviderDocs.Content = T("Get API key ↗", "取得 API 金鑰 ↗", "获取 API 密钥 ↗");
        ModelFieldTitle.Text = T("Model", "模型", "模型");
        AddInstaBoxModelBtn.Content = T("Install selected model", "安裝所選模型", "安装所选模型");
        InstaBoxSpeechTitle.Text = T("Use GPU speech recognition for BlinkDive Live",
            "BlinkDive Live 使用 GPU 語音辨識", "BlinkDive Live 使用 GPU 语音识别");
        InstaBoxSpeechHint.Text = T("Voice goes to this machine through the encrypted tunnel. Disconnecting turns it off.",
            "語音會經加密隧道送到這台主機。中斷連線時自動關閉。", "语音会经加密隧道发送到这台主机。断开连接时自动关闭。");
        ClearProviderKey.Content = T("Clear saved key", "清除已儲存的金鑰", "清除已保存的密钥");
        LimitTitle.Text = T("Limit API tasks to one button", "將 API 任務限制為單一按鈕", "将 API 任务限制为单个按钮");
        LimitDesc.Text = T("Restrict selection to a single visible control.", "僅允許選取一個可見的控制項。", "仅允许选择一个可见控件。");
        VisionTitle.Text = T("Use for Vision screenshots", "用於視覺辨識", "用于视觉识别");
        VisionDesc.Text = T("Send Set-of-Mark desktop screenshots to this model.", "傳送已標記的桌面截圖給此模型。", "发送已标记的桌面截图给此模型。");
        TestProviderButton.Content = T("Test", "測試", "测试");
        ConnectionsTitle.Text = T("Connections", "連線與整合", "连接与集成");
        ConnectionsSubtitle.Text = T("External coding agents and MCP integrations.", "連接外部程式設計助理與 MCP 工具。", "连接外部编程助手与 MCP 工具。");
        CodexServerTitle.Text = T("Codex MCP server", "Codex MCP 伺服器", "Codex MCP 服务器");
        CodexServerDesc.Text = T("Expose BlinkDive desktop tools to OpenAI Codex.", "讓 OpenAI Codex 使用 BlinkDive 的桌面工具。", "让 OpenAI Codex 使用 BlinkDive 的桌面工具。");
        CopyCodexPrompt.Content = T("Copy prompt", "複製提示詞", "复制提示词");
        MobileHeading.Text = T("Mobile companion", "行動裝置", "移动设备");
        MobileTitle.Text = T("iPhone companion", "連接 iPhone", "连接 iPhone");
        MobileDesc.Text = T("Live screen control and voice commands over local Wi-Fi (1 iPhone at a time).", "透過區域 Wi-Fi 即時控制畫面與下達語音指令，每次可連接一部 iPhone。", "通过局域网 Wi-Fi 实时控制屏幕并下达语音指令，每次可连接一部 iPhone。");
        StatusTitle.Text = T("System status", "系統狀態", "系统状态");
        StatusSubtitle.Text = T("Live permissions, app discovery, and model health.", "檢查權限、應用程式探索及模型狀態。", "检查权限、应用发现和模型状态。");
        RunDiagnosticsButton.Content = T("Re-check", "重新檢查", "重新检查");
        if (activeProviderId == null && Connect.Content as string != "Cancel") ShowDisconnectedModel();
        if (SyncCatalog.IsEnabled) SyncCatalog.Content = T("Sync catalog", "同步清單", "同步目录");
        SetDrawingPadVisible(DiyPadPanel.Visibility == Visibility.Visible);
        UpdateInstaBoxButton();
        UpdateVisionButton();
    }

    private void UpdateVisionButton() =>
        ToggleVisionServer.Content = VisionServerDetails.Visibility == Visibility.Visible
            ? T("Hide", "收起", "收起") : T("Configure", "設定", "设置");

    private void UpdateInstaBoxButton() =>
        ToggleInstaBox.Content = InstaBoxPanel.Visibility == Visibility.Visible
            ? AppUiLocale.T(SelectedAppLanguage, "Hide", "收起", "收起")
            : AppUiLocale.T(SelectedAppLanguage, "Configure", "設定", "设置");

    private void SetDrawingPadVisible(bool padVisible)
    {
        int lang = SelectedAppLanguage;
        DiyPadPanel.Visibility = padVisible ? Visibility.Visible : Visibility.Collapsed;
        ToggleDiyPad.Content = padVisible
            ? AppUiLocale.T(lang, "Hide drawing pad", "收起畫板", "收起画板")
            : AppUiLocale.T(lang, "Open DIY drawing pad 🎨", "打開手繪 / 圖片貼紙畫板 🎨", "打开手绘 / 图片贴纸画板 🎨");
    }

    private void SeedInstaBoxGpuChoices()
    {
        if (InstaBoxCreateGpu.Items.Count > 0) return;
        foreach (var gpu in InstaBoxFleet.ParseGpuTypes(""))
        {
            InstaBoxCreateGpu.Items.Add(new System.Windows.Controls.ComboBoxItem
            {
                Content = gpu.Label,
                Tag = gpu.Id
            });
        }
        for (int i = 0; i < InstaBoxCreateGpu.Items.Count; i++)
        {
            if (InstaBoxCreateGpu.Items[i] is System.Windows.Controls.ComboBoxItem item &&
                string.Equals(item.Tag?.ToString(), "l4", StringComparison.OrdinalIgnoreCase))
            {
                InstaBoxCreateGpu.SelectedIndex = i;
                return;
            }
        }
        if (InstaBoxCreateGpu.Items.Count > 0) InstaBoxCreateGpu.SelectedIndex = 0;
    }

    private void OnInstaBoxUseModelClick(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string modelId && modelId.Length > 0)
            InstaBoxModelUseRequested?.Invoke(modelId);
    }

    private void UpdateSearchPlaceholder()
    {
        bool showHint = !ProviderSearch.IsKeyboardFocused && ProviderSearch.Text.Length == 0;
        ProviderSearchHint.Visibility = showHint ? Visibility.Visible : Visibility.Collapsed;
        ClearProviderSearch.Visibility = ProviderSearch.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OnCalmScrollWheel(object sender, MouseWheelEventArgs e)
    {
        if (sender is not ScrollViewer sv || e.Handled) return;
        // Preview events tunnel through the page before reaching nested scrollable controls.
        if (e.OriginalSource is not Visual source) return;
        if (source == ProviderList || ProviderList.IsAncestorOf(source)) return;
        if ((source == InstaBoxInstallLog || InstaBoxInstallLog.IsAncestorOf(source)) && (e.Delta > 0 ? InstaBoxInstallLog.VerticalOffset > 0 :
            InstaBoxInstallLog.VerticalOffset < InstaBoxInstallLog.ExtentHeight - InstaBoxInstallLog.ViewportHeight)) return;
        double step = -e.Delta * 0.42;
        sv.ScrollToVerticalOffset(Math.Clamp(sv.VerticalOffset + step, 0, sv.ScrollableHeight));
        e.Handled = true;
    }

    private void OnProviderListWheel(object sender, MouseWheelEventArgs e)
    {
        if (sender is not ListBox lb || e.Handled) return;
        var inner = FindChildScrollViewer(lb);
        if (inner == null) return;
        bool scrollingUp = e.Delta > 0;
        bool atTop = inner.VerticalOffset <= 0.5;
        bool atBottom = inner.VerticalOffset >= inner.ScrollableHeight - 0.5;
        if ((scrollingUp && atTop) || (!scrollingUp && atBottom) || inner.ScrollableHeight <= 0.5)
        {
            // Smoothly hand off to parent page ScrollViewer at boundaries instead of trapping wheel events.
            e.Handled = true;
            var parent = FindParentScrollViewer(lb);
            if (parent != null)
            {
                double step = -e.Delta * 0.42;
                parent.ScrollToVerticalOffset(Math.Clamp(parent.VerticalOffset + step, 0, parent.ScrollableHeight));
            }
            return;
        }
        inner.ScrollToVerticalOffset(Math.Clamp(inner.VerticalOffset - e.Delta * 0.38, 0, inner.ScrollableHeight));
        e.Handled = true;
    }

    private static ScrollViewer? FindChildScrollViewer(DependencyObject root)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is ScrollViewer sv) return sv;
            var nested = FindChildScrollViewer(child);
            if (nested != null) return nested;
        }
        return null;
    }

    private static ScrollViewer? FindParentScrollViewer(DependencyObject start)
    {
        var cur = VisualTreeHelper.GetParent(start);
        while (cur != null)
        {
            if (cur is ScrollViewer sv) return sv;
            cur = VisualTreeHelper.GetParent(cur);
        }
        return null;
    }

    private void OnDiagnosticActionClick(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string actionId && actionId.Length > 0)
            DiagnosticActionClicked?.Invoke(actionId);
    }

    internal void SetDiagnostics(IReadOnlyList<DiagnosticItem> items, int failCount, int warnCount)
    {
        DiagnosticList.ItemsSource = items;
        DiagnosticListGroup.Visibility = items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (failCount > 0)
        {
            DiagSummaryDot.Fill = new SolidColorBrush(Color.FromRgb(239, 68, 68));
            DiagSummaryTitle.Text = $"{failCount} issue{(failCount == 1 ? "" : "s")} blocking full control";
            DiagSummarySub.Text = $"Checked at {DateTime.Now:HH:mm:ss} · Fix red items below, then click Run diagnostics.";
        }
        else if (warnCount > 0)
        {
            DiagSummaryDot.Fill = new SolidColorBrush(Color.FromRgb(245, 158, 11));
            DiagSummaryTitle.Text = warnCount == 1
                ? "Ready · 1 optional item needs attention"
                : $"Ready · {warnCount} optional items need attention";
            DiagSummarySub.Text = $"Checked at {DateTime.Now:HH:mm:ss} · Local desktop control works; connect an AI model for autonomous multi-step control.";
        }
        else
        {
            DiagSummaryDot.Fill = new SolidColorBrush(Color.FromRgb(62, 207, 142));
            DiagSummaryTitle.Text = T("All systems ready", "所有系統已就緒", "所有系统已就绪");
            DiagSummarySub.Text = $"Checked at {DateTime.Now:HH:mm:ss} · Permissions, OCR, app discovery, and AI model are healthy.";
        }
    }

    private void OnProviderKey(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter || e.IsRepeat || ProviderList.SelectedItem is not ProviderListItem row) return;
        e.Handled = true;
        if (ProviderCatalog.Find(row.Id) is { } info) ProviderSelected?.Invoke(info);
    }

    private void OnProviderRowMouseUp(object sender, MouseButtonEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string id && ProviderCatalog.Find(id) is { } info)
        {
            e.Handled = true;
            ProviderSelected?.Invoke(info);
        }
    }

    internal void RefreshProviderList(bool resetScroll = false)
    {
        var items = ProviderCatalog.Filter(ProviderSearch.Text, selectedCategory);
        NoProviders.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        ProviderResults.Visibility = items.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        bool searching = !string.IsNullOrWhiteSpace(ProviderSearch.Text);
        ProviderCategories.Visibility = searching ? Visibility.Collapsed : Visibility.Visible;
        ProviderCountBadge.Text = searching
            ? $"{items.Count} / {ProviderCatalog.All.Count}"
            : $"{ProviderCatalog.All.Count}";
        CatAll.Content = $"{T("All", "全部", "全部")} ({ProviderCatalog.All.Count})";

        ProviderList.ItemsSource = items.Select(p =>
        {
            bool connected = activeProviderId != null && p.Id.Equals(activeProviderId, StringComparison.OrdinalIgnoreCase);
            bool saved = !connected && ProviderCatalog.HasSavedKey(p);
            string badge = connected ? T("Active", "使用中", "使用中") : saved ? T("Saved", "已儲存", "已保存") : "";
            return new ProviderListItem(
                p.Id,
                p.Name,
                p.Subtitle,
                MakeInitials(p.Name),
                badge,
                connected ? Visibility.Visible : Visibility.Collapsed);
        }).ToArray();
        if (resetScroll) FindChildScrollViewer(ProviderList)?.ScrollToTop();
    }

    private static string MakeInitials(string name)
    {
        var words = name.Split([' ', '-', '(', ')', '/'], StringSplitOptions.RemoveEmptyEntries);
        if (words.Length == 0) return "AI";
        if (words.Length == 1) return words[0][..Math.Min(2, words[0].Length)].ToUpperInvariant();
        return $"{char.ToUpperInvariant(words[0][0])}{char.ToUpperInvariant(words[1][0])}";
    }

    internal void ShowProviderDirectory()
    {
        SelectedProvider = null;
        ProviderApiKey.Clear();
        ProviderTestStatus.Text = "";
        ProviderDetailView.Visibility = Visibility.Collapsed;
        ProviderDirectoryView.Visibility = Visibility.Visible;
        RefreshProviderList();
        ModelsScroll.ScrollToVerticalOffset(directoryOffset);
    }

    internal void ShowProviderDetail(ProviderInfo info, string? savedModel, string? savedBaseUrl)
    {
        SelectedProvider = info;
        DetailProviderName.Text = info.Name;
        DetailProviderSubtitle.Text = info.Subtitle;
        DetailProtocolTag.Text = info.ProtocolTag;
        OpenProviderDocs.Visibility = !string.IsNullOrWhiteSpace(info.Doc) ? Visibility.Visible : Visibility.Collapsed;
        ProviderTestStatus.Text = "";

        DetailModelPanel.Visibility = info.IsJev ? Visibility.Collapsed : Visibility.Visible;
        ProviderModelBox.ItemsSource = info.Models;
        string modelToShow = !string.IsNullOrWhiteSpace(savedModel)
            ? savedModel
            : (info.Models.Length > 0 ? info.Models[0] : "");
        ProviderModelBox.Text = modelToShow;

        DetailKeyPanel.Visibility = Visibility.Visible;
        ProviderApiKey.Clear();
        bool hasSaved = ProviderCatalog.HasSavedKey(info);
        string? envKey = ProviderCatalog.ResolveEnvironmentKey(info);
        DetailKeyLabel.Text = info.IsLocal ? "API key (optional for local server)" : "API key";
        ClearProviderKey.Visibility = hasSaved ? Visibility.Visible : Visibility.Collapsed;
        DetailKeyHint.Text = hasSaved
            ? "A key is saved in Windows DPAPI. Leave blank to keep using it, or enter a new key."
            : envKey != null
                ? $"Detected key from environment ({string.Join(" / ", info.Env)}). Leave blank to use it."
                : info.IsLocal
                    ? "Local servers usually need no key. Leave blank unless your server requires one."
                    : "Encrypted locally with Windows DPAPI for your Windows user account.";

        DetailEndpointPanel.Visibility = info.IsJev ? Visibility.Collapsed : Visibility.Visible;
        ProviderBaseUrl.Text = !string.IsNullOrWhiteSpace(savedBaseUrl) ? savedBaseUrl : info.Api;

        DetailOptionsPanel.Visibility = info.IsJev ? Visibility.Collapsed : Visibility.Visible;
        UseForVisionRow.Visibility = !info.IsAnthropic && !info.IsJev ? Visibility.Visible : Visibility.Collapsed;
        UseProviderForVision.IsChecked = false;

        SaveConnectProvider.Content = info.IsJev ? "Use TypeSafe Jev" : T("Connect & save", "連線並儲存", "连接并保存");
        TestProviderButton.Visibility = info.IsJev ? Visibility.Collapsed : Visibility.Visible;

        if (ProviderDirectoryView.Visibility == Visibility.Visible)
        {
            directoryOffset = ModelsScroll.VerticalOffset;
            ModelsScroll.ScrollToTop();
        }
        ProviderDirectoryView.Visibility = Visibility.Collapsed;
        ProviderDetailView.Visibility = Visibility.Visible;
    }

    private void ShowDisconnectedModel()
    {
        ActiveStatusDot.SetResourceReference(System.Windows.Shapes.Shape.FillProperty, "TextTertiary");
        ActiveModelTitle.Text = T("No model connected", "尚未連接模型", "尚未连接模型");
        ActiveModelSub.Text = T("Choose ChatGPT, InstaBox GPU, or a provider below.", "請在下方選擇 ChatGPT、InstaBox GPU 或其他供應商。", "请在下方选择 ChatGPT、InstaBox GPU 或其他提供商。");
        DisconnectActive.Visibility = Visibility.Collapsed;
        Connect.Content = T("Sign in", "登入", "登录");
        Provider.Text = T("Sign in with your ChatGPT account in the browser.", "在瀏覽器中登入 ChatGPT 帳號。", "在浏览器中登录 ChatGPT 账号。");
    }

    internal void UpdateActiveModel(ModelClient? client, string? providerId = null, string? subtitle = null)
    {
        activeProviderId = client == null ? null : (providerId ?? (client is Codex ? "chatgpt" : client is JevModel ? "typesafe-jev" : "custom"));
        if (client == null)
        {
            ShowDisconnectedModel();
        }
        else
        {
            ActiveStatusDot.Fill = new SolidColorBrush(Color.FromRgb(62, 207, 142)); // #3ECF8E surgical emerald
            ActiveModelTitle.Text = client is ChatGPTAccount chatGpt
                ? $"ChatGPT · {chatGpt.Model}"
                : client is Codex codex
                    ? $"ChatGPT · {codex.Model}"
                    : client.Name;
            ActiveModelSub.Text = subtitle ?? (client is JevModel
                ? "TypeSafe Jev · Single-control selector"
                : client is ChatGPTAccount acct
                    ? (!string.IsNullOrWhiteSpace(acct.Email) ? $"Signed in as {acct.Email} (Direct OAuth)" : "Signed in via ChatGPT OAuth")
                    : client is Codex
                        ? "Signed in via Codex CLI"
                        : "Connected via API");
            DisconnectActive.Visibility = Visibility.Visible;
            if (client is ChatGPTAccount gptAcct)
            {
                Connect.Content = T("Sign out", "登出", "退出登录");
                Provider.Text = !string.IsNullOrWhiteSpace(gptAcct.Email)
                    ? $"Signed in as {gptAcct.Email}. Switch ChatGPT models above anytime."
                    : $"Signed in ({gptAcct.Model}). Switch ChatGPT models above anytime.";
            }
            else if (client is Codex codexClient)
            {
                Connect.Content = T("Disconnect ChatGPT", "中斷 ChatGPT 連線", "断开 ChatGPT 连接");
                Provider.Text = $"Signed in ({codexClient.Model}). Switch models above anytime.";
            }
            else
            {
                Connect.Content = T("Sign in", "登入", "登录");
                Provider.Text = "Direct OAuth browser sign-in with your ChatGPT account — no Codex CLI or API key needed.";
            }
        }
        RefreshProviderList();
    }

    internal void RefreshWhisperStatus(string? customStatus = null)
    {
        int tier = Math.Clamp(WhisperModelTier.SelectedIndex, 0, LocalWhisperAsr.Models.Length - 1);
        var spec = LocalWhisperAsr.GetSpec(tier);
        bool downloaded = LocalWhisperAsr.IsModelDownloaded(tier);
        if (!string.IsNullOrWhiteSpace(customStatus))
        {
            WhisperModelStatus.Text = customStatus;
            return;
        }
        WhisperModelStatus.Text = downloaded
            ? T($"{spec.DisplayName} is ready offline (English + 中文).", $"{spec.DisplayName} 可離線辨識中英文。", $"{spec.DisplayName} 可离线识别中英文。")
            : T("Download now or automatically on first microphone use.", "可立即下載，或在首次使用麥克風時自動下載。", "可立即下载，或在首次使用麦克风时自动下载。");
        DownloadWhisperButton.Content = downloaded ? T("Ready", "已就緒", "已就绪") : T("Download", "下載", "下载");
        DownloadWhisperButton.IsEnabled = !downloaded;
    }

    private void UpdateDirectHint() =>
        DirectHint.Visibility = ConfirmBeforeRunning.IsChecked == false ? Visibility.Visible : Visibility.Collapsed;

    private bool IsCodexCliInstalled()
    {
        try
        {
            _ = Codex.Locate();
            return true;
        }
        catch (InvalidOperationException)
        {
            return false;
        }
    }

    private void ShowLiveChoice(bool requestConsent = false)
    {
        bool gemini = LiveVoice.SelectedIndex == 1;
        bool codex = LiveVoice.SelectedIndex == 2;
        GeminiKeyPanel.Visibility = gemini ? Visibility.Visible : Visibility.Collapsed;
        BlinkDiveLiveHint.Visibility = gemini ? Visibility.Collapsed : Visibility.Visible;
        if (codex)
        {
            bool consented = ChatGPTAccount.HasCodexCredentialConsent();
            bool hasAuthFile = CodexPrivacy.AuthFileExists();
            bool hasSession = ChatGPTAccount.HasCodexOrSavedSession();
            bool hasVoiceConsent = ChatGPTAccount.HasCodexVoiceConsent();

            CodexConsentBanner.Visibility = (!consented && !hasSession) ? Visibility.Visible : Visibility.Collapsed;
            CodexVoiceConsentPanel.Visibility = (consented || hasSession) ? Visibility.Visible : Visibility.Collapsed;
            CodexInstallPanel.Visibility = (!hasSession && !IsCodexCliInstalled()) ? Visibility.Visible : Visibility.Collapsed;

            if (hasSession && hasVoiceConsent)
            {
                CodexVoiceConsentTitle.SetResourceReference(TextBlock.ForegroundProperty, "Ink");
                BlinkDiveLiveHint.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
                BlinkDiveLiveHint.Text = T(
                    "Codex Live transcribes microphone audio directly via ChatGPT Voice. Never saved or uploaded to BlinkDive.",
                    "Codex Live 會將麥克風音訊直接送至 ChatGPT 語音轉寫，絕不會儲存或上傳至 BlinkDive。",
                    "Codex Live 会将麦克风音频直接送至 ChatGPT 语音转写，绝不会保存或上传到 BlinkDive。");
            }
            else if (hasSession)
            {
                var amber = new SolidColorBrush(Color.FromRgb(245, 158, 11));
                CodexVoiceConsentTitle.Foreground = amber;
                BlinkDiveLiveHint.Foreground = amber;
                BlinkDiveLiveHint.Text = T(
                    "Action needed: turn on “Send mic audio to ChatGPT Voice” below to activate ChatGPT Voice (otherwise BlinkDive uses local Whisper).",
                    "需要開啟授權：請開啟下方的「將麥克風音訊送至 ChatGPT 語音」，才會真正啟用 ChatGPT 語音（否則會退回本機 Whisper）。",
                    "需要开启授权：请打开下方的“将麦克风音频送至 ChatGPT 语音”，才会真正启用 ChatGPT 语音（否则会退回本地 Whisper）。");
            }
            else if (hasAuthFile && !consented)
            {
                CodexVoiceConsentTitle.SetResourceReference(TextBlock.ForegroundProperty, "Ink");
                BlinkDiveLiveHint.Foreground = new SolidColorBrush(Color.FromRgb(245, 158, 11));
                BlinkDiveLiveHint.Text = T(
                    "Local Codex login detected, not read yet. Choose below whether to allow local read.",
                    "偵測到本機 Codex 登入檔，尚未讀取。請在下方選擇是否允許本機讀取。",
                    "检测到本地 Codex 登录文件，尚未读取。请在下方选择是否允许本地读取。");
            }
            else
            {
                CodexVoiceConsentTitle.SetResourceReference(TextBlock.ForegroundProperty, "Ink");
                BlinkDiveLiveHint.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
                BlinkDiveLiveHint.Text = T(
                    "Sign in with ChatGPT in Models (no Codex CLI required) or allow local Codex credentials below.",
                    "可在「AI 模型」直接登入 ChatGPT（無需安裝 Codex CLI），或在下方允許讀取本機 Codex 憑證。",
                    "可在「AI 模型」直接登录 ChatGPT（无需安装 Codex CLI），或在下方允许读取本地 Codex 凭证。");
            }
        }
        else
        {
            CodexVoiceConsentTitle.SetResourceReference(TextBlock.ForegroundProperty, "Ink");
            BlinkDiveLiveHint.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
            CodexConsentBanner.Visibility = Visibility.Collapsed;
            CodexVoiceConsentPanel.Visibility = Visibility.Collapsed;
            CodexInstallPanel.Visibility = Visibility.Collapsed;
            if (!gemini)
                BlinkDiveLiveHint.Text = T("Local dictation stays on this PC. Press Esc to stop.", "本機聽寫只在這台電腦上處理。按 Esc 停止。", "本地听写只在这台电脑上处理。按 Esc 停止。");
        }
    }

    private async void InstallCodexClicked(object sender, RoutedEventArgs e)
    {
        var answer = MessageBox.Show(
            this,
            "Install OpenAI Codex CLI now?\n\nThis will run:\nnpm install -g @openai/codex",
            "Confirm Codex Installation",
            MessageBoxButton.YesNo,
            MessageBoxImage.Question);
        if (answer != MessageBoxResult.Yes) return;

        InstallCodexButton.IsEnabled = false;
        InstallCodexButton.Content = "Installing…";
        CodexLiveStatusTitle.Text = "Installing Codex CLI…";
        CodexLiveStatusDesc.Text = "Running npm install -g @openai/codex in the background…";
        ShowFeedback("Installing @openai/codex…");

        try
        {
            string? npmPath = FindNpmCommand();
            if (npmPath == null)
            {
                CodexLiveStatusTitle.Text = "Node.js / npm not found";
                CodexLiveStatusDesc.Text = "Install Node.js 20+ from nodejs.org first, then click Install Codex again.";
                ShowFeedback("Node.js (npm) is required to install @openai/codex.");
                return;
            }

            var psi = new System.Diagnostics.ProcessStartInfo
            {
                FileName = npmPath,
                Arguments = "install -g @openai/codex",
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            using var proc = System.Diagnostics.Process.Start(psi)
                ?? throw new InvalidOperationException("Could not start npm.");
            var stdoutTask = proc.StandardOutput.ReadToEndAsync();
            var stderrTask = proc.StandardError.ReadToEndAsync();
            using var cts = new CancellationTokenSource(TimeSpan.FromMinutes(3));
            await proc.WaitForExitAsync(cts.Token);
            await Task.WhenAll(stdoutTask, stderrTask);

            if (proc.ExitCode == 0 && IsCodexCliInstalled())
            {
                CodexLiveStatusTitle.Text = "Codex CLI installed";
                CodexLiveStatusDesc.Text = "Ready! Sign in with ChatGPT to activate Codex Live.";
                ShowFeedback("Codex CLI installed successfully.");
                ShowLiveChoice();
                DiagnosticsRequested?.Invoke();
            }
            else
            {
                string err = (stderrTask.Result ?? "").Trim();
                if (err.Length > 180) err = err[..180] + "…";
                CodexLiveStatusTitle.Text = "Installation failed";
                CodexLiveStatusDesc.Text = string.IsNullOrWhiteSpace(err) ? $"npm exited with code {proc.ExitCode}." : err;
                ShowFeedback($"Codex install failed (exit {proc.ExitCode}).");
            }
        }
        catch (OperationCanceledException)
        {
            CodexLiveStatusTitle.Text = "Installation timed out";
            CodexLiveStatusDesc.Text = "Check your internet connection and try again.";
            ShowFeedback("Codex install timed out.");
        }
        catch (Exception err)
        {
            CodexLiveStatusTitle.Text = "Installation error";
            CodexLiveStatusDesc.Text = err.Message;
            ShowFeedback($"Codex install failed: {err.Message}");
        }
        finally
        {
            InstallCodexButton.Content = "Install Codex";
            InstallCodexButton.IsEnabled = true;
        }
    }

    private static string? FindNpmCommand()
    {
        string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
        foreach (string dir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            string candidate = Path.Combine(dir.Trim(), "npm.cmd");
            if (File.Exists(candidate)) return candidate;
        }
        string pf = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "nodejs", "npm.cmd");
        return File.Exists(pf) ? pf : null;
    }

    public void Shutdown()
    {
        shuttingDown = true;
        ClearGeminiKeyFromMemory();
        ClearInstaBoxKeyFromMemory();
        ClearInstaBoxServerTokenFromMemory();
        ProviderApiKey.Clear();
        SystemEvents.UserPreferenceChanged -= PreferenceChanged;
        Close();
    }

    private void PreferenceChanged(object sender, UserPreferenceChangedEventArgs args) =>
        Dispatcher.InvokeAsync(ApplyTheme);

    internal static int Read(string name, int fallback) =>
        Registry.GetValue(RegistryKeyPath, name, fallback) as int? ?? fallback;

    internal static string ReadString(string name) =>
        Registry.GetValue(RegistryKeyPath, name, "") as string ?? "";

    internal void SaveString(string name, string value)
    {
        if (preview) return;
        try { Registry.SetValue(RegistryKeyPath, name, value); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            ShowFeedback("Windows could not save this preference.");
        }
    }

    internal void Save(string name, int value)
    {
        if (preview) return;
        try { Registry.SetValue(RegistryKeyPath, name, value); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            ShowFeedback("Windows could not save this preference.");
        }
    }

    private void ExportExperienceClicked(object sender,RoutedEventArgs e)
    {
        if (preview) return;
        var dialog=new SaveFileDialog { Filter="BlinkDive experience (*.bdive)|*.bdive",DefaultExt=".bdive",AddExtension=true,FileName="BlinkDive-Experience.bdive",Title=T("Export private experience archive","匯出私人經驗備份","导出私人经验备份") };
        if(dialog.ShowDialog(this)!=true)return;
        try { ExperienceStore.SaveAtomic(dialog.FileName,DesktopExperience.Shared.Export());ShowFeedback(T("Experience exported. Keep this private backup secure.","經驗已匯出，請妥善保存。","经验已导出，请妥善保存。")); }
        catch { ShowFeedback("Experience export failed."); }
    }
    private void ImportExperienceClicked(object sender,RoutedEventArgs e)
    {
        if (preview) return;
        var dialog=new OpenFileDialog { Filter="BlinkDive experience (*.bdive)|*.bdive",CheckFileExists=true,Multiselect=false };
        if(dialog.ShowDialog(this)!=true)return;
        try {
            if(!System.IO.Path.GetExtension(dialog.FileName).Equals(".bdive",StringComparison.OrdinalIgnoreCase))throw new InvalidDataException();
            byte[] data=ExperienceStore.ReadBounded(dialog.FileName);
            int records=DesktopExperience.Inspect(data);
            if(MessageBox.Show(this,T($"Replace your local experience with {records} Windows outcome fingerprints? This never authorizes actions.",$"以 {records} 條 Windows 結果指紋取代本機經驗？匯入不會授權操作。",$"用 {records} 条 Windows 结果指纹替换本地经验？导入不会授权操作。"),T("Import experience?","匯入經驗？","导入经验？"),MessageBoxButton.YesNo,MessageBoxImage.Warning,MessageBoxResult.No)!=MessageBoxResult.Yes)return;
            DesktopExperience.Shared.Import(data);
            ShowFeedback(T("Experience imported.","經驗已匯入。","经验已导入。"));
        } catch {ShowFeedback(T("Import rejected. Existing experience was not replaced.","匯入失敗，現有經驗未被取代。","导入失败，现有经验未被替换。"));}
    }
    private void ClearExperienceClicked(object sender,RoutedEventArgs e)
    {
        if (preview) return;
        if(MessageBox.Show(this,T("Clear learned experience?","清除學習經驗？","清除学习经验？"),"BlinkDive",MessageBoxButton.YesNo,MessageBoxImage.Warning,MessageBoxResult.No)!=MessageBoxResult.Yes)return;
        try {DesktopExperience.Shared.Clear();ShowFeedback(T("Experience cleared.","經驗已清除。","经验已清除。"));}catch{ShowFeedback("Could not clear experience.");}
    }

    private void ResetAllDataClicked(object sender, RoutedEventArgs e)
    {
        if (preview) return;
        if (MessageBox.Show(this, T("Permanently clear BlinkDive local settings, learned experience, saved keys, logs and downloaded speech models? Other apps, your documents, cloud machines and subscriptions are not changed. BlinkDive will restart into setup.", "永久清除 BlinkDive 本機設定、學習紀錄、金鑰、日誌及下載的語音模型？不影響其他應用程式、文件、雲端機器或訂閱。之後重新啟動引導。", "永久清除 BlinkDive 本地设置、学习记录、密钥、日志和下载的语音模型？不影响其他应用、文件、云端机器或订阅。之后重新启动引导。"), T("Reset BlinkDive?", "重設 BlinkDive？", "重置 BlinkDive？"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes)
            ResetAllDataRequested?.Invoke();
    }

    private void OpenSetupGuideClicked(object sender, RoutedEventArgs e)
    {
        var setup = new StartSetup(previewOnly: false) { Owner = this };
        if (setup.ShowDialog() != true) return;
        ReloadAfterSetupGuide();
        CustomizationChanged?.Invoke();
        SetupGuideCompleted?.Invoke();
    }

    public void ShowFeedback(string message)
    {
        Feedback.Text = message;
        FeedbackBar.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    internal void ApplyThemeNowForTest() => ApplyTheme();

    internal static bool IsLightTheme(int themeIndex)
    {
        const string systemKey = @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
        return themeIndex == 1 || (themeIndex == 0 &&
            Registry.GetValue(systemKey, "AppsUseLightTheme", 1) as int? != 0);
    }

    private void ApplyTheme()
    {
        if (applyingTheme) return;
        applyingTheme = true;
        try
        {
            bool light = IsLightTheme(Theme.SelectedIndex);

            // NOTE: Never mutate experimental .NET 10 Window.ThemeMode here — reloading Fluent
            // resource dictionaries while a ComboBox popup is closing causes a UI freeze.
            // Every control template uses DynamicResource brushes frozen below for 0ms switching.
            var resources = Application.Current.Resources;
            void Set(string name, string day, string night, Brush contrast)
            {
                if (SystemParameters.HighContrast)
                {
                    resources[name] = contrast;
                    return;
                }
                var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(light ? day : night));
                brush.Freeze();
                resources[name] = brush;
            }

            // Match SettingsTheme in SettingsWindow.swift, with Windows high-contrast fallbacks.
            Set("WinBg", "#F4F4F5", "#1C1C1F", SystemColors.WindowBrush);
            Set("Panel", "#FFFFFF", "#161618", SystemColors.WindowBrush);
            Set("GroupFill", "#F7F7F8", "#242428", SystemColors.WindowBrush);
            Set("PopupBg", "#FFFFFF", "#2C2C30", SystemColors.WindowBrush);
            Set("CardHover", "#F1F1F4", "#2A2A2E", SystemColors.ControlBrush);
            Set("SecondaryBg", "#FFFFFF", "#2C2C30", SystemColors.ControlBrush);
            Set("PrimaryBg", "#111113", "#FFFFFF", SystemColors.HighlightBrush);
            Set("PrimaryFg", "#FFFFFF", "#000000", SystemColors.HighlightTextBrush);
            Set("NavHover", "#0A000000", "#0DFFFFFF", SystemColors.ControlBrush);
            Set("NavSelected", "#E6E6EA", "#34343A", SystemColors.HighlightBrush);
            Set("GlassPanel", "#F5FFFFFF", "#F2050507", SystemColors.WindowBrush);
            Set("GlassBorder", "#1F000000", "#22FFFFFF", SystemColors.ActiveBorderBrush);
            Set("SubtlePill", "#EFEFF2", "#141418", SystemColors.ControlBrush);
            Set("FieldFill", "#FFFFFF", "#2C2C30", SystemColors.WindowBrush);
            Set("FieldBorder", "#D8D8DE", "#3A3A40", SystemColors.ActiveBorderBrush);
            Set("BorderStrong", "#B8B8C2", "#66666F", SystemColors.ActiveBorderBrush);
            Set("FocusStroke", "#111113", "#FFFFFF", SystemColors.HighlightBrush);
            Set("ScrollThumb", "#C7C7CC", "#56565E", SystemColors.ControlDarkBrush);
            Set("ToggleStrokeOff", "#8E8E93", "#52525B", SystemColors.ControlDarkBrush);
            Set("ToggleThumbOff", "#FFFFFF", "#A1A1AA", SystemColors.WindowTextBrush);
            Set("ToggleTrackOff", "#D1D1D6", "#222227", SystemColors.ControlBrush);
            Set("Ink", "#111113", "#F5F5F7", SystemColors.WindowTextBrush);
            Set("Muted", "#5F5F65", "#A8A8B1", SystemColors.WindowTextBrush);
            Set("TextTertiary", "#686870", "#9999A4", SystemColors.GrayTextBrush);
            Set("Outline", "#E4E4E7", "#3A3A40", SystemColors.ActiveBorderBrush);
            Set("Mint", "#111113", "#3ECF8E", SystemColors.HighlightBrush);
            Set("OnMint", "#FFFFFF", "#000000", SystemColors.HighlightTextBrush);
            Set("StopColor", "#D94848", "#E05252", SystemColors.HighlightBrush);

            var handle = new WindowInteropHelper(this).Handle;
            int dark = light ? 0 : 1;
            int roundCorners = 2; // DWMWCP_ROUND
            // Win32 COLORREF is 0x00BBGGRR: #F4F4F5 -> 0x00F5F4F4, #1C1C1F -> 0x001F1C1C
            int captionColor = light ? 0x00F5F4F4 : 0x001F1C1C;
            if (handle != 0)
            {
                DwmSetWindowAttribute(handle, 20, ref dark, sizeof(int));
                DwmSetWindowAttribute(handle, 33, ref roundCorners, sizeof(int));
                DwmSetWindowAttribute(handle, 35, ref captionColor, sizeof(int));
            }
        }
        finally
        {
            applyingTheme = false;
        }
    }

    public bool Animate => Motion.IsChecked == true && SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast;

    public void Reveal(UIElement element)
    {
        if (!Animate) return;
        var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
        var duration = TimeSpan.FromMilliseconds(200);
        element.BeginAnimation(OpacityProperty, new DoubleAnimation(0.0, 1, duration)
            { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
        if (element.RenderTransform is TransformGroup group &&
            group.Children.Count >= 2 &&
            group.Children[0] is ScaleTransform scale &&
            group.Children[1] is TranslateTransform shift)
        {
            scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.96, 1, duration)
                { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
            scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(0.96, 1, duration)
                { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
            shift.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(-6, 0, duration)
                { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
        }
    }

    internal static string? KeyToShortcutName(Key key) => key switch
    {
        Key.Space => "Space",
        Key.Return => "Enter",
        Key.Tab => "Tab",
        Key.OemQuestion => "/",
        Key.OemBackslash or Key.OemPipe => "\\",
        Key.OemTilde => "`",
        Key.OemComma => ",",
        Key.OemPeriod => ".",
        Key.OemSemicolon => ";",
        Key.Delete => "Delete",
        >= Key.A and <= Key.Z => key.ToString(),
        >= Key.D0 and <= Key.D9 => ((int)(key - Key.D0)).ToString(),
        >= Key.F1 and <= Key.F12 => key.ToString(),
        _ => null
    };

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (isRecordingShortcut)
        {
            Key actualKey = e.Key == Key.System ? e.SystemKey : e.Key;
            e.Handled = true;
            if (actualKey == Key.Escape)
            {
                SetShortcutRecording(false);
                ShortcutStatusText.Text = T("Recording cancelled.", "已取消錄製。", "已取消录制。");
                return;
            }
            if (actualKey is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or
                Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin or Key.System)
            {
                return;
            }
            var mods = ShortcutModifiers.None;
            var kbMods = Keyboard.Modifiers;
            if (kbMods.HasFlag(ModifierKeys.Control)) mods |= ShortcutModifiers.Ctrl;
            if (kbMods.HasFlag(ModifierKeys.Alt)) mods |= ShortcutModifiers.Alt;
            if (kbMods.HasFlag(ModifierKeys.Shift)) mods |= ShortcutModifiers.Shift;
            if (kbMods.HasFlag(ModifierKeys.Windows)) mods |= ShortcutModifiers.Win;
            string? keyName = KeyToShortcutName(actualKey);
            if (mods == ShortcutModifiers.None || keyName == null)
            {
                ShortcutStatusText.Text = T(
                    "Hold Ctrl, Alt, Shift, or Win and press a letter, digit, Space, or F-key.",
                    "請按住 Ctrl、Alt、Shift 或 Win，再搭配英數鍵、空白鍵或 F1-F12。",
                    "请按住 Ctrl、Alt、Shift 或 Win，再搭配字母数字、空格或 F1-F12。");
                return;
            }
            var candidate = new ShortcutBinding(mods, keyName, "custom");
            if (!candidate.IsValid)
            {
                ShortcutStatusText.Text = T(
                    "That system shortcut is reserved. Try another combination.",
                    "這個系統快捷鍵已被保留，請改用其他組合。",
                    "该系统快捷键已被保留，请换用其他组合。");
                return;
            }
            SetShortcutRecording(false);
            ApplyShortcutPreset(candidate);
            return;
        }
        if (Keyboard.Modifiers == ModifierKeys.Control)
        {
            if (e.Key is >= Key.D1 and <= Key.D5)
            {
                Sections.SelectedIndex = e.Key - Key.D1;
                e.Handled = true;
                return;
            }
            if (e.Key == Key.F)
            {
                Sections.SelectedIndex = 2;
                if (ProviderDetailView.IsVisible) ShowProviderDirectory();
                Dispatcher.InvokeAsync(() =>
                {
                    ProviderSearch.Focus();
                    ProviderSearch.SelectAll();
                    ProviderSearch.BringIntoView();
                }, System.Windows.Threading.DispatcherPriority.Loaded);
                e.Handled = true;
                return;
            }
        }
        if (e.Key is Key.Down or Key.Enter && ProviderSearch.IsKeyboardFocused &&
            ProviderList.Items.Count > 0 && !string.IsNullOrWhiteSpace(ProviderSearch.Text))
        {
            e.Handled = true;
            ProviderList.SelectedIndex = 0;
            ProviderList.ScrollIntoView(ProviderList.SelectedItem);
            ProviderList.UpdateLayout();
            if (ProviderList.ItemContainerGenerator.ContainerFromIndex(0) is ListBoxItem first) first.Focus();
            if (e.Key == Key.Enter) OnProviderKey(ProviderList, e);
            return;
        }
        if (e.Key is not (Key.F11 or Key.Escape)) return;
        if (e.Key == Key.Escape && Keyboard.FocusedElement is
            ComboBox { IsDropDownOpen: true } or FrameworkElement { TemplatedParent: ComboBox { IsDropDownOpen: true } }) return;
        e.Handled = true;
        if (e.IsRepeat) return;
        if (beforeFullScreen != null) ExitFullScreen();
        else if (e.Key == Key.Escape)
        {
            if (ProviderDetailView.IsVisible) ShowProviderDirectory();
            else if (ProviderSearch.IsKeyboardFocused && ProviderSearch.Text.Length > 0) ProviderSearch.Clear();
            else Close();
        }
        else
        {
            beforeFullScreen = WindowState;
            WindowState = WindowState.Normal;
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            WindowState = WindowState.Maximized;
            ShortcutHint.Text = "Esc or F11 to leave full screen";
        }
    }

    public string Shortcut { get; set; } = "";

    private void ExitFullScreen()
    {
        if (beforeFullScreen is not { } state) return;
        WindowState = WindowState.Normal;
        ResizeMode = ResizeMode.CanResize;
        WindowStyle = WindowStyle.SingleBorderWindow;
        WindowState = state;
        beforeFullScreen = null;
        ShortcutHint.Text = Shortcut;
        ApplyTheme();
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(nint hwnd, int attribute, ref int value, int size);
}
