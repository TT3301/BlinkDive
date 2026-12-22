using Microsoft.Win32;
using System.ComponentModel;
using System.Speech.Recognition;
using System.Speech.Synthesis;
using System.Windows.Automation.Peers;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace BlinkDive;

public partial class Bar : Window
{
    private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ShowEventName = @"Local\BlinkDive.Windows.Show";

    [STAThread]
    public static int Main(string[] args)
    {
        if (args is ["--mcp", ..]) { CodexTools.Run(); return 0; }
        if (args.Length > 0 && args[0].StartsWith("--smoke-test", StringComparison.OrdinalIgnoreCase))
        {
            string? reportPath = null;
            int eq = args[0].IndexOf('=');
            if (eq >= 0 && eq + 1 < args[0].Length) reportPath = args[0][(eq + 1)..];
            else if (args.Length > 1) reportPath = args[1];
            return SmokeTest.Run(reportPath);
        }
        if (args.Length > 0 && args[0].StartsWith("--ui-preview", StringComparison.OrdinalIgnoreCase))
        {
            string? dir = args.Length > 1 ? args[1] : null;
            return OverlayPreview.Run(dir);
        }
        if (args.Length > 0 && args[0].StartsWith("--settings-audit", StringComparison.OrdinalIgnoreCase))
        {
            string? dir = args.Length > 1 ? args[1] : null;
            return OverlayPreview.RunSettingsAudit(dir);
        }
        if (args.Length > 0 && args[0].StartsWith("--setup-preview", StringComparison.OrdinalIgnoreCase))
        {
            var setupApp = new Application { ShutdownMode = ShutdownMode.OnMainWindowClose };
            var setup = new StartSetup(previewOnly: true);
            setupApp.MainWindow = setup;
            setupApp.Run(setup);
            return 0;
        }
        if (args.Length > 0 && args[0].StartsWith("--voice-probe", StringComparison.OrdinalIgnoreCase))
        {
            string? dir = args.Length > 1 ? args[1] : null;
            return VoiceProbe.Run(dir);
        }
        StartupLog.RecordEnvironment("desktop");
        StartupLog.InstallHandlers(null, interactive: true);
        try
        {
            using var single = new Mutex(true, @"Local\BlinkDive.Windows", out bool first);
            if (!first)
            {
                // Signal the already-running tray-resident instance to reveal the bar.
                try
                {
                    if (EventWaitHandle.TryOpenExisting(ShowEventName, out var existing))
                    {
                        using (existing) existing.Set();
                    }
                }
                catch (Exception) { }
                return 0;
            }
            var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            StartupLog.InstallHandlers(app, interactive: true);
            var bar = new Bar();
            app.MainWindow = bar;
            app.Run(bar);
            return 0;
        }
        catch (Exception error)
        {
            StartupLog.Write("Bar.Main", error);
            StartupLog.ShowFatalDialog(error);
            return error.HResult != 0 ? error.HResult : 1;
        }
    }

    internal nint? TrayIconHandle => tray.Icon?.Handle;
    internal bool TrayVisible => tray.Visible;
    internal bool SkipFirstRunSetup { get; set; }

    private readonly Forms.NotifyIcon tray;
    private readonly Forms.ToolStripMenuItem trayShowItem = new();
    private readonly Forms.ToolStripMenuItem traySettingsItem = new();
    private readonly Forms.ToolStripMenuItem trayUpdateItem = new();
    private readonly Forms.ToolStripMenuItem trayStopItem = new();
    private readonly Forms.ToolStripMenuItem trayQuitItem = new();
    private EventWaitHandle? showEvent;
    private RegisteredWaitHandle? showWait;
    private bool quitting;
    private bool isRecordingShortcut;
    private bool updateCheckInFlight;
    private bool launchUpdateCheckScheduled;
    private UpdateWindow? updateWindow;
    private ShortcutBinding activeShortcut = ShortcutBinding.BlinkDiveDefault;
    private readonly DispatcherTimer watch = new() { Interval = TimeSpan.FromMilliseconds(150) };
    private readonly Window ring = new()
    {
        WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent,
        ShowActivated = false, ShowInTaskbar = false, Topmost = true, ResizeMode = ResizeMode.NoResize,
        Content = new System.Windows.Controls.Border
        {
            BorderThickness = new Thickness(3), CornerRadius = new CornerRadius(6),
            BorderBrush = new SolidColorBrush(Color.FromRgb(255, 255, 255))
        }
    };
    private readonly AgentOverlay agentOverlay = new();
    private readonly DesktopHud desktopHud = new();
    private readonly ScreenEdgeGlow screenEdgeGlow = new();
    private readonly DispatcherTimer controlHintTimer = new() { Interval = TimeSpan.FromMilliseconds(3200) };
    private string lastActingLabel = "";
    private long lastEscapeTimestamp;
    private int escapePress;
    private int escapeWatch;
    private bool holdEscapePrompt;
    private FrontWindow? target;
    private CancellationTokenSource? running;
    private Review? review;
    private LocalTiming.Round? activeTiming;
    private SpeechRecognitionEngine? listener;
    private WinRtSpeech? winRtSpeech;
    private RemoteVoiceRecorder? remoteRecorder;
    private CancellationTokenSource? voiceWork;
    private string? earlyStartedText;
    private string earlyStableText = "";
    private int earlyStableCount;
    private object? voiceSender;
    private RoutedEventArgs? voiceArgs;
    private LocalTiming.Round? spokenTiming;
    private bool voiceFromRemote;
    private SpeechSynthesizer? speaker;
    private bool showConnectModelAction;
    private readonly LiveGate barge = new();
    private GeminiEar? gemini;
    private readonly Stopwatch correction = new();
    private bool backgroundEar;
    private bool heardWords;
    private Exchange? previous;
    private nint handle;
    private Rect? highlighted;
    private Rect? lastPositionAvoid;
    private bool dpiRepositionQueued;
    private bool executing;
    private bool autonomousRunning;
    private bool barPinnedDuringRun;
    private bool filling;
    private bool requireInputReview;
    private bool handsFreeLoop;
    private int handsFreeEmptyCount;
    private CancellationTokenSource? handsFreeCts;
    private readonly Queue<string> streamingClauseQueue = new();
    private readonly List<string> dispatchedClauseCores = [];
    private bool streamingWorkerRunning;
    private CancellationTokenSource? streamingWorkerCts;
    private readonly ConversationMemory conversationMemory = new();
    private LiveMicStream? liveMic;
    private int liveMicPartialBusy;
    private string liveLastPartialText = "";
    private string liveLastCorrectionText = "";
    private readonly LocalVoiceIntent localVoice = new();
    private string shortcut = "Ctrl+Alt+Space";

    public Bar() : this(preview: false) { }

    internal Bar(bool preview)
    {
        settings = new Preferences(preview);
        target = FrontWindow.Current();
        InitializeComponent();
        tray = new Forms.NotifyIcon
        {
            Text = SafeTrayText("BlinkDive · Ctrl+Alt+Space"), Visible = true,
            ContextMenuStrip = new Forms.ContextMenuStrip()
        };
        DesktopHud.Active = desktopHud;
        if (!preview)
        {
            try
            {
                showEvent = new EventWaitHandle(false, EventResetMode.AutoReset, ShowEventName);
                showWait = ThreadPool.RegisterWaitForSingleObject(
                    showEvent,
                    (_, _) => Dispatcher.InvokeAsync(() =>
                    {
                        if (!quitting) Present();
                    }),
                    null,
                    Timeout.Infinite,
                    executeOnlyOnce: false);
            }
            catch (Exception) { }
        }
        SetupPreferences(preview);
        settings.ShortcutChangeRequested += ApplyShortcutChange;
        settings.RecordingShortcutChanged += recording => isRecordingShortcut = recording;
        settings.CheckUpdatesRequested += () => _ = CheckForUpdatesInteractiveAsync();
        settings.ResetMemoryRequested += () =>
        {
            conversationMemory.Clear();
            previous = null;
        };
        settings.LaunchAtLoginChanged += ApplyLaunchAtLogin;
        settings.QuitRequested += QuitApplication;
        settings.CodexConsentChanged += () =>
        {
            if (ChatGPTAccount.HasCodexCredentialConsent() && model == null)
            {
                if (ChatGPTAccount.TryRestoreSaved(Preferences.ReadString("ActiveProviderModel")) is { } restored)
                    ConnectChatGptClient(restored, persist: false);
            }
            RefreshDiagnostics();
        };
        settings.SetupGuideCompleted += OnSetupGuideCompleted;
        Loaded += (_, _) =>
        {
            if (!SkipFirstRunSetup && !preview && StartSetup.ShouldShow())
            {
                Hide();
                var setup = new StartSetup(previewOnly: false);
                setup.ShowDialog();
                OnSetupGuideCompleted();
                Show();
                Position();
                Activate();
                Input.Focus();
            }
            else if (!preview && !SkipFirstRunSetup)
            {
                ScheduleLaunchUpdateCheck();
            }
        };
        Live.StopButton.Click += Stop;
        Live.StopButton.PreviewMouseLeftButtonDown += (_, e) =>
        {
            e.Handled = true;
            Cancel("Stopped.");
        };
        desktopHud.Live.StopButton.Click += Stop;
        desktopHud.Live.StopButton.PreviewMouseLeftButtonDown += (_, e) =>
        {
            e.Handled = true;
            Cancel("Stopped.");
        };
        void HandleControlAction(object? senderBtn, RoutedEventArgs _)
        {
            if (senderBtn is System.Windows.Controls.Button { Tag: string tag } && tag == "resume")
                UserTakeover.ResumeFromUser();
            else
                UserTakeover.BeginPause();
        }
        Live.ControlActionBtn.Click += HandleControlAction;
        desktopHud.Live.ControlActionBtn.Click += HandleControlAction;
        desktopHud.Live.ControlActionBtn.PreviewMouseLeftButtonDown += (s, e) =>
        {
            e.Handled = true;
            HandleControlAction(s, e);
        };
        controlHintTimer.Tick += (_, _) =>
        {
            controlHintTimer.Stop();
            if (UserTakeover.State == ControlSessionState.Active && desktopHud.IsVisible)
                desktopHud.ShowActing(lastActingLabel, settings.Animate);
        };
        tray.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) Toggle(); };
        trayShowItem.Click += (_, _) => Present();
        traySettingsItem.Click += (_, _) => OpenSettings();
        trayUpdateItem.Click += (_, _) => _ = CheckForUpdatesInteractiveAsync();
        trayStopItem.Click += (_, _) => Cancel("Stopped.");
        trayQuitItem.Click += (_, _) => QuitApplication();
        tray.ContextMenuStrip.Items.Add(trayShowItem);
        tray.ContextMenuStrip.Items.Add(traySettingsItem);
        tray.ContextMenuStrip.Items.Add(trayUpdateItem);
        tray.ContextMenuStrip.Items.Add(trayStopItem);
        tray.ContextMenuStrip.Items.Add(new Forms.ToolStripSeparator());
        tray.ContextMenuStrip.Items.Add(trayQuitItem);
        UpdateTrayLocalization();
        watch.Tick += (_, _) =>
        {
            if (phone?.Expired == true) StopPhone();
            // Only dismiss an actively staged manual confirmation preview if the user switches away.
            // Silently refresh target instead of flashing an annoying "Window changed" error!
            if (!settings.IsVisible && !autonomousRunning && review != null && target != null && !target.CurrentOrPanel(handle))
            {
                target = FrontWindow.TopExternal();
                ResetForTargetChange();
            }
            else if (review?.Expired == true) Cancel("Preview expired.");
            else if (review != null) UpdateRemaining(review);
            else if (correction.IsRunning && correction.Elapsed >= TimeSpan.FromSeconds(5))
                FinishCorrection();
        };
        Activated += (_, _) =>
        {
            if (Surface.IsVisible) Input.Focus();
        };
        DpiChanged += (_, _) =>
        {
            if (dpiRepositionQueued) return;
            dpiRepositionQueued = true;
            Dispatcher.InvokeAsync(() =>
            {
                dpiRepositionQueued = false;
                if (IsVisible && !executing) Position(lastPositionAvoid);
            }, DispatcherPriority.Loaded);
        };
    }

    internal static string SafeTrayText(string raw)
    {
        if (string.IsNullOrEmpty(raw)) return "BlinkDive";
        return raw.Length <= 63 ? raw : raw[..62] + "…";
    }

    private void UpdateTrayLocalization()
    {
        int lang = settings.SelectedAppLanguage;
        trayShowItem.Text = AppUiLocale.T(lang, $"Show BlinkDive ({shortcut})", $"顯示 BlinkDive（{shortcut}）", $"显示 BlinkDive（{shortcut}）");
        traySettingsItem.Text = AppUiLocale.T(lang, "Settings…", "設定…", "设置…");
        trayUpdateItem.Text = AppUiLocale.T(lang, "Check for updates…", "檢查更新…", "检查更新…");
        trayStopItem.Text = AppUiLocale.T(lang, "Stop", "停止", "停止");
        trayQuitItem.Text = AppUiLocale.T(lang, "Quit BlinkDive", "結束 BlinkDive", "退出 BlinkDive");
        tray.Text = SafeTrayText($"BlinkDive · {shortcut}");
    }

    private void OnSetupGuideCompleted()
    {
        settings.ReloadAfterSetupGuide();
        string savedSpec = Preferences.ReadString("ShortcutBinding");
        if (ShortcutConfig.TryParse(savedSpec, Preferences.ReadString("ShortcutBindingSource"), out var parsed) && parsed != null)
        {
            ApplyShortcutChange(parsed);
        }
        else
        {
            UpdateTrayLocalization();
        }
        RestoreDeferredConnections();
        ApplyCustomizationToBarAndHud();
        ScheduleLaunchUpdateCheck();
    }

    internal void QuitApplication()
    {
        quitting = true;
        try { updateWindow?.Close(); } catch (Exception) { }
        Close();
        if (Application.Current != null && Application.Current.ShutdownMode == ShutdownMode.OnExplicitShutdown)
            Application.Current.Shutdown();
    }

    internal void ForceClose() => QuitApplication();

    protected override void OnClosing(CancelEventArgs e)
    {
        if (!quitting)
        {
            // Like OpenAI Skydive, closing the window minimizes BlinkDive to the system tray.
            // Only right-clicking the tray icon (or Settings -> Quit) exits.
            e.Cancel = true;
            Dismiss();
            return;
        }
        base.OnClosing(e);
    }

    private ShortcutBinding LoadInitialShortcut()
    {
        string saved = Preferences.ReadString("ShortcutBinding");
        string source = Preferences.ReadString("ShortcutBindingSource");
        if (ShortcutConfig.TryParse(saved, string.IsNullOrWhiteSpace(source) ? "custom" : source, out var parsed) && parsed != null)
            return parsed;
        return ShortcutBinding.BlinkDiveDefault;
    }

    private bool RegisterBinding(ShortcutBinding binding)
    {
        if (handle == nint.Zero || binding.VirtualKey is not { } vk || !binding.IsValid) return false;
        Native.UnregisterHotKey(handle, 1);
        return Native.RegisterHotKey(handle, 1, binding.Win32Modifiers, vk);
    }

    private (bool Ok, string Message) ApplyShortcutChange(ShortcutBinding candidate)
    {
        int lang = settings.SelectedAppLanguage;
        if (!candidate.IsValid)
        {
            return (false, AppUiLocale.T(
                lang,
                "Choose a modifier (Ctrl/Alt/Shift/Win) plus a valid key.",
                "請選擇修飾鍵（Ctrl/Alt/Shift/Win）搭配有效按鍵。",
                "请选择修饰键（Ctrl/Alt/Shift/Win）搭配有效按键。"));
        }

        if (handle != nint.Zero && !RegisterBinding(candidate))
        {
            // Restore previous working binding so the user is never stranded.
            RegisterBinding(activeShortcut);
            return (false, AppUiLocale.T(
                lang,
                $"{candidate.Format()} is already used by another app (such as ChatGPT). Keeping {shortcut}.",
                $"{candidate.Format()} 已被其他應用程式（例如 ChatGPT）佔用，仍保留 {shortcut}。",
                $"{candidate.Format()} 已被其他应用（例如 ChatGPT）占用，仍保留 {shortcut}。"));
        }

        activeShortcut = candidate;
        shortcut = candidate.Format(spaced: false);
        settings.SaveString("ShortcutBinding", candidate.Serialize());
        settings.SaveString("ShortcutBindingSource", candidate.Source);
        settings.ShortcutHint.Text = settings.Shortcut = $"{shortcut} to show   ·   Esc twice to stop   ·   F11 full screen";
        settings.UpdateShortcutDisplay(candidate);
        CloseButton.ToolTip = AppUiLocale.T(lang, $"Hide to tray ({shortcut})", $"縮小至系統匣（{shortcut}）", $"最小化到托盘（{shortcut}）");
        UpdateTrayLocalization();
        RefreshDiagnostics();
        return (true, AppUiLocale.T(
            lang,
            $"Shortcut updated to {candidate.Format()}.",
            $"已將快捷鍵更新為 {candidate.Format()}。",
            $"已将快捷键更新为 {candidate.Format()}。"));
    }

    private static void ApplyLaunchAtLogin(bool enabled)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKeyPath, writable: true);
            if (key == null) return;
            if (enabled)
            {
                string? exe = Environment.ProcessPath;
                if (!string.IsNullOrWhiteSpace(exe))
                    key.SetValue("BlinkDive", $"\"{exe}\"");
            }
            else
            {
                key.DeleteValue("BlinkDive", throwOnMissingValue: false);
            }
        }
        catch (Exception) { }
    }

    private void ScheduleLaunchUpdateCheck()
    {
        if (launchUpdateCheckScheduled) return;
        launchUpdateCheckScheduled = true;
        if (Preferences.Read("CheckUpdatesOnLaunch", 1) == 0) return;
        Dispatcher.InvokeAsync(async () =>
        {
            await Task.Delay(1200);
            if (!quitting) await CheckForUpdatesAsync(interactive: false);
        }, DispatcherPriority.Background);
    }

    private Task CheckForUpdatesInteractiveAsync() => CheckForUpdatesAsync(interactive: true);

    private async Task CheckForUpdatesAsync(bool interactive)
    {
        if (updateCheckInFlight) return;
        updateCheckInFlight = true;
        int lang = settings.SelectedAppLanguage;
        if (interactive)
            settings.SetUpdateStatus(AppUiLocale.T(lang, "Checking GitHub Releases…", "正在檢查 GitHub Releases…", "正在检查 GitHub Releases…"), busy: true);
        try
        {
            string? skipped = interactive ? null : Preferences.ReadString("SkippedUpdateVersion");
            var result = await UpdateChecker.CheckLatestAsync(skippedTag: skipped, forWindows: true);
            settings.SaveString("LastUpdateCheck", DateTimeOffset.UtcNow.ToString("O"));
            if (quitting) return;
            Dispatcher.Invoke(() =>
            {
                switch (result.Status)
                {
                    case UpdateCheckStatus.UpdateAvailable when result.Release != null:
                        settings.SetUpdateStatus(AppUiLocale.T(lang,
                            $"Update available: {result.Release.TagName}",
                            $"有可用更新：{result.Release.TagName}",
                            $"发现新版本：{result.Release.TagName}"));
                        OpenUpdateWindow(result.Release, result.CurrentVersion);
                        break;
                    case UpdateCheckStatus.Skipped when result.Release != null:
                        settings.SetUpdateStatus(AppUiLocale.T(lang,
                            $"Skipped {result.Release.TagName} (current v{result.CurrentVersion}).",
                            $"已略過 {result.Release.TagName}（目前 v{result.CurrentVersion}）。",
                            $"已跳过 {result.Release.TagName}（当前 v{result.CurrentVersion}）。"));
                        break;
                    case UpdateCheckStatus.UpToDate:
                        settings.SetUpdateStatus(AppUiLocale.T(lang,
                            $"Up to date (v{result.CurrentVersion}).",
                            $"已是最新版本（v{result.CurrentVersion}）。",
                            $"已是最新版本（v{result.CurrentVersion}）。"));
                        break;
                    case UpdateCheckStatus.Error:
                        settings.SetUpdateStatus(AppUiLocale.T(lang,
                            $"Could not check updates: {result.ErrorMessage}",
                            $"無法檢查更新：{result.ErrorMessage}",
                            $"无法检查更新：{result.ErrorMessage}"));
                        break;
                }
            });
        }
        finally
        {
            updateCheckInFlight = false;
        }
    }

    private void OpenUpdateWindow(ReleaseInfo release, SemVer currentVersion)
    {
        if (updateWindow != null && updateWindow.IsVisible)
        {
            updateWindow.Activate();
            return;
        }
        updateWindow = new UpdateWindow(
            release,
            currentVersion,
            settings.SelectedAppLanguage,
            onSkipVersion: tag => settings.SaveString("SkippedUpdateVersion", tag),
            onQuitForInstall: QuitApplication);
        updateWindow.Closed += (_, _) => updateWindow = null;
        updateWindow.Show();
        updateWindow.Activate();
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        handle = new WindowInteropHelper(this).Handle;
        HwndSource.FromHwnd(handle).AddHook(Messages);
        activeShortcut = LoadInitialShortcut();
        if (RegisterBinding(activeShortcut))
        {
            shortcut = activeShortcut.Format(spaced: false);
        }
        else if (RegisterBinding(ShortcutBinding.BlinkDiveDefault))
        {
            activeShortcut = ShortcutBinding.BlinkDiveDefault;
            shortcut = activeShortcut.Format(spaced: false);
        }
        else if (Native.RegisterHotKey(handle, 1, 0x4003, 0x42))
        {
            activeShortcut = new ShortcutBinding(ShortcutModifiers.Ctrl | ShortcutModifiers.Alt, "B", "fallback");
            shortcut = "Ctrl+Alt+B";
        }
        else
        {
            shortcut = "Tray icon";
        }
        settings.ShortcutHint.Text = settings.Shortcut = $"{shortcut} to show   ·   Esc twice to stop   ·   F11 full screen";
        settings.UpdateShortcutDisplay(activeShortcut);
        CloseButton.ToolTip = AppUiLocale.T(settings.SelectedAppLanguage, $"Hide to tray ({shortcut})", $"縮小至系統匣（{shortcut}）", $"最小化到托盘（{shortcut}）");
        UpdateTrayLocalization();
        var overlay = new WindowInteropHelper(ring).EnsureHandle();
        Native.SetWindowLongPtrW(overlay, -20, Native.GetWindowLongPtrW(overlay, -20) | 0x08000020);
        watch.Start();
        UserTakeover.Install();
        UserTakeover.Progress = text => Dispatcher.InvokeAsync(() =>
        {
            if (text == "Paused") return;
            lastActingLabel = text;
            if (executing || desktopHud.IsVisible)
                ShowHudActing(text, settings.Animate);
        });
        UserTakeover.StateChanged = state => Dispatcher.InvokeAsync(() =>
        {
            nint monTarget = target?.Handle ?? handle;
            switch (state)
            {
                case ControlSessionState.Active:
                    controlHintTimer.Stop();
                    screenEdgeGlow.ShowActive(monTarget, settings.Animate);
                    break;
                case ControlSessionState.Paused:
                    controlHintTimer.Stop();
                    agentOverlay.HideCursor();
                    screenEdgeGlow.ShowPaused(monTarget, settings.Animate);
                    desktopHud.ShowPaused(PauseKeyConfig.PausedHint(settings.SelectedAppLanguage), settings.Animate);
                    break;
                case ControlSessionState.Idle:
                    controlHintTimer.Stop();
                    agentOverlay.HideCursor();
                    screenEdgeGlow.HideGlow(settings.Animate);
                    break;
            }
        });
        UserTakeover.UserMovedWhileActive = () => Dispatcher.InvokeAsync(() =>
        {
            if (UserTakeover.State != ControlSessionState.Active) return;
            string hint = PauseKeyConfig.ControllingHint(settings.SelectedAppLanguage, UserTakeover.CurrentPauseKey());
            desktopHud.ShowControlHint(hint, settings.Animate);
            controlHintTimer.Stop();
            controlHintTimer.Start();
        });
        UserTakeover.ExitRequested = () => Dispatcher.InvokeAsync(() =>
        {
            Cancel("Stopped.");
        });
        Position();
        Report("");
    }

    protected override void OnClosed(EventArgs e)
    {
        watch.Stop();
        controlHintTimer.Stop();
        try { showWait?.Unregister(null); } catch (Exception) { }
        try { showEvent?.Dispose(); } catch (Exception) { }
        // Quit can come from the tray while the panel is hidden during a review.
        executing = false;
        UserTakeover.End();
        UserTakeover.Uninstall();
        SystemCursorGuard.Restore();
        Native.UnregisterHotKey(handle, 2);
        Cancel();
        StopInstaBoxTunnel();
        Disconnect(clearSavedKey: false);
        Native.UnregisterHotKey(handle, 1);
        settings.Shutdown();
        var icon = tray.Icon;
        tray.Dispose();
        icon?.Dispose();
        LocalWhisperAsr.Shutdown();
        agentOverlay.Close();
        screenEdgeGlow.Close();
        desktopHud.Close();
        ring.Close();
        base.OnClosed(e);
    }

    private nint Messages(nint hwnd, int msg, nint id, nint data, ref bool handled)
    {
        if (msg == 0x312)
        {
            handled = true;
            if (id == 1)
            {
                if (isRecordingShortcut) return 0;
                if (executing || running != null || streamingWorkerRunning || liveMic != null)
                    ShowBarDuringRun();
                else Toggle();
            }
            else if (id == 2)
            {
                if (!ConsumeEscape(out bool doubleTap)) return 0;
                if (doubleTap) Cancel("Stopped.");
                else if (EscapeNeedsSecondPress()) PromptEscapeAgain();
            }
            else Cancel("Stopped.");
        }
        return 0;
    }

    // UI Automation and Win32 both use physical pixels, including negative monitor origins.
    internal static Point? OverlayPosition(Rect area, Size size, Rect avoid)
    {
        double right = area.Right - size.Width;
        double bottom = area.Bottom - size.Height;
        double center = Math.Floor((area.Left + right) / 2);
        double middle = Math.Floor((area.Top + bottom) / 2);
        Point[] candidates = [
            new(center, area.Top), new(center, bottom),
            new(right, middle), new(area.Left, middle),
            new(right, area.Top), new(area.Left, area.Top),
            new(right, bottom), new(area.Left, bottom)
        ];
        foreach (var point in candidates)
        {
            var bounds = new Rect(point, size);
            if (area.Contains(bounds) && !bounds.IntersectsWith(avoid)) return point;
        }
        return null;
    }

    internal static Point DefaultOverlayPosition(Rect area, Size size, double topInset)
    {
        double maximumOffsetX = Math.Max(0, area.Width - size.Width);
        double maximumOffsetY = Math.Max(0, area.Height - size.Height);
        return new Point(area.Left + Math.Floor(maximumOffsetX / 2),
            area.Top + Math.Floor(Math.Clamp(topInset, 0, maximumOffsetY)));
    }

    private void BarDrag(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton != MouseButton.Left) return;
        for (DependencyObject? cur = e.OriginalSource as DependencyObject; cur != null; cur = VisualTreeHelper.GetParent(cur))
        {
            if (cur is TextBoxBase or ButtonBase or System.Windows.Controls.Primitives.Thumb)
                return;
        }
        try
        {
            DragMove();
            var screen = Forms.Screen.FromHandle(handle).WorkingArea;
            double centerPx;
            if (Native.GetWindowRect(handle, out var rect))
                centerPx = (rect.Left + rect.Right) / 2.0;
            else
            {
                var dpi = VisualTreeHelper.GetDpi(this);
                centerPx = (Left + ActualWidth / 2.0) * dpi.DpiScaleX;
            }
            double rel = (centerPx - screen.Left) / Math.Max(1.0, screen.Width);
            int snap = rel < 0.33 ? 1 : (rel > 0.67 ? 2 : 0); // 1=left, 0=center, 2=right
            settings.Save("BarSnapPosition", snap);
            Position();
        }
        catch (InvalidOperationException) { }
    }

    private void Position(Rect? avoid = null)
    {
        if (handle == nint.Zero) return;
        lastPositionAvoid = avoid;
        var screen = Forms.Screen.FromHandle(target?.Handle ?? handle).WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(this);
        MaxWidth = screen.Width / dpi.DpiScaleX;
        if (avoid != null) UpdateLayout();
        var area = new Rect(screen.Left, screen.Top, screen.Width, screen.Height);
        var size = new Size(Math.Ceiling(Math.Min(Width, MaxWidth) * dpi.DpiScaleX),
            Math.Ceiling(ActualHeight * dpi.DpiScaleY));
        var preferred = avoid.HasValue ? OverlayPosition(area, size, avoid.Value) : null;
        double topInset = 8 * dpi.DpiScaleY;
        Point snapped;
        int snap = Preferences.Read("BarSnapPosition", 0);
        if (snap == 1)
            snapped = new Point(area.Left + Math.Floor(12 * dpi.DpiScaleX), area.Top + Math.Floor(topInset));
        else if (snap == 2)
            snapped = new Point(area.Right - size.Width - Math.Floor(12 * dpi.DpiScaleX), area.Top + Math.Floor(topInset));
        else
            snapped = DefaultOverlayPosition(area, size, topInset);
        var point = preferred ?? snapped;
        // Global monitor offsets are physical pixels, not WPF DIPs. Only
        // the window's own dimensions and insets use its local DPI scale.
        Native.SetWindowPos(handle, 0, (int)point.X, (int)point.Y, 0, 0, 0x15);
    }

    private void Highlight(Target? label, string? caption = null, bool guide = false)
    {
        if (label == null)
        {
            highlighted = null;
            ring.Hide();
            agentOverlay.HideAll();
            return;
        }
        if (highlighted == label.Box && caption == null) return;
        highlighted = label.Box;
        ring.Hide();
        agentOverlay.ShowTarget(
            label.Box,
            caption ?? (guide ? $"Guide · {label.Name}" : label.Name),
            guideMode: guide,
            animate: settings.Animate,
            hideAfterMs: 0);
    }

    private void Toggle()
    {
        if (IsVisible && IsActive) Dismiss();
        else if (executing || running != null || streamingWorkerRunning || liveMic != null)
            ShowBarDuringRun();
        else Present();
    }

    // Showing the command bar during an open-mic run must not cancel the action.
    private void ShowBarDuringRun()
    {
        CloseSettings();
        barPinnedDuringRun = true;
        Surface.Visibility = OptionsButton.Visibility = Actions.Visibility = Visibility.Visible;
        UpdateActions();
        Show();
        settings.Reveal(Surface);
        Position();
        Activate();
        Input.Focus();
    }

    private void ResetForTargetChange(string message = "")
    {
        ForgetAnswer();
        // A preview belongs to one window. An unconfirmed offer can be previewed again.
        Cancel(message, phoneReceipt?.Status == CommandStatus.Pending ? null : CommandStatus.Cancelled);
    }

    private void Present()
    {
        ResetForTargetChange();
        CloseSettings();
        if (Native.GetForegroundWindow() != handle) target = FrontWindow.TopExternal();
        screenEdgeGlow.ShowStartupPulse(target?.Handle ?? handle, settings.Animate);
        Show();
        settings.Reveal(Surface);
        Position();
        Activate();
        Input.Focus();
        Input.SelectAll();
    }

    private void Dismiss(object? sender = null, RoutedEventArgs? e = null)
    {
        ForgetAnswer();
        Cancel();
        CloseSettings();
        Hide();
    }

    private void Stop(object sender, RoutedEventArgs e) => Cancel("Stopped.");

    // The focused bar and the global Esc hotkey can both see one key press.
    // Count that press once, then treat a second press within a second as stop.
    private void ResetEscapePairing()
    {
        lastEscapeTimestamp = 0;
        Interlocked.Increment(ref escapeWatch);
        Volatile.Write(ref escapePress, 0);
    }

    // Open-mic agent work sets streamingWorkerRunning without always going
    // through the typed-command path, so Esc still needs the second press.
    private bool EscapeNeedsSecondPress() =>
        executing || streamingWorkerRunning || running != null || review != null || listener != null
        || speaker != null || gemini != null || remoteRecorder != null || winRtSpeech != null
        || voiceWork != null;

    private void ArmStreamingControls()
    {
        ResetEscapePairing();
        Native.UnregisterHotKey(handle, 2);
        if (!Native.RegisterHotKey(handle, 2, 0x4000, 0x1B))
            throw new InvalidOperationException("Escape is unavailable. Close the conflicting shortcut.");
        executing = true;
        autonomousRunning = true;
        holdEscapePrompt = false;
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
    }

    private void DisarmStreamingControls()
    {
        if (!executing) return;
        executing = false;
        autonomousRunning = false;
        holdEscapePrompt = false;
        UserTakeover.End();
        Native.UnregisterHotKey(handle, 2);
    }

    private bool ConsumeEscape(out bool doubleTap)
    {
        long now = Stopwatch.GetTimestamp();
        doubleTap = false;
        // The bar and the global hotkey can both deliver the same physical press.
        // Ignore that duplicate while this press is still held. A later press counts
        // even when it arrives within 80 ms, once the key has been released.
        if (Volatile.Read(ref escapePress) != 0 &&
            (Native.GetAsyncKeyState(0x1B) < 0 ||
             Stopwatch.GetElapsedTime(lastEscapeTimestamp, now) < TimeSpan.FromMilliseconds(25)))
            return false;
        Volatile.Write(ref escapePress, 1);
        WatchEscapeRelease();
        doubleTap = lastEscapeTimestamp != 0 &&
            Stopwatch.GetElapsedTime(lastEscapeTimestamp, now) < TimeSpan.FromSeconds(1);
        lastEscapeTimestamp = now;
        return true;
    }

    private void WatchEscapeRelease()
    {
        int generation = Interlocked.Increment(ref escapeWatch);
        _ = Task.Run(async () =>
        {
            while (generation == Volatile.Read(ref escapeWatch) && Native.GetAsyncKeyState(0x1B) < 0)
                await Task.Delay(5);
            if (generation == Volatile.Read(ref escapeWatch))
                Volatile.Write(ref escapePress, 0);
        });
    }

    private void PromptEscapeAgain()
    {
        const string prompt = "Press Esc again to stop.";
        holdEscapePrompt = true;
        if (desktopHud.IsVisible || executing)
            desktopHud.ShowActing(prompt, settings.Animate);
        else
            Report(prompt);
    }

    private void ShowHudActing(string text, bool animate)
    {
        if (UserTakeover.Paused || controlHintTimer.IsEnabled) return;
        if (holdEscapePrompt && text != "Press Esc again to stop." && text != "Stopped.") return;
        desktopHud.ShowActing(text, animate);
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (e.IsRepeat && (e.Key is Key.Return or Key.Escape ||
            Keyboard.Modifiers == ModifierKeys.Control && e.Key is Key.D or Key.OemComma))
        {
            e.Handled = true;
            return;
        }
        if (e.Key == Key.Escape)
        {
            if (!ConsumeEscape(out bool doubleTap))
            {
                e.Handled = true;
                return;
            }
            if (doubleTap)
            {
                Cancel("Stopped.");
                Hide();
            }
            else if (EscapeNeedsSecondPress())
            {
                PromptEscapeAgain();
            }
            else Dismiss();
        }
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.OemComma) OpenSettings();
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.D) Dictate(sender, e);
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.Return) Execute(sender, e);
        else if (e.Key == Key.Return && Input.IsKeyboardFocused) Preview(sender, e);
        else return;
        e.Handled = true;
    }

    private void Edited(object sender, System.Windows.Controls.TextChangedEventArgs e)
    {
        Hint.Visibility = Input.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (filling)
        {
            UpdateActions();
            return;
        }
        if (Input.Text.Length == 0) requireInputReview = false;
        // A local edit replaces the offered command. Retain the user's new text.
        FinishPhoneCommand(CommandStatus.Cancelled);
        Cancel();
        CloseSettings();
    }

    private void Fill(string text, bool requireReview = false, bool dictatedLocally = false)
    {
        localVoice.Replace(dictatedLocally);
        requireInputReview = requireReview;
        filling = true;
        Input.Text = text;
        Input.CaretIndex = text.Length;
        filling = false;
    }

    private void ForgetAnswer()
    {
        previous = null;
        showConnectModelAction = false;
        AnswerCard.Visibility = Visibility.Collapsed;
        ConnectModelFromAnswer.Visibility = Visibility.Collapsed;
        FollowUpButton.Visibility = Visibility.Visible;
        AnswerText.Clear();
    }

    private void OpenModelsSettings(object sender, RoutedEventArgs e) => OpenSettings(tabIndex: 2);

    private void ShowAssistantReply(string userInput, string reply, bool offlinePrompt = false, bool fromVoice = false)
    {
        // When replying to a spoken turn OR while the always-open live mic is running, show the reply
        // cleanly inside the dedicated floating card underneath the pill (never mixing in a separate Bar window!).
        if (fromVoice || liveMic != null)
        {
            if (IsVisible) Hide();
            desktopHud.ShowListening(liveMic != null ? "Listening…" : "BlinkDive", settings.Animate, subtitle: reply, streamSubtitle: true);
            if (settings.Speak.IsChecked == true && !offlinePrompt)
                SpeakAnswer(reply, resumeVoiceAfter: fromVoice && (handsFreeLoop || liveMic != null));
            else if (fromVoice && handsFreeLoop && liveMic == null)
                ScheduleNextVoiceTurn(sender: voiceSender ?? this, e: voiceArgs ?? new RoutedEventArgs());
            return;
        }
        AnswerHeading.Text = offlinePrompt ? "BlinkDive" : (model != null ? model.Name : "BlinkDive");
        previous = new Exchange(userInput, reply);
        conversationMemory.Add("user", userInput);
        conversationMemory.Add("assistant", reply);
        showConnectModelAction = offlinePrompt;
        FollowUpButton.Visibility = offlinePrompt ? Visibility.Collapsed : Visibility.Visible;
        ConnectModelFromAnswer.Visibility = offlinePrompt ? Visibility.Visible : Visibility.Collapsed;
        Fill("");
        Report("");
        if (!IsVisible) Show();
        UpdateLayout();
        Position();
        Activate();
        settings.Reveal(AnswerCard);
        Announce(AnswerText);
        if (settings.Speak.IsChecked == true && (!offlinePrompt || fromVoice))
            SpeakAnswer(reply, resumeVoiceAfter: fromVoice && (handsFreeLoop || liveMic != null));
        else if (fromVoice && liveMic != null)
            desktopHud.ShowListening("Listening…", settings.Animate);
        else if (fromVoice && handsFreeLoop)
            ScheduleNextVoiceTurn(sender: voiceSender ?? this, e: voiceArgs ?? new RoutedEventArgs());
    }

    private void FollowAnswer(object sender, RoutedEventArgs e)
    {
        if (previous == null || running != null || review != null) return;
        Cancel();
        Fill("Follow up ");
        Input.Focus();
        Input.CaretIndex = Input.Text.Length;
    }

    private void UpdateRemaining(Review pending)
    {
        var text = $"Ctrl+Enter  ·  {pending.RemainingSeconds}s";
        if (Remaining.Text != text) Remaining.Text = text;
    }

    private static string PreviewCaption(FrontWindow window)
    {
        try
        {
            using var app = Process.GetProcessById((int)window.Pid);
            return $"Preview  ·  {app.ProcessName}";
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            return "Preview in the current window";
        }
    }

    private static void Announce(UIElement element)
    {
        if (!AutomationPeer.ListenerExists(AutomationEvents.LiveRegionChanged)) return;
        UIElementAutomationPeer.CreatePeerForElement(element)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    private void Report(string message)
    {
        if (settings.IsVisible)
        {
            settings.ShowFeedback(message);
            return;
        }
        if (Surface.Visibility == Visibility.Collapsed || Live.Visibility == Visibility.Visible || desktopHud.IsVisible)
        {
            // During hands-free continuous voice or an always-open live mic, NEVER flash the white
            // CommandBar open between steps or when switching back to Listening!
            bool stayInPill = !barPinnedDuringRun && (handsFreeLoop || liveMic != null) && message != "Stopped." && review == null && previous == null && !showConnectModelAction;
            if (stayInPill)
            {
                Surface.Visibility = Visibility.Collapsed;
                if (message.Length > 0)
                    ShowHudActing(message.Length > 34 ? message[..34] + "…" : message, settings.Animate);
                UpdateActions();
                return;
            }
            Live.Reset();
            Live.Visibility = Visibility.Collapsed;
            if (message == "Stopped.") desktopHud.ShowStopped(settings.Animate);
            else desktopHud.HideHud();
            agentOverlay.HideAll();
            Surface.Visibility = Visibility.Visible;
            if (IsActive) Input.Focus();
        }
        Status.Text = message;
        MessageScroll.ScrollToTop();
        PreviewHint.Visibility = review == null ? Visibility.Collapsed : Visibility.Visible;
        if (review != null)
        {
            PreviewTarget.Text = PreviewCaption(review.Window);
            UpdateRemaining(review);
        }
        bool showAnswer = previous != null && review == null && message.Length == 0;
        AnswerCard.Visibility = showAnswer ? Visibility.Visible : Visibility.Collapsed;
        if (showAnswer && AnswerText.Text != previous!.Answer)
        {
            AnswerText.Text = previous.Answer;
            AnswerText.ScrollToHome();
        }
        // Only collapse a verbatim preview when the full command fits beside Confirm.
        bool inline = false;
        if (review != null && message == Input.Text)
        {
            var label = new System.Windows.Controls.TextBlock
            {
                Text = message, FontFamily = Input.FontFamily, FontSize = Input.FontSize
            };
            label.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            inline = label.DesiredSize.Width <= Math.Min(Width, MaxWidth) - 252;
        }
        InlineConfirm.Visibility = inline ? Visibility.Visible : Visibility.Collapsed;
        Details.Visibility = message.Length == 0 || inline ? Visibility.Collapsed : Visibility.Visible;
        Confirm.Visibility = review != null && !inline ? Visibility.Visible : Visibility.Collapsed;
        ConnectModelBtn.Visibility = !showAnswer && showConnectModelAction && review == null && !inline && message.Length > 0
            ? Visibility.Visible : Visibility.Collapsed;
        UpdateActions();
        if (inline) Announce(PreviewTarget);
        else if (message.Length != 0) Announce(Status);
    }

    private void UpdateActions()
    {
        bool active = running != null || review != null || listener != null || winRtSpeech != null || remoteRecorder != null || liveMic != null || streamingWorkerRunning || speaker != null || gemini != null || voiceWork != null;
        bool empty = string.IsNullOrWhiteSpace(Input.Text);
        Voice.Visibility = active ? Visibility.Collapsed : Visibility.Visible;
        Submit.Visibility = !active && !empty ? Visibility.Visible : Visibility.Collapsed;
        Halt.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
        CloseButton.Visibility = !active && empty ? Visibility.Visible : Visibility.Collapsed;
    }

    private void ShowActivity(string text, bool microphone = false)
    {
        AnswerCard.Visibility = Visibility.Collapsed;
        if (!barPinnedDuringRun)
            Surface.Visibility = OptionsButton.Visibility = Actions.Visibility = Visibility.Collapsed;
        Live.Visibility = Visibility.Collapsed;
        if (microphone) desktopHud.ShowListening(text, settings.Animate);
        else ShowHudActing(text, settings.Animate);
        Announce(desktopHud.Live.Label);
        if (desktopHud.IsVisible && desktopHud.Live.StopButton.IsVisible)
            desktopHud.Live.StopButton.Focus();
    }

    // A status overlay must never hide duplicate labels from UIA or OCR.
    private void ShowBeside(FrontWindow window, string text)
    {
        var screen = Forms.Screen.FromHandle(window.Handle).WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(this);
        Live.Visibility = Visibility.Visible;
        Live.Measure(new Size(Width, double.PositiveInfinity));
        double height = Math.Ceiling(Live.DesiredSize.Height * dpi.DpiScaleY);
        Live.Visibility = Visibility.Collapsed;
        var area = new Rect(screen.Left, screen.Top, screen.Width, screen.Height);
        var size = new Size(Math.Ceiling(Width * dpi.DpiScaleX), height);
        if (OverlayPosition(area, size, window.Bounds) is not Point point) return;
        ShowActivity(text);
        Left = point.X / dpi.DpiScaleX;
        Top = point.Y / dpi.DpiScaleY;
        ShowActivated = false;
        Show();
        ShowActivated = true;
        // Recheck physical bounds after a possible monitor DPI transition.
        UpdateLayout();
        if (!Native.GetWindowRect(handle, out var bounds)) { Hide(); return; }
        var actual = new Rect(new Point(bounds.Left, bounds.Top), new Point(bounds.Right, bounds.Bottom));
        if (!area.Contains(actual) || actual.IntersectsWith(window.Bounds)) Hide();
    }

    private void StopRecognizer()
    {
        correction.Reset();
        backgroundEar = false;
        var oldRemote = remoteRecorder;
        remoteRecorder = null;
        oldRemote?.Dispose();
        var oldWinRt = winRtSpeech;
        winRtSpeech = null;
        oldWinRt?.Dispose();
        var old = listener;
        listener = null; // Queued speech events must see the old session as retired.
        if (old == null) return;
        try { old.RecognizeAsyncCancel(); }
        catch (InvalidOperationException) { /* Already completed. */ }
        finally { old.Dispose(); }
    }

    private void StopGemini()
    {
        var old = gemini;
        gemini = null;
        old?.Dispose();
    }

    private void Cancel(string message = "", CommandStatus? outcome = CommandStatus.Cancelled, bool keepVoice = false)
    {
        if (!keepVoice && (message == "Stopped." || outcome == CommandStatus.Cancelled))
        {
            conversationMemory.PendingQuestion = null;
            StopHandsFreeLoop();
        }
        if (outcome == CommandStatus.Cancelled && (running != null || review != null))
            LocalTiming.Set(activeTiming ?? review?.Timing, TimingStage.Stopped);
        if (!keepVoice) activeTiming = null;
        localVoice.Replace(false);
        if (outcome.HasValue && phoneReceipt != null)
        {
            FinishPhoneCommand(outcome.Value);
            Fill("");
        }
        bool reposition = executing || highlighted != null;
        holdEscapePrompt = false;
        autonomousRunning = false;
        barPinnedDuringRun = false;
        var work = running;
        running = null;
        work?.Cancel();
        if (!keepVoice)
        {
            var voice = voiceWork;
            voiceWork = null;
            voice?.Cancel();
            earlyStartedText = null;
            earlyStableText = "";
            earlyStableCount = 0;
        }
        review = null;
        Highlight(null);
        if (!keepVoice) StopRecognizer();
        barge.Reset();
        if (!keepVoice) StopGemini();
        var spoken = speaker;
        speaker = null;
        spoken?.SpeakAsyncCancelAll();
        spoken?.Dispose();
        if (executing)
        {
            executing = false;
            UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
            if (!IsVisible && target?.CurrentOrPanel(handle) == true)
            {
                ShowActivated = false;
                Show();
                ShowActivated = true;
            }
            else if (target?.CurrentOrPanel(handle) == false) Hide();
        }
        else if (UserTakeover.State != ControlSessionState.Idle)
        {
            UserTakeover.End();
        }
        if (!keepVoice) Report(message);
        else if (message.Length > 0) Report(message);
        if (reposition && IsVisible) Position();
    }

    private string? SelectedAsrLanguageCode() => settings.SpeechLanguage.SelectedIndex switch
    {
        1 => "en",
        2 => "zh",
        _ => null
    };

    private System.Globalization.CultureInfo ResolveSapiCulture()
    {
        var installed = SpeechRecognitionEngine.InstalledRecognizers();
        int pref = settings.SpeechLanguage.SelectedIndex;
        if (pref == 2)
        {
            var zh = installed.FirstOrDefault(r => r.Culture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase));
            if (zh != null) return zh.Culture;
        }
        else if (pref == 0)
        {
            string ui = System.Globalization.CultureInfo.CurrentUICulture.Name;
            var exact = installed.FirstOrDefault(r => r.Culture.Name.Equals(ui, StringComparison.OrdinalIgnoreCase))
                ?? installed.FirstOrDefault(r => r.Culture.TwoLetterISOLanguageName.Equals(System.Globalization.CultureInfo.CurrentUICulture.TwoLetterISOLanguageName, StringComparison.OrdinalIgnoreCase));
            if (exact != null) return exact.Culture;
        }
        return installed.FirstOrDefault(r => r.Culture.Name.StartsWith("en", StringComparison.OrdinalIgnoreCase))?.Culture
            ?? System.Globalization.CultureInfo.GetCultureInfo("en-US");
    }

    private void StopHandsFreeLoop()
    {
        handsFreeLoop = false;
        handsFreeEmptyCount = 0;
        var cts = handsFreeCts;
        handsFreeCts = null;
        cts?.Cancel();
        cts?.Dispose();
        StopLiveMic();
        StopStreamingQueue();
    }

    private void StopLiveMic()
    {
        var mic = liveMic;
        liveMic = null;
        liveVoiceConfig = null;
        liveMicPartialBusy = 0;
        liveMicFinalBusy = 0;
        liveLastPartialText = "";
        liveLastCorrectionText = "";
        mic?.Dispose();
    }

    private void CancelInFlightStepOnly()
    {
        streamingClauseQueue.Clear();
        var scts = streamingWorkerCts;
        streamingWorkerCts = null;
        scts?.Cancel();
        scts?.Dispose();
        streamingWorkerRunning = false;
        holdEscapePrompt = false;

        var activeRun = running;
        running = null;
        activeRun?.Cancel();
        autonomousRunning = false;
        if (executing)
        {
            executing = false;
            UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
        }
    }

    private void StopStreamingQueue()
    {
        streamingClauseQueue.Clear();
        dispatchedClauseCores.Clear();
        var scts = streamingWorkerCts;
        streamingWorkerCts = null;
        scts?.Cancel();
        scts?.Dispose();
        streamingWorkerRunning = false;
    }

    private void ScheduleNextVoiceTurn(object sender, RoutedEventArgs e, bool afterEmpty = false)
    {
        if (!handsFreeLoop || settings.ContinuousVoice.IsChecked != true || !IsLoaded || settings.IsVisible || review != null)
            return;
        if (afterEmpty)
        {
            handsFreeEmptyCount++;
            if (handsFreeEmptyCount >= 2)
            {
                StopHandsFreeLoop();
                Report("Listening paused. Press Ctrl+D to continue talking.");
                return;
            }
        }
        else
        {
            handsFreeEmptyCount = 0;
        }
        var oldCts = handsFreeCts;
        handsFreeCts = null;
        oldCts?.Cancel();
        oldCts?.Dispose();
        var nextCts = new CancellationTokenSource();
        var delayToken = nextCts.Token;
        handsFreeCts = nextCts;
        int delayMs = afterEmpty ? 550 : 380;
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(delayMs, delayToken).ConfigureAwait(false); }
            catch (OperationCanceledException) { return; }
            await Dispatcher.InvokeAsync(async () =>
            {
                if (handsFreeCts != nextCts || delayToken.IsCancellationRequested || !handsFreeLoop ||
                    settings.ContinuousVoice.IsChecked != true || !IsLoaded || settings.IsVisible ||
                    streamingWorkerRunning || running != null || review != null || remoteRecorder != null || winRtSpeech != null || listener != null || gemini != null || speaker != null)
                    return;
                await StartSingleVoiceTurnAsync(sender, e);
            });
        });
    }

    private async void Dictate(object sender, RoutedEventArgs e)
    {
        if (settings.LiveVoice.SelectedIndex == 1)
        {
            if (gemini != null) { StopHandsFreeLoop(); Cancel("Stopped."); return; }
            await StartGemini();
            return;
        }
        if (liveMic != null)
        {
            StopHandsFreeLoop();
            Cancel("Stopped.");
            return;
        }
        if (remoteRecorder != null)
        {
            remoteRecorder.StopAndSubmit();
            return;
        }
        if (winRtSpeech != null)
        {
            StopHandsFreeLoop();
            winRtSpeech.Stop();
            return;
        }
        if (listener != null && !backgroundEar)
        {
            StopHandsFreeLoop();
            listener.RecognizeAsyncStop();
            return;
        }
        handsFreeLoop = settings.ContinuousVoice.IsChecked == true;
        handsFreeEmptyCount = 0;
        if (handsFreeLoop && CanUseAlwaysOpenMic())
        {
            StartAlwaysOpenMicSession(sender, e);
            return;
        }
        await StartSingleVoiceTurnAsync(sender, e);
    }

    private bool CanUseAlwaysOpenMic() =>
        settings.LiveVoice.SelectedIndex == 2 ||
        RemoteAsr.ResolveCustomAsr(ResolveAsrUrl()) != null ||
        LocalWhisperAsr.HasReadyModel();

    private void StartAlwaysOpenMicSession(object sender, RoutedEventArgs e)
    {
        CloseSettings();
        CancelInFlightStepOnly();
        StopLiveMic();
        voiceSender = sender;
        voiceArgs = e;
        voiceFromRemote = true;
        dispatchedClauseCores.Clear();
        streamingClauseQueue.Clear();
        earlyStartedText = null;
        earlyStableText = "";
        earlyStableCount = 0;

        LiveMicStream? mic = null;
        mic = new LiveMicStream(
            onLevel: level => Dispatcher.InvokeAsync(() =>
            {
                if (liveMic == mic) desktopHud.Sample(level);
            }),
            onPartialPcm: pcm => _ = HandleLivePartialPcmAsync(mic!, pcm),
            onSegmentFinalized: pcm => _ = HandleLiveFinalPcmAsync(mic!, pcm, sender, e),
            onError: msg => Dispatcher.InvokeAsync(() =>
            {
                if (liveMic != mic) return;
                StopLiveMic();
                Report(msg);
            }));
        liveVoiceConfig = new VoiceRuntimeConfig(
            settings.LiveVoice.SelectedIndex,
            Math.Clamp(settings.WhisperModelTier.SelectedIndex, 0, LocalWhisperAsr.Models.Length - 1),
            settings.SpeechLanguage.SelectedIndex,
            ResolveAsrUrl(),
            SelectedAsrLanguageCode());
        liveMic = mic;
        mic.Start();
        ShowActivity("Listening…", microphone: true);
    }

    private sealed record VoiceRuntimeConfig(int LiveVoiceMode, int WhisperTier, int SpeechLanguageIndex, string? CustomAsrUrl, string? AsrLanguageCode);
    private volatile VoiceRuntimeConfig? liveVoiceConfig;
    private int liveMicFinalBusy;

    private async Task<string> TranscribeLiveSegmentAsync(byte[] pcm, bool isPartial, CancellationToken token)
    {
        var cfg = liveVoiceConfig ?? new VoiceRuntimeConfig(0, 0, 0, null, null);
        // Fast partial pass ALWAYS uses local tiny/base Whisper if present so live steering never stalls the network.
        if (isPartial)
        {
            if (!LocalWhisperAsr.HasReadyModel()) return "";
            int fastTier = LocalWhisperAsr.FastPartialTier();
            if (!LocalWhisperAsr.IsModelDownloaded(fastTier))
                fastTier = LocalWhisperAsr.FindAnyDownloadedModel()?.Index ?? 0;
            return await LocalWhisperAsr.TranscribePcm16Async(
                pcm, fastTier, cfg.SpeechLanguageIndex, null, token);
        }

        // Final pass uses the user's selected engine with seamless local Whisper fallback.
        if (cfg.LiveVoiceMode == 2 && ChatGPTAccount.HasCodexVoiceConsent())
        {
            var gpt = (model as ChatGPTAccount) ?? ChatGPTAccount.TryRestoreSaved();
            if (gpt != null)
            {
                try
                {
                    byte[] wav = RemoteAsr.WrapPcm16ToWav(pcm, 16000);
                    string text = await gpt.TranscribeWavAsync(wav, token);
                    StartupLog.Write("voice", $"codex_transcribe len={text.Length} preview={(text.Length > 40 ? text[..40] : text)}");
                    if (!string.IsNullOrWhiteSpace(text)) return text;
                }
                catch (Exception err)
                {
                    StartupLog.Write("voice", $"codex_transcribe_err={err.GetType().Name}: {err.Message}");
                }
                finally { if (gpt != model) gpt.Dispose(); }
            }
            else
            {
                StartupLog.Write("voice", "codex_transcribe_no_session");
            }
        }
        if (RemoteAsr.ResolveCustomAsr(cfg.CustomAsrUrl) is { } custom)
        {
            try
            {
                byte[] wav = RemoteAsr.WrapPcm16ToWav(pcm, 16000);
                var asr = new RemoteAsr(custom.Url, model: custom.Model, apiKey: custom.ApiKey, kind: custom.Kind, fallbackModel: custom.FallbackModel);
                string text = await asr.TranscribeWavAsync(wav, language: cfg.AsrLanguageCode, token);
                StartupLog.Write("voice", $"custom_asr len={text.Length}");
                if (!string.IsNullOrWhiteSpace(text)) return text;
            }
            catch (Exception err)
            {
                StartupLog.Write("voice", $"custom_asr_err={err.GetType().Name}: {err.Message}");
            }
        }
        if (LocalWhisperAsr.HasReadyModel())
        {
            int tier = cfg.WhisperTier;
            if (!LocalWhisperAsr.IsModelDownloaded(tier))
                tier = LocalWhisperAsr.FindAnyDownloadedModel()?.Index ?? 0;
            string text = await LocalWhisperAsr.TranscribePcm16Async(
                pcm, tier, cfg.SpeechLanguageIndex, null, token);
            StartupLog.Write("voice", $"local_whisper tier={tier} len={text.Length} preview={(text.Length > 40 ? text[..40] : text)}");
            return text;
        }
        return "";
    }

    private async Task HandleLivePartialPcmAsync(LiveMicStream mic, byte[] pcm)
    {
        if (liveMic != mic) return;
        // Skip partial pass while silence returned OR while finalizing a segment (prevents stealing EngineLock!).
        if (!mic.IsSpeechActive || Volatile.Read(ref liveMicFinalBusy) != 0) return;
        if (Interlocked.CompareExchange(ref liveMicPartialBusy, 1, 0) != 0) return;
        try
        {
            string partial = await TranscribeLiveSegmentAsync(pcm, isPartial: true, CancellationToken.None);
            if (string.IsNullOrWhiteSpace(partial) || liveMic != mic || Volatile.Read(ref liveMicFinalBusy) != 0) return;
            liveLastPartialText = partial;
            await Dispatcher.InvokeAsync(() =>
            {
                if (liveMic != mic) return;
                HandleLivePartialSpeech(partial);
            });
        }
        catch (Exception err)
        {
            StartupLog.Write("voice", $"partial_err={err.GetType().Name}: {err.Message}");
        }
        finally
        {
            Interlocked.Exchange(ref liveMicPartialBusy, 0);
        }
    }

    private void HandleLivePartialSpeech(string partial)
    {
        string trimmed = partial.Trim();
        if (trimmed.Length == 0) return;
        desktopHud.ClearSubtitle();
        if (!streamingWorkerRunning)
        {
            string shown = trimmed.Length > 36 ? "…" + trimmed[^35..] : trimmed;
            desktopHud.ShowListening(shown, settings.Animate);
        }

        // 1. Immediate stop / interrupt at ANY time — even mid-action!
        if (EarlyIntent.IsStop(trimmed))
        {
            Fill("");
            Cancel("Stopped.");
            return;
        }

        // A partial phrase is not a complete System One choice. Stop remains immediate.
        if (model is LayaModel) return;

        // 2. Human-like mid-flight CORRECTION: cancel ONLY the in-flight step, keep mic OPEN, pivot immediately!
        if (EarlyIntent.TryExtractCorrection(trimmed, out string replacement) &&
            !EarlyIntent.SameCommand(replacement, liveLastCorrectionText))
        {
            liveLastCorrectionText = replacement;
            conversationMemory.Add("user", $"[correction] {trimmed}");
            CancelInFlightStepOnly();
            dispatchedClauseCores.Clear();
            EnqueueStreamingClause(replacement, replacement);
            return;
        }

        // 3. Streaming speak-while-acting clauses — append to FIFO queue WITHOUT cancelling running step!
        var readyClauses = EarlyIntent.ExtractReadyClauses(trimmed, isFinal: false, dispatchedClauseCores, out string? tail);
        foreach (string exec in readyClauses)
            EnqueueStreamingClause(exec, exec);

        if (string.IsNullOrWhiteSpace(tail))
        {
            earlyStableCount = 0;
            return;
        }
        if (!EarlyIntent.IsActionableClause(tail, out string tailExec) ||
            EarlyIntent.IsClauseAlreadyDispatched(tail, dispatchedClauseCores))
        {
            earlyStableCount = 0;
            return;
        }
        if (EarlyIntent.SameCommand(tailExec, earlyStableText)) earlyStableCount++;
        else
        {
            earlyStableText = tailExec;
            earlyStableCount = 1;
        }
        int needed = EarlyIntent.TryBrowserShortcut(tail, out _, out _) ? 1 : 2;
        if (earlyStableCount < needed) return;
        EnqueueStreamingClause(tail, tailExec);
        earlyStableText = "";
        earlyStableCount = 0;
    }

    private async Task HandleLiveFinalPcmAsync(LiveMicStream mic, byte[] pcm, object sender, RoutedEventArgs e)
    {
        if (liveMic != mic) return;
        Interlocked.Increment(ref liveMicFinalBusy);
        await Dispatcher.InvokeAsync(() =>
        {
            if (liveMic == mic && !streamingWorkerRunning)
                ShowHudActing("Transcribing…", settings.Animate);
        });
        try
        {
            string transcript = await TranscribeLiveSegmentAsync(pcm, isPartial: false, CancellationToken.None);
            // Rescue live partial transcript if final pass returned empty (never silently drop user speech!).
            if (string.IsNullOrWhiteSpace(transcript) && !string.IsNullOrWhiteSpace(liveLastPartialText))
            {
                StartupLog.Write("voice", $"rescued_partial={liveLastPartialText}");
                transcript = liveLastPartialText;
            }
            if (liveMic != mic) return;
            await Dispatcher.InvokeAsync(() =>
            {
                if (liveMic != mic) return;
                HandleLiveFinalSpeech(transcript, sender, e);
            });
        }
        catch (Exception err)
        {
            StartupLog.Write("voice", $"final_err={err.GetType().Name}: {err.Message}");
            await Dispatcher.InvokeAsync(() =>
            {
                if (liveMic == mic)
                    desktopHud.ShowListening("Listening…", settings.Animate, subtitle: $"Voice error: {err.Message}");
            });
        }
        finally
        {
            Interlocked.Decrement(ref liveMicFinalBusy);
        }
    }

    private void HandleLiveFinalSpeech(string transcript, object sender, RoutedEventArgs e)
    {
        string spoken = (transcript ?? "").Trim();
        liveLastPartialText = "";
        liveLastCorrectionText = "";
        StartupLog.Write("voice", $"handle_final spoken=\"{(spoken.Length > 80 ? spoken[..80] : spoken)}\" model={model?.Name ?? "null"} dispatched={dispatchedClauseCores.Count}");
        if (spoken.Length == 0)
        {
            dispatchedClauseCores.Clear();
            if (!streamingWorkerRunning && liveMic != null)
                desktopHud.ShowListening("Listening…", settings.Animate);
            return;
        }
        if (EarlyIntent.IsStop(spoken))
        {
            Fill("");
            Cancel("Stopped.");
            return;
        }

        // If the agent just asked a clarifying question (e.g. "Product A or B?"),
        // seamlessly combine the user's answer with the original goal and RESUME the task!
        if (conversationMemory.PendingQuestion is { } pending)
        {
            conversationMemory.PendingQuestion = null;
            conversationMemory.Add("user", spoken);
            string resumedGoal = $"{pending.OriginalGoal}\n[Clarification — Assistant asked: {pending.Question} | User answered: {spoken}]";
            dispatchedClauseCores.Clear();
            if (model is LayaModel)
            {
                CancelInFlightStepOnly();
                _ = RunDesktopGoalWithOpenMicAsync(resumedGoal, "", "");
            }
            else EnqueueStreamingClause(resumedGoal, resumedGoal);
            return;
        }

        if (model is LayaModel)
        {
            CancelInFlightStepOnly();
            dispatchedClauseCores.Clear();
            if (EarlyIntent.TryExtractCorrection(spoken, out string revised)) spoken = revised;
            conversationMemory.Add("user", spoken);
            // Use the standard preview and confirmation path for explicit commands.
            if (IsDirectLayaCommand(spoken))
            {
                Fill(spoken, requireReview: false, dictatedLocally: true);
                StartPreview(sender, e, LocalTiming.Begin(), fromRemoteVoice: true, keepVoice: true);
            }
            else _ = RunDesktopGoalWithOpenMicAsync(spoken, "", "");
            return;
        }

        // Mid-flight correction arriving in the finalized segment
        if (EarlyIntent.TryExtractCorrection(spoken, out string replacement))
        {
            conversationMemory.Add("user", spoken);
            CancelInFlightStepOnly();
            dispatchedClauseCores.Clear();
            EnqueueStreamingClause(replacement, replacement);
            return;
        }

        conversationMemory.Add("user", spoken);

        // If clauses already started streaming while the user was speaking, enqueue ONLY remaining tail clauses!
        if (dispatchedClauseCores.Count > 0)
        {
            var remaining = EarlyIntent.ExtractReadyClauses(spoken, isFinal: true, dispatchedClauseCores, out _);
            foreach (string exec in remaining)
                EnqueueStreamingClause(exec, exec);
            dispatchedClauseCores.Clear();
            return;
        }

        // Multi-clause or instant browser shortcut -> FIFO queue directly (never closes mic!)
        var clauses = EarlyIntent.ExtractReadyClauses(spoken, isFinal: true, dispatchedClauseCores, out _);
        if (clauses.Count >= 2 || (clauses.Count == 1 && EarlyIntent.TryBrowserShortcut(clauses[0], out _, out _)))
        {
            foreach (string exec in clauses)
                EnqueueStreamingClause(exec, exec);
            dispatchedClauseCores.Clear();
            return;
        }

        // Route according to the ACTUAL active model (never silently hijack ChatGPT with a stale VisionUrl).
        if (TryResolveActiveVision(out string visionUrl, out string visionModel))
        {
            CancelInFlightStepOnly();
            _ = RunDesktopGoalWithOpenMicAsync(spoken, visionUrl, visionModel);
            return;
        }
        if (model is TextModel tm)
        {
            CancelInFlightStepOnly();
            _ = RunConversationalGoalWithOpenMicAsync(spoken, tm);
            return;
        }
        Fill(spoken, requireReview: false, dictatedLocally: true);
        StartPreview(sender, e, LocalTiming.Begin(), fromRemoteVoice: true, keepVoice: true);
    }

    internal static bool IsDirectLayaCommand(string text)
    {
        try
        {
            var command = Command.Parse(text);
            return command.Kind is Operation.Click or Operation.Type or Operation.Press or Operation.Launch
                or Operation.Scroll or Operation.Open or Operation.Follow ||
                command.Kind == Operation.Find && Command.StartsWithGuidance(text) ||
                DesktopAgent.TryParseCompositionalPlan(text) != null;
        }
        catch (InvalidOperationException) { return false; }
    }

    private async Task RunDesktopGoalWithOpenMicAsync(string goal, string visionUrl, string visionModel)
    {
        var cts = new CancellationTokenSource();
        streamingWorkerCts = cts;
        streamingWorkerRunning = true;
        desktopHud.ClearSubtitle();
        ShowHudActing("Working…", settings.Animate);
        try
        {
            ArmStreamingControls();
            IDesktopPlanner planner = model is LayaModel laya ? laya : new VisionPlanner(visionUrl, visionModel, ResolveVisionApiKey());
            var prior = conversationMemory.Snapshot().TakeLast(10).Select(t => $"{t.Role}: {t.Text}").ToArray();
            var result = await VisionAgentLoop.RunAsync(
                goal, planner, agentOverlay,
                guideMode: settings.GuideMode.IsChecked == true,
                getTargetWindow: () => target,
                setTargetWindow: w => target = w,
                progress: msg => Dispatcher.InvokeAsync(() =>
                {
                    if (streamingWorkerCts == cts) ShowHudActing(msg, settings.Animate);
                }),
                token: cts.Token,
                priorHistory: prior);
            if (cts.IsCancellationRequested) return;

            if (result.IsQuestion)
            {
                conversationMemory.PendingQuestion = new PendingQuestionState(goal, result.Message, result.Trace.ToArray());
                conversationMemory.Add("assistant", result.Message);
                desktopHud.ShowListening("Waiting for your answer…", settings.Animate, subtitle: result.Message, streamSubtitle: true);
                if (settings.Speak.IsChecked == true)
                    SpeakAnswer(result.Message, resumeVoiceAfter: true);
                return;
            }
            if (result.IsReply)
            {
                ShowAssistantReply(goal, result.Message, offlinePrompt: false, fromVoice: true);
                return;
            }
            conversationMemory.Add("action", result.Message);
            if (liveMic != null)
                desktopHud.ShowListening("Listening…", settings.Animate, subtitle: result.Message);
            else
                Report(result.Message);
        }
        catch (OperationCanceledException) { }
        catch (Exception err)
        {
            string msg = Describe(err);
            conversationMemory.Add("action", $"Error: {msg}");
            if (liveMic != null)
                desktopHud.ShowListening("Listening…", settings.Animate, subtitle: msg);
            else
                Report(msg);
        }
        finally
        {
            if (streamingWorkerCts == cts)
            {
                streamingWorkerCts = null;
                streamingWorkerRunning = false;
                DisarmStreamingControls();
            }
            cts.Dispose();
        }
    }

    private async Task RunConversationalGoalWithOpenMicAsync(string goal, TextModel agentModel)
    {
        var cts = new CancellationTokenSource();
        streamingWorkerCts = cts;
        streamingWorkerRunning = true;
        desktopHud.ClearSubtitle();
        ShowHudActing("Working…", settings.Animate);
        try
        {
            ArmStreamingControls();
            var result = await DesktopAgent.RunAutonomousAsync(
                goal, agentModel, agentOverlay,
                guideMode: settings.GuideMode.IsChecked == true,
                getTargetWindow: () => target,
                setTargetWindow: w => target = w,
                progress: msg => Dispatcher.InvokeAsync(() =>
                {
                    if (streamingWorkerCts == cts) ShowHudActing(msg, settings.Animate);
                }),
                token: cts.Token,
                previousExchange: conversationMemory.LastExchange() ?? previous,
                conversationHistory: conversationMemory.Snapshot());
            if (cts.IsCancellationRequested) return;

            if (result.IsQuestion)
            {
                conversationMemory.PendingQuestion = new PendingQuestionState(goal, result.Message, result.Trace.ToArray());
                conversationMemory.Add("assistant", result.Message);
                desktopHud.ShowListening("Waiting for your answer…", settings.Animate, subtitle: result.Message, streamSubtitle: true);
                if (settings.Speak.IsChecked == true)
                    SpeakAnswer(result.Message, resumeVoiceAfter: true);
                return;
            }

            if (result.IsReply)
            {
                ShowAssistantReply(goal, result.Message, offlinePrompt: false, fromVoice: true);
                return;
            }

            conversationMemory.Add("action", result.Message);
            if (liveMic != null)
                desktopHud.ShowListening(result.Message.Length > 30 ? result.Message[..30] + "…" : result.Message, settings.Animate);
            else
                Report(result.Message);
        }
        catch (OperationCanceledException) { }
        catch (Exception err)
        {
            string msg = Describe(err);
            conversationMemory.Add("action", $"Error: {msg}");
            if (liveMic != null)
                desktopHud.ShowListening(msg.Length > 30 ? msg[..30] + "…" : msg, settings.Animate);
            else
                Report(msg);
        }
        finally
        {
            if (streamingWorkerCts == cts)
            {
                streamingWorkerCts = null;
                streamingWorkerRunning = false;
                DisarmStreamingControls();
            }
            cts.Dispose();
        }
    }

    private async Task StartSingleVoiceTurnAsync(object sender, RoutedEventArgs e)
    {
        // 0. Codex / ChatGPT Native Voice (reuses signed-in ChatGPT OAuth or ~/.codex/auth.json)
        if (settings.LiveVoice.SelectedIndex == 2)
        {
            if (await DictateCodexVoiceAsync(sender, e)) return;
        }
        // 1. Honor an explicitly configured Vision/ASR server endpoint (e.g. BLINKDIVE_ASR_URL / Settings).
        if (RemoteAsr.ResolveCustomAsr(ResolveAsrUrl()) is { } customAsr)
        {
            if (await DictateNeuralAsrAsync(sender, e, customAsr)) return;
        }
        // 2. In BlinkDive Live (local-only), use the offline local Whisper model on disk
        //    and NEVER silently upload mic audio to unrelated cloud API keys.
        if (LocalWhisperAsr.HasReadyModel())
        {
            if (await DictateLocalWhisperAsync(sender, e)) return;
        }
        if (WinRtSpeech.GetInstalledLanguages().Length > 0)
        {
            bool fellBackToSapi = await DictateWinRtAsync(sender, e);
            if (!fellBackToSapi) return;
        }
        await DictateSapiFallbackAsync(sender, e);
    }

    private async Task<bool> DictateCodexVoiceAsync(object sender, RoutedEventArgs e)
    {
        if (!ChatGPTAccount.HasCodexVoiceConsent())
        {
            StopHandsFreeLoop();
            int lang = settings.SelectedAppLanguage;
            Report(AppUiLocale.T(
                lang,
                "Enable Codex Voice consent in Settings → Voice before sending mic audio to ChatGPT.",
                "請先在「設定 → 語音與控制」同意授權，再將麥克風音訊送至 ChatGPT 轉寫。",
                "请先在「设置 → 语音与控制」同意授权，再将麦克风音频送至 ChatGPT 转写。"));
            return true;
        }
        var gpt = (model as ChatGPTAccount) ?? ChatGPTAccount.TryRestoreSaved();
        if (gpt == null)
        {
            StopHandsFreeLoop();
            Report("Sign in with ChatGPT (or allow local Codex login in Settings) to use Codex / ChatGPT Voice.");
            return true;
        }
        Cancel(keepVoice: true);
        CloseSettings();
        using var work = new CancellationTokenSource();
        voiceWork = work;
        BeginVoiceTurn(sender, e, fromRemote: true);
        var micTiming = LocalTiming.Begin();
        activeTiming = micTiming;
        spokenTiming = micTiming;
        LocalTiming.Set(micTiming, TimingStage.MicrophoneStart);
        RemoteVoiceRecorder? recorder = null;
        recorder = new RemoteVoiceRecorder(level => Dispatcher.InvokeAsync(() =>
        {
            if (remoteRecorder == recorder) desktopHud.Sample(level);
        }));
        remoteRecorder = recorder;
        using var partialCts = CancellationTokenSource.CreateLinkedTokenSource(work.Token);
        int partialTier = LocalWhisperAsr.FastPartialTier();
        var watch = LocalWhisperAsr.HasReadyModel()
            ? WatchRecorderPartialsAsync(recorder, partialTier, partialCts.Token)
            : Task.CompletedTask;
        try
        {
            ShowActivity("Listening · Codex Voice", microphone: true);
            LocalTiming.Set(micTiming, TimingStage.MicrophoneReady);
            byte[]? pcm = await recorder.RecordUtteranceAsync(work.Token);
            partialCts.Cancel();
            try { await watch; } catch (OperationCanceledException) { }
            if (remoteRecorder == recorder) remoteRecorder = null;
            work.Token.ThrowIfCancellationRequested();
            if (pcm == null || pcm.Length < 3200)
            {
                if (earlyStartedText != null) return true;
                if (voiceWork == work) voiceWork = null;
                if (handsFreeLoop) { ScheduleNextVoiceTurn(sender, e, afterEmpty: true); return true; }
                Cancel("No speech detected. Try again.");
                return true;
            }
            ShowActivity("Transcribing · Codex Voice");
            string transcript;
            try
            {
                byte[] wav = RemoteAsr.WrapPcm16ToWav(pcm, 16000);
                transcript = await gpt.TranscribeWavAsync(wav, work.Token);
            }
            catch (Exception) when (LocalWhisperAsr.HasReadyModel())
            {
                int tier = LocalWhisperAsr.FindAnyDownloadedModel()?.Index ?? 0;
                transcript = await LocalWhisperAsr.TranscribePcm16Async(
                    pcm, tier, settings.SpeechLanguage.SelectedIndex, null, work.Token);
            }
            work.Token.ThrowIfCancellationRequested();
            LocalTiming.Set(micTiming, TimingStage.TranscriptReady);
            if (voiceWork == work) voiceWork = null;
            FinishSpokenTranscript(transcript, sender, e, micTiming, fromRemoteVoice: true);
            return true;
        }
        catch (OperationCanceledException) when (work.IsCancellationRequested) { return true; }
        catch (Exception err)
        {
            if (remoteRecorder == recorder) remoteRecorder = null;
            if (voiceWork == work) voiceWork = null;
            if (earlyStartedText != null) return true;
            StopHandsFreeLoop();
            Report($"Codex Voice failed: {err.Message}");
            return true;
        }
        finally
        {
            if (remoteRecorder == recorder) remoteRecorder = null;
            recorder.Dispose();
            if (gpt != model) gpt.Dispose();
        }
    }

    private async Task<bool> DictateLocalWhisperAsync(object sender, RoutedEventArgs e)
    {
        Cancel(keepVoice: true);
        CloseSettings();
        using var work = new CancellationTokenSource();
        voiceWork = work;
        BeginVoiceTurn(sender, e, fromRemote: true);
        var micTiming = LocalTiming.Begin();
        activeTiming = micTiming;
        spokenTiming = micTiming;
        LocalTiming.Set(micTiming, TimingStage.MicrophoneStart);
        int tier = Math.Clamp(settings.WhisperModelTier.SelectedIndex, 0, LocalWhisperAsr.Models.Length - 1);

        // If the local Whisper model isn't downloaded yet, fetch it once with live progress in the floating pill!
        if (!LocalWhisperAsr.IsModelDownloaded(tier))
        {
            var existing = LocalWhisperAsr.FindAnyDownloadedModel();
            if (existing != null)
            {
                tier = existing.Index;
            }
            else
            {
                try
                {
                    var spec = LocalWhisperAsr.GetSpec(tier);
                    ShowActivity($"Downloading Whisper {spec.Key}…");
                    await LocalWhisperAsr.EnsureModelDownloadedAsync(
                        tier,
                        pct => Dispatcher.InvokeAsync(() =>
                        {
                            if (voiceWork == work) ShowActivity($"Downloading Whisper {spec.Key} ({pct}%)…");
                        }),
                        work.Token);
                    settings.RefreshWhisperStatus();
                    RefreshDiagnostics();
                }
                catch (OperationCanceledException) when (work.IsCancellationRequested)
                {
                    return true;
                }
                catch (Exception)
                {
                    // Offline with no model downloaded yet -> seamlessly try WinRT/SAPI fallback.
                    if (voiceWork == work) voiceWork = null;
                    return false;
                }
            }
        }

        RemoteVoiceRecorder? recorder = null;
        recorder = new RemoteVoiceRecorder(level => Dispatcher.InvokeAsync(() =>
        {
            if (remoteRecorder == recorder) desktopHud.Sample(level);
        }));
        remoteRecorder = recorder;
        using var partialCts = CancellationTokenSource.CreateLinkedTokenSource(work.Token);
        var watch = WatchRecorderPartialsAsync(recorder, tier, partialCts.Token);
        try
        {
            ShowActivity("Listening…", microphone: true);
            LocalTiming.Set(micTiming, TimingStage.MicrophoneReady);
            byte[]? pcm = await recorder.RecordUtteranceAsync(work.Token);
            partialCts.Cancel();
            try { await watch; } catch (OperationCanceledException) { }
            if (remoteRecorder == recorder) remoteRecorder = null;
            work.Token.ThrowIfCancellationRequested();
            if (pcm == null || pcm.Length < 3200)
            {
                if (earlyStartedText != null) return true;
                if (voiceWork == work) voiceWork = null;
                if (handsFreeLoop) { ScheduleNextVoiceTurn(sender, e, afterEmpty: true); return true; }
                Cancel("No speech detected. Try again.");
                return true;
            }
            string transcript;
            try
            {
                transcript = await LocalWhisperAsr.TranscribePcm16Async(
                    pcm,
                    tier,
                    settings.SpeechLanguage.SelectedIndex,
                    status => Dispatcher.InvokeAsync(() => { if (voiceWork == work) ShowActivity(status); }),
                    work.Token);
            }
            catch (Exception) when (RemoteAsr.ResolveCustomAsr(ResolveAsrUrl()) is { })
            {
                transcript = await TranscribeWithCloudAsync(pcm, work.Token);
            }
            work.Token.ThrowIfCancellationRequested();
            LocalTiming.Set(micTiming, TimingStage.TranscriptReady);
            if (voiceWork == work) voiceWork = null;
            FinishSpokenTranscript(transcript, sender, e, micTiming, fromRemoteVoice: true);
            return true;
        }
        catch (OperationCanceledException) when (work.IsCancellationRequested)
        {
            return true;
        }
        catch (Exception)
        {
            if (remoteRecorder == recorder) remoteRecorder = null;
            if (voiceWork == work) voiceWork = null;
            return earlyStartedText != null;
        }
        finally
        {
            if (remoteRecorder == recorder) remoteRecorder = null;
            recorder.Dispose();
        }
    }

    private async Task<bool> DictateWinRtAsync(object sender, RoutedEventArgs e)
    {
        Cancel();
        CloseSettings();
        using var work = new CancellationTokenSource();
        voiceWork = work;
        BeginVoiceTurn(sender, e, fromRemote: false);
        var micTiming = LocalTiming.Begin();
        activeTiming = micTiming;
        spokenTiming = micTiming;
        LocalTiming.Set(micTiming, TimingStage.MicrophoneStart);
        var speech = new WinRtSpeech();
        winRtSpeech = speech;
        try
        {
            ShowActivity("Listening…", microphone: true);
            LocalTiming.Set(micTiming, TimingStage.MicrophoneReady);
            var res = await speech.RecognizeOnceAsync(
                settings.SpeechLanguage.SelectedIndex,
                partial => Dispatcher.InvokeAsync(() =>
                {
                    if (winRtSpeech != speech) return;
                    ConsiderPartialSpeech(partial);
                }),
                work.Token);
            if (winRtSpeech == speech) winRtSpeech = null;
            work.Token.ThrowIfCancellationRequested();
            if (res.PrivacyBlocked)
            {
                if (voiceWork == work) voiceWork = null;
                return true; // Seamlessly fall back to offline SAPI without scaring the user
            }
            if (!res.Succeeded || string.IsNullOrWhiteSpace(res.Text))
            {
                if (voiceWork == work) voiceWork = null;
                if (earlyStartedText != null) return false;
                Cancel("No speech recognized. Try again.");
                return false;
            }
            LocalTiming.Set(micTiming, TimingStage.TranscriptReady);
            if (voiceWork == work) voiceWork = null;
            FinishSpokenTranscript(res.Text.Trim(), sender, e, micTiming, fromRemoteVoice: false);
            return false;
        }
        catch (OperationCanceledException) when (work.IsCancellationRequested)
        {
            return false;
        }
        catch (Exception)
        {
            if (winRtSpeech == speech) winRtSpeech = null;
            if (voiceWork == work) voiceWork = null;
            return true;
        }
        finally
        {
            if (winRtSpeech == speech) winRtSpeech = null;
            speech.Dispose();
        }
    }

    private async Task DictateSapiFallbackAsync(object sender, RoutedEventArgs e)
    {
        Cancel();
        CloseSettings();
        using var work = new CancellationTokenSource();
        voiceWork = work;
        BeginVoiceTurn(sender, e, fromRemote: false);
        var micTiming = LocalTiming.Begin();
        activeTiming = micTiming;
        spokenTiming = micTiming;
        LocalTiming.Set(micTiming, TimingStage.MicrophoneStart);
        bool hasHypothesis = false;
        ShowActivity("Starting microphone");
        SpeechRecognitionEngine? preparing = null;
        try
        {
            var token = work.Token;
            var sapiCulture = ResolveSapiCulture();
            var window = target?.CurrentOrPanel(handle) == true ? target : FrontWindow.TopExternal();
            var labelAge = Stopwatch.StartNew();
            var read = window?.SpeechLabelsAsync(token) ?? Task.FromResult<List<Target>>([]);
            var labels = await Task.Run(async () =>
            {
                preparing = new SpeechRecognitionEngine(sapiCulture);
                var initial = await read;
                token.ThrowIfCancellationRequested();
                if (sapiCulture.Name.StartsWith("en", StringComparison.OrdinalIgnoreCase))
                    SpeechTurn.Configure(preparing, initial.Where(t => t.Role != "Edit").Select(t => t.Name));
                else
                {
                    preparing.EndSilenceTimeout = TimeSpan.FromMilliseconds(700);
                    preparing.EndSilenceTimeoutAmbiguous = TimeSpan.FromMilliseconds(1000);
                    preparing.LoadGrammar(new DictationGrammar());
                }
                return initial;
            }, token);
            token.ThrowIfCancellationRequested();
            var recognizer = preparing!;
            recognizer.SetInputToDefaultAudioDevice();
            var turn = new SpeechTurn();
            string? rejected = null;
            recognizer.SpeechRecognitionRejected += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener == recognizer) rejected = args.Result?.Text;
            });
            recognizer.AudioLevelUpdated += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener == recognizer) desktopHud.Sample(args.AudioLevel);
            });
            recognizer.SpeechHypothesized += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != recognizer) return;
                if (!hasHypothesis)
                {
                    hasHypothesis = true;
                    LocalTiming.Set(micTiming, TimingStage.FirstHypothesis);
                }
                Fill(args.Result.Text, requireReview: false);
                Surface.Visibility = Visibility.Visible;
                if (IsActive) Input.Focus();
                try
                {
                    var command = turn.Receive(args.Result.Text);
                    if (command?.Kind == Operation.Stop) { Fill(""); Cancel("Stopped."); return; }
                }
                catch (InvalidOperationException) { /* Wait for the next hypothesis. */ }
                ConsiderPartialSpeech(args.Result.Text);
                var match = labelAge.Elapsed < SpeechTurn.RefreshInterval && window?.CurrentOrPanel(handle) == true
                    ? turn.Preview(labels) : null;
                Highlight(match);
                UpdateLayout();
                Position(match?.Box);
            });
            recognizer.RecognizeCompleted += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != recognizer) return;
                var completed = args.Error == null && !args.Cancelled;
                var result = completed ? args.Result : null;
                var lastPartial = Input.Text;
                if (result != null) LocalTiming.Set(micTiming, TimingStage.TranscriptReady);
                else LocalTiming.Set(micTiming, completed ? TimingStage.Failed : TimingStage.Stopped);
                activeTiming = null;
                if (voiceWork == work) voiceWork = null;
                StopRecognizer();
                try
                {
                    if (result == null)
                    {
                        if (earlyStartedText != null) return;
                        var suggestion = completed && window?.CurrentOrPanel(handle) == true
                            ? turn.ReviewSuggestion(rejected, lastPartial, labels) : null;
                        if (suggestion == null) { Report("No speech recognized. Try again."); return; }
                        Fill(suggestion, requireReview: true, dictatedLocally: true);
                        Report("Possible match. Check the words, then press Enter to preview.");
                        return;
                    }
                    FinishSpokenTranscript(result.Text.Trim(), sender, e, micTiming, fromRemoteVoice: false);
                }
                catch (InvalidOperationException error) { Report(error.Message); }
            });
            recognizer.RecognizeAsync(RecognizeMode.Single);
            listener = recognizer;
            preparing = null;
            LocalTiming.Set(micTiming, TimingStage.MicrophoneReady);
            ShowActivity("Listening", microphone: true);
            if (window == null)
            {
                if (voiceWork == work) voiceWork = null;
                return;
            }
            await turn.TrackAsync(window.SpeechLabelsAsync, (fresh, match) =>
            {
                if (!window.CurrentOrPanel(handle))
                {
                    if (FrontWindow.TopExternal() is { } next) target = next;
                    return;
                }
                labels = fresh;
                labelAge.Restart();
                if (match?.Box == highlighted) return;
                Highlight(match);
                Position(match?.Box);
            }, token);
        }
        catch (OperationCanceledException) when (work.IsCancellationRequested) { }
        catch (Exception)
        {
            if (voiceWork == work) Cancel("Check your microphone in Settings → Diagnostics, or try local Whisper.");
        }
        finally { preparing?.Dispose(); }
    }

    private async Task<bool> DictateNeuralAsrAsync(object sender, RoutedEventArgs e, NeuralAsrConfig config)
    {
        Cancel(keepVoice: true);
        CloseSettings();
        using var work = new CancellationTokenSource();
        voiceWork = work;
        BeginVoiceTurn(sender, e, fromRemote: true);
        var micTiming = LocalTiming.Begin();
        activeTiming = micTiming;
        spokenTiming = micTiming;
        LocalTiming.Set(micTiming, TimingStage.MicrophoneStart);
        RemoteVoiceRecorder? recorder = null;
        recorder = new RemoteVoiceRecorder(level => Dispatcher.InvokeAsync(() =>
        {
            if (remoteRecorder == recorder) desktopHud.Sample(level);
        }));
        remoteRecorder = recorder;
        using var partialCts = CancellationTokenSource.CreateLinkedTokenSource(work.Token);
        int partialTier = LocalWhisperAsr.FastPartialTier();
        var watch = LocalWhisperAsr.HasReadyModel()
            ? WatchRecorderPartialsAsync(recorder, partialTier, partialCts.Token)
            : Task.CompletedTask;
        try
        {
            ShowActivity("Listening…", microphone: true);
            LocalTiming.Set(micTiming, TimingStage.MicrophoneReady);
            byte[]? pcm = await recorder.RecordUtteranceAsync(work.Token);
            partialCts.Cancel();
            try { await watch; } catch (OperationCanceledException) { }
            if (remoteRecorder == recorder) remoteRecorder = null;
            work.Token.ThrowIfCancellationRequested();
            if (pcm == null || pcm.Length < 3200)
            {
                if (earlyStartedText != null) return true;
                if (voiceWork == work) voiceWork = null;
                if (handsFreeLoop) { ScheduleNextVoiceTurn(sender, e, afterEmpty: true); return true; }
                Cancel("No speech detected. Try again.");
                return true;
            }
            ShowActivity("Transcribing…");
            string transcript;
            try
            {
                byte[] wav = RemoteAsr.WrapPcm16ToWav(pcm, 16000);
                var asr = new RemoteAsr(config.Url, model: config.Model, apiKey: config.ApiKey, kind: config.Kind, fallbackModel: config.FallbackModel);
                transcript = await asr.TranscribeWavAsync(wav, language: SelectedAsrLanguageCode(), work.Token);
            }
            catch (Exception) when (LocalWhisperAsr.HasReadyModel())
            {
                int tier = LocalWhisperAsr.FindAnyDownloadedModel()?.Index ?? 0;
                transcript = await LocalWhisperAsr.TranscribePcm16Async(
                    pcm, tier, settings.SpeechLanguage.SelectedIndex, null, work.Token);
            }
            work.Token.ThrowIfCancellationRequested();
            LocalTiming.Set(micTiming, TimingStage.TranscriptReady);
            if (voiceWork == work) voiceWork = null;
            FinishSpokenTranscript(transcript, sender, e, micTiming, fromRemoteVoice: true);
            return true;
        }
        catch (OperationCanceledException) when (work.IsCancellationRequested) { return true; }
        catch (Exception)
        {
            if (remoteRecorder == recorder) remoteRecorder = null;
            if (voiceWork == work) voiceWork = null;
            return earlyStartedText != null;
        }
        finally
        {
            if (remoteRecorder == recorder) remoteRecorder = null;
            recorder.Dispose();
        }
    }

    private void Preview(object sender, RoutedEventArgs e) => StartPreview(sender, e, null);

    private async void StartPreview(object sender, RoutedEventArgs e, LocalTiming.Round? voiceTiming, bool fromRemoteVoice = false, bool keepVoice = false)
    {
        if (string.IsNullOrWhiteSpace(Input.Text)) return;
        if (!keepVoice && (executing || review != null || running != null)) return;
        if (keepVoice && (executing || running != null)) return;
        if (!keepVoice && ((listener != null && !backgroundEar) || gemini != null)) return;
        var listenForCorrection = localVoice.Take(phoneReceipt != null);
        Cancel(outcome: null, keepVoice: keepVoice);
        CloseSettings();
        using var work = new CancellationTokenSource();
        var token = work.Token;
        running = work;
        var timing = voiceTiming ?? LocalTiming.Begin();
        activeTiming = timing;
        using var timingScope = LocalTiming.Enter(timing);
        LocalTiming.Mark(TimingStage.PreviewStart);
        try
        {
            showConnectModelAction = false;
            string rawInput = Input.Text.Trim();
            bool hasDesktopPlanner = TryResolveActiveVision(out string visionUrl, out string visionModel) || model is LayaModel;

            if (model is LayaModel && conversationMemory.PendingQuestion is { } pending)
            {
                conversationMemory.PendingQuestion = null;
                if (!EarlyIntent.IsStop(rawInput) && !IsDirectLayaCommand(rawInput))
                {
                    string resumed = $"{pending.OriginalGoal}\n[Clarification: {rawInput}]";
                    await RunDesktopPlannerAsync(resumed, visionUrl, visionModel, sender, e, work, token, fromRemoteVoice);
                    return;
                }
            }

            // 1. General compositional multi-clause commands involving apps/URLs (works even offline!)
            //    e.g. "go to chrome and open chatgpt.com", "open notepad and type hello", "用 Chrome 打开 baidu.com"
            if (DesktopAgent.TryParseCompositionalPlan(rawInput) is { } localPlan)
            {
                await RunCompositionalPlanAsync(localPlan, sender, e, work, token, fromRemoteVoice);
                return;
            }

            Command command;
            try
            {
                command = Command.Parse(rawInput);
            }
            catch (InvalidOperationException) when (hasDesktopPlanner || model is TextModel)
            {
                command = new Command(Operation.Task, rawInput);
            }
            if (command.Kind == Operation.Stop) { Cancel("Stopped."); return; }

            // 2. Unified Conversational + Computer-Use Router!
            //    Free-form natural input (e.g. "hello", "你好", "what's on my screen?", "help me ...")
            //    is NEVER misrouted as a literal UI button click or blocked with "No app window is open yet"!
            bool isFreeFormNatural = command.Kind == Operation.Find && !Command.StartsWithGuidance(rawInput);
            if (isFreeFormNatural)
            {
                if (Command.NormalizeUrl(rawInput) is { } bareUrl)
                {
                    ForgetAnswer();
                    AppLauncher.OpenUrlDefault(bareUrl);
                    running = null;
                    LocalTiming.Mark(TimingStage.Completed);
                    activeTiming = null;
                    Fill("");
                    Report($"Opened {bareUrl}.");
                    return;
                }
                if (!DesktopAgent.IsGreetingOrIdentityQuery(rawInput) &&
                    !DesktopAgent.IsNaturalQuestionOrSentence(rawInput) &&
                    AppLauncher.Resolve(rawInput) != null)
                {
                    await LaunchAppDirectAsync(rawInput, sender, e, work, token, fromRemoteVoice);
                    return;
                }
                if (hasDesktopPlanner)
                {
                    await RunDesktopPlannerAsync(rawInput, visionUrl!, visionModel!, sender, e, work, token, fromRemoteVoice);
                    return;
                }
                if (model is TextModel unifiedAgent)
                {
                    await RunTextDesktopAgentAsync(rawInput, unifiedAgent, sender, e, work, token, fromRemoteVoice);
                    return;
                }
                if (DesktopAgent.IsGreetingOrIdentityQuery(rawInput) ||
                    DesktopAgent.IsNaturalQuestionOrSentence(rawInput) ||
                    FrontWindow.TopExternal() == null)
                {
                    running = null;
                    LocalTiming.Mark(TimingStage.Completed);
                    activeTiming = null;
                    ShowAssistantReply(rawInput, DesktopAgent.BuildOfflineAssistantReply(rawInput), offlinePrompt: true, fromVoice: fromRemoteVoice);
                    return;
                }
            }

            // 3. Autonomous OS-wide agent (Vision VLM or ANY of the 316 connected TextModels / ChatGPT)
            bool isMultiClauseNatural = DesktopAgent.SplitClauses(rawInput).Count >= 2 && command.Steps == null &&
                command.Kind is Operation.Click or Operation.Find or Operation.Task;
            if ((command.Kind == Operation.Task || isMultiClauseNatural) && hasDesktopPlanner)
            {
                await RunDesktopPlannerAsync(command.Kind == Operation.Task ? command.Text : rawInput, visionUrl!, visionModel!, sender, e, work, token, fromRemoteVoice);
                return;
            }
            if ((command.Kind == Operation.Task || isMultiClauseNatural) && model is TextModel agentModel)
            {
                await RunTextDesktopAgentAsync(command.Kind == Operation.Task ? command.Text : rawInput, agentModel, sender, e, work, token, fromRemoteVoice);
                return;
            }

            if (command.Kind == Operation.Open)
            {
                ForgetAnswer();
                autonomousRunning = true;
                ShowActivity($"Opening {command.Text}");
                AppLauncher.OpenUrlDefault(command.Text);
                autonomousRunning = false;
                running = null;
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                Fill("");
                Report($"Opened {command.Text}.");
                await ContinueListeningIfEnabledAsync(sender, e, token);
                return;
            }
            if (command.Kind == Operation.Launch)
            {
                await LaunchAppDirectAsync(command.Text, sender, e, work, token, fromRemoteVoice);
                return;
            }
            if (command.Kind == Operation.Click &&
                command.Steps == null &&
                LooksLikeOpenAppRequest(rawInput) &&
                IsUnambiguousAppLaunch(command.Text) &&
                DesktopAgent.SplitClauses(rawInput).Count == 1 &&
                !AppLauncher.CanResolveOrRunning(command.Text))
            {
                running = null;
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                Fill("");
                Report($"Could not find an app named “{command.Text}”.");
                return;
            }
            if (command.Kind is Operation.Ask or Operation.FollowUp)
            {
                if (model == null)
                {
                    running = null;
                    LocalTiming.Mark(TimingStage.Completed);
                    activeTiming = null;
                    ShowAssistantReply(rawInput, DesktopAgent.BuildOfflineAssistantReply(rawInput), offlinePrompt: true, fromVoice: fromRemoteVoice);
                    return;
                }
                if (command.Kind == Operation.Ask) ForgetAnswer();
                else if (previous == null) throw new InvalidOperationException("Ask a question first.");
                if (phoneReceipt != null) phoneReceipt.Status = CommandStatus.Running;
                autonomousRunning = true;
                ShowActivity("Thinking");
                string answer = await model.AskAsync(command.Text, previous, token);
                token.ThrowIfCancellationRequested();
                autonomousRunning = false;
                FinishPhoneCommand(CommandStatus.Completed);
                running = null;
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                ShowAssistantReply(command.Text, answer, offlinePrompt: false, fromVoice: fromRemoteVoice);
                return;
            }

            ForgetAnswer();
            // Always refresh the live topmost external window on a fresh submission (even when BlinkDive Bar
            // or the taskbar currently has focus) so switching apps never causes "Window changed."
            var liveFront = FrontWindow.TopExternal();
            if (liveFront != null) target = liveFront;
            else if (target != null) target = target.Refresh();
            bool hasTargetWindow = target != null && Native.IsWindow(target.Handle);
            if (!hasTargetWindow)
            {
                if (command.Kind is Operation.Click or Operation.Find)
                {
                    if (AppLauncher.CanResolveOrRunning(command.Text))
                    {
                        await LaunchAppDirectAsync(command.Text, sender, e, work, token, fromRemoteVoice);
                        return;
                    }
                    if (Command.NormalizeUrl(command.Text) is { } bareUrl)
                    {
                        AppLauncher.OpenUrlDefault(bareUrl);
                        running = null;
                        LocalTiming.Mark(TimingStage.Completed);
                        activeTiming = null;
                        Fill("");
                        Report($"Opened {bareUrl}.");
                        return;
                    }
                }
                if (hasDesktopPlanner)
                {
                    await RunDesktopPlannerAsync(rawInput, visionUrl!, visionModel!, sender, e, work, token, fromRemoteVoice);
                    return;
                }
                if (model is TextModel fallbackAgent)
                {
                    await RunTextDesktopAgentAsync(rawInput, fallbackAgent, sender, e, work, token, fromRemoteVoice);
                    return;
                }
                showConnectModelAction = true;
                running = null;
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                ShowAssistantReply(rawInput, DesktopAgent.BuildOfflineAssistantReply(rawInput), offlinePrompt: true, fromVoice: fromRemoteVoice);
                return;
            }
            var window = target!;
            // Even when another app IS open, unambiguous "Open <installed app>" launches immediately.
            if (command.Kind == Operation.Click &&
                command.Steps == null &&
                LooksLikeOpenAppRequest(rawInput) &&
                IsUnambiguousAppLaunch(command.Text) &&
                AppLauncher.Resolve(command.Text) is { } resolvedApp &&
                !window.ProcessName.Equals(resolvedApp.ProcessName, StringComparison.OrdinalIgnoreCase))
            {
                await LaunchAppDirectAsync(command.Text, sender, e, work, token, fromRemoteVoice);
                return;
            }
            executing = true;
            ResetEscapePairing();
            if (!Native.RegisterHotKey(handle, 2, 0x4000, 0x1B))
                throw new InvalidOperationException("Escape is unavailable. Close the conflicting shortcut.");
            UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
            window = await RestoreTargetAsync(window, token);
            ShowBeside(window, command.Kind == Operation.Task ? "Preparing preview" : "Checking window");

            Review proposal;
            try
            {
                proposal = await Review.PrepareAsync(command, window, model, token);
            }
            catch (InvalidOperationException) when (
                command.Kind == Operation.Click &&
                command.Steps == null &&
                LooksLikeOpenAppRequest(rawInput) &&
                AppLauncher.CanResolveOrRunning(command.Text))
            {
                executing = false;
                UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
                await LaunchAppDirectAsync(command.Text, sender, e, work, token, fromRemoteVoice);
                return;
            }
            catch (InvalidOperationException) when (hasDesktopPlanner || model is TextModel)
            {
                // Unmatched in current window -> seamlessly hand off to the Autonomous OS-wide Agent!
                executing = false;
                UserTakeover.End();
                Native.UnregisterHotKey(handle, 2);
                if (hasDesktopPlanner)
                    await RunDesktopPlannerAsync(rawInput, visionUrl!, visionModel!, sender, e, work, token, fromRemoteVoice);
                else if (model is TextModel fallbackModel)
                    await RunTextDesktopAgentAsync(rawInput, fallbackModel, sender, e, work, token, fromRemoteVoice);
                return;
            }
            token.ThrowIfCancellationRequested();
            window.RequireFront();
            proposal.ListenForCorrection = listenForCorrection;
            proposal.Timing = timing;
            LocalTiming.Mark(TimingStage.PreviewReady);
            if (settings.GuideMode.IsChecked != true &&
                command.CanRunDirectly(settings.ConfirmBeforeRunning.IsChecked != false, requireInputReview,
                    proposal.Initial?.Name))
            {
                await RunProposalAsync(proposal, work);
                return;
            }
            Highlight(proposal.Initial ?? proposal.Editor,
                caption: settings.GuideMode.IsChecked == true ? $"Guide · {proposal.Command.Summary}" : proposal.Command.Summary,
                guide: settings.GuideMode.IsChecked == true || command.Kind == Operation.Find);
            if (command.Kind != Operation.Find) review = proposal;
            if (review != null)
            {
                running = null;
                executing = false;
                UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
            }
            string statusMessage = review == null
                ? $"Found “{proposal.Initial!.Name}”"
                : settings.GuideMode.IsChecked == true
                    ? $"Guide mode · {review.Command.Summary}"
                    : review.Command.Summary;
            Report(statusMessage);
            if (!IsVisible) Show();
            UpdateLayout();
            Position(proposal.TargetBounds);
            Activate();
            if (review == null)
            {
                FinishPhoneCommand(CommandStatus.Completed);
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                await Task.Delay(5000, token);
                if (running != work || token.IsCancellationRequested) return;
                Fill("");
                Cancel();
            }
            else
            {
                settings.Reveal(InlineConfirm.IsVisible ? InlineConfirm : Details);
            }
        }
        catch (Exception error) { EndRun(work, error); }
    }

    private async Task RunDesktopPlannerAsync(
        string goal,
        string visionUrl,
        string visionModel,
        object sender,
        RoutedEventArgs e,
        CancellationTokenSource work,
        CancellationToken token,
        bool fromRemoteVoice)
    {
        ForgetAnswer();
        desktopHud.ClearSubtitle();
        IDesktopPlanner planner = model is LayaModel laya ? laya : new VisionPlanner(visionUrl, visionModel, ResolveVisionApiKey());
        executing = true;
        autonomousRunning = true;
        ResetEscapePairing();
        Native.RegisterHotKey(handle, 2, 0x4000, 0x1B);
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        ShowActivity("Working…");
        try
        {
            var loopResult = await VisionAgentLoop.RunAsync(
                goal,
                planner,
                agentOverlay,
                guideMode: settings.GuideMode.IsChecked == true,
                getTargetWindow: () => target,
                setTargetWindow: win => target = win,
                progress: msg => Dispatcher.InvokeAsync(() => { if (running == work) ShowActivity(msg); }),
                token: token,
                priorHistory: conversationMemory.Snapshot().TakeLast(6).Select(t => $"{t.Role}: {t.Text}").ToArray());
            token.ThrowIfCancellationRequested();
            running = null;
            executing = false;
            autonomousRunning = false;
            UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
            LocalTiming.Mark(loopResult.Succeeded ? TimingStage.Completed : TimingStage.Failed);
            activeTiming = null;
            if (loopResult.IsQuestion && planner is LayaModel)
            {
                conversationMemory.PendingQuestion = new PendingQuestionState(goal, loopResult.Message, loopResult.Trace.ToArray());
                Report(loopResult.Message);
            }
            else if (loopResult.IsReply)
            {
                ShowAssistantReply(goal, loopResult.Message, offlinePrompt: false, fromVoice: fromRemoteVoice);
            }
            else
            {
                if (loopResult.Succeeded) Fill("");
                Report(loopResult.Message);
            }
            if (fromRemoteVoice && loopResult.Succeeded)
                await ContinueListeningIfEnabledAsync(sender, e, token);
        }
        finally
        {
            if (running == work)
            {
                autonomousRunning = false;
                if (executing)
                {
                    executing = false;
                    UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
                }
            }
        }
    }

    private async Task RunTextDesktopAgentAsync(
        string goal,
        TextModel agentModel,
        object sender,
        RoutedEventArgs e,
        CancellationTokenSource work,
        CancellationToken token,
        bool fromRemoteVoice)
    {
        var priorExchange = previous;
        ForgetAnswer();
        desktopHud.ClearSubtitle();
        executing = true;
        autonomousRunning = true;
        ResetEscapePairing();
        Native.RegisterHotKey(handle, 2, 0x4000, 0x1B);
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        ShowActivity("Working…");
        try
        {
            var loopResult = await DesktopAgent.RunAutonomousAsync(
                goal,
                agentModel,
                agentOverlay,
                guideMode: settings.GuideMode.IsChecked == true,
                getTargetWindow: () => target,
                setTargetWindow: win => target = win,
                progress: msg => Dispatcher.InvokeAsync(() => { if (running == work) ShowActivity(msg); }),
                token: token,
                previousExchange: priorExchange,
                conversationHistory: conversationMemory.Snapshot());
            token.ThrowIfCancellationRequested();
            running = null;
            executing = false;
            autonomousRunning = false;
            UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
            LocalTiming.Mark(loopResult.Succeeded ? TimingStage.Completed : TimingStage.Failed);
            activeTiming = null;
            if (loopResult.IsReply)
            {
                ShowAssistantReply(goal, loopResult.Message, offlinePrompt: false, fromVoice: fromRemoteVoice);
            }
            else
            {
                if (loopResult.Succeeded) Fill("");
                Report(loopResult.Message);
            }
            if (fromRemoteVoice && loopResult.Succeeded)
                await ContinueListeningIfEnabledAsync(sender, e, token);
        }
        finally
        {
            if (running == work)
            {
                autonomousRunning = false;
                if (executing)
                {
                    executing = false;
                    UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
                }
            }
        }
    }

    private async Task RunCompositionalPlanAsync(
        List<LocalCompositionalStep> steps,
        object sender,
        RoutedEventArgs e,
        CancellationTokenSource work,
        CancellationToken token,
        bool fromRemoteVoice)
    {
        ForgetAnswer();
        executing = true;
        autonomousRunning = true;
        ResetEscapePairing();
        Native.RegisterHotKey(handle, 2, 0x4000, 0x1B);
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        string lastMessage = "Done.";
        try
        {
            for (int i = 0; i < steps.Count; i++)
            {
                token.ThrowIfCancellationRequested();
                var step = steps[i];
                if (step.Kind == LocalStepKind.LaunchApp)
                {
                    ShowActivity(step.Url != null ? $"Opening {step.Value}…" : $"Opening {step.Value}…");
                    var (opened, launched) = await AppLauncher.LaunchOrSwitchAsync(
                        step.Value, step.Url, newWindow: false, TimeSpan.FromSeconds(10), token);
                    target = opened;
                    lastMessage = step.Url != null
                        ? $"Opened {step.Url} in {opened.ProcessName}."
                        : (launched ? $"Opened {opened.ProcessName}." : $"Switched to {opened.ProcessName}.");
                    await Task.Delay(350, token);
                }
                else if (step.Kind == LocalStepKind.OpenUrl)
                {
                    ShowActivity($"Opening {step.Value}…");
                    AppLauncher.OpenUrlDefault(step.Value);
                    lastMessage = $"Opened {step.Value}.";
                    await Task.Delay(500, token);
                    if (FrontWindow.Current() is { } win) target = win;
                }
                else if (DesktopAgent.TrySearchQuery(step.Value) is { } searchQuery)
                {
                    ShowActivity($"Searching {searchQuery}…");
                    lastMessage = await SearchInFrontAppAsync(searchQuery, token);
                    await Task.Delay(500, token);
                    if (FrontWindow.Current() is { } searched) target = searched;
                }
                else
                {
                    // Hand remaining non-launch clause(s) to autonomous agent if connected, or local execution on the new window!
                    string remainder = string.Join(", then ", steps.Skip(i).Select(s => s.Value));
                    if (model is TextModel agentModel)
                    {
                        await RunTextDesktopAgentAsync(remainder, agentModel, sender, e, work, token, fromRemoteVoice);
                        return;
                    }
                    var cmd = Command.Parse(step.Value);
                    var activeWin = target?.Refresh() ?? FrontWindow.Current();
                    if (activeWin != null)
                    {
                        activeWin = await FrontWindow.ActivateWindowAsync(activeWin.Handle, token);
                        target = activeWin;
                        var proposal = await Review.PrepareAsync(cmd, activeWin, model, token);
                        if (settings.GuideMode.IsChecked != true &&
                            cmd.CanRunDirectly(settings.ConfirmBeforeRunning.IsChecked != false, requireInputReview, proposal.Initial?.Name))
                        {
                            lastMessage = await proposal.RunAsync(_ => { }, token);
                        }
                        else
                        {
                            autonomousRunning = false;
                            running = null;
                            review = proposal;
                            Highlight(proposal.Initial ?? proposal.Editor, proposal.Command.Summary, settings.GuideMode.IsChecked == true);
                            Report(proposal.Command.Summary);
                            return;
                        }
                    }
                }
            }
            token.ThrowIfCancellationRequested();
            autonomousRunning = false;
            executing = false;
            UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
            running = null;
            LocalTiming.Mark(TimingStage.Completed);
            activeTiming = null;
            Fill("");
            Report(lastMessage);
            if (target != null) Native.SetForegroundWindow(target.Handle);
            if (fromRemoteVoice)
                await ContinueListeningIfEnabledAsync(sender, e, token);
        }
        finally
        {
            if (running == work)
            {
                autonomousRunning = false;
                if (executing)
                {
                    executing = false;
                    UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
                }
            }
        }
    }

    private async Task<string> SearchInFrontAppAsync(string query, CancellationToken token)
    {
        var window = target?.Refresh() ?? FrontWindow.Current();
        if (window == null) throw new InvalidOperationException("No window is open to search.");
        window = await FrontWindow.ActivateWindowAsync(window.Handle, token);
        target = window;
        Native.SetForegroundWindow(window.Handle);
        await Task.Delay(120, token);
        window.RequireReady();
        if (await window.FocusedIsPasswordAsync(token))
            throw new InvalidOperationException("Stopped before typing into a password field.");
        System.Windows.Forms.SendKeys.SendWait("^f");
        await Task.Delay(120, token);
        window.RequireReady();
        if (await window.FocusedIsPasswordAsync(token))
            throw new InvalidOperationException("Stopped before typing into a password field.");
        System.Windows.Forms.SendKeys.SendWait(EscapeSendKeys(query));
        await Task.Delay(80, token);
        System.Windows.Forms.SendKeys.SendWait("{ENTER}");
        return $"Searched for {query}.";
    }

    private static string EscapeSendKeys(string text)
    {
        var escaped = new System.Text.StringBuilder(text.Length);
        foreach (char c in text)
        {
            if (c is '+' or '^' or '%' or '~' or '(' or ')' or '{' or '}' or '[' or ']')
                escaped.Append('{').Append(c).Append('}');
            else
                escaped.Append(c);
        }
        return escaped.ToString();
    }

    private async Task LaunchAppDirectAsync(
        string appQuery,
        object sender,
        RoutedEventArgs e,
        CancellationTokenSource work,
        CancellationToken token,
        bool fromRemoteVoice)
    {
        ForgetAnswer();
        executing = true;
        autonomousRunning = true;
        ResetEscapePairing();
        Native.RegisterHotKey(handle, 2, 0x4000, 0x1B);
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        ShowActivity($"Opening {appQuery}");
        try
        {
            var (opened, launched) = await AppLauncher.LaunchOrSwitchAsync(
                appQuery, url: null, newWindow: false, TimeSpan.FromSeconds(10), token);
            token.ThrowIfCancellationRequested();
            target = opened;
            autonomousRunning = false;
            executing = false;
            UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
            running = null;
            LocalTiming.Mark(TimingStage.Completed);
            activeTiming = null;
            Fill("");
            string name = opened.ProcessName;
            Report(launched ? $"Opened {name}." : $"Switched to {name}.");
            Native.SetForegroundWindow(opened.Handle);
            if (fromRemoteVoice)
                await ContinueListeningIfEnabledAsync(sender, e, token);
        }
        finally
        {
            if (running == work)
            {
                autonomousRunning = false;
                if (executing)
                {
                    executing = false;
                    UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
                }
            }
        }
    }

    private async Task ContinueListeningIfEnabledAsync(object sender, RoutedEventArgs e, CancellationToken token)
    {
        if (!handsFreeLoop || settings.ContinuousVoice.IsChecked != true || token.IsCancellationRequested) return;
        ScheduleNextVoiceTurn(sender, e);
        await Task.CompletedTask;
    }

    internal static bool LooksLikeOpenAppRequest(string rawInput)
    {
        string s = rawInput.Trim();
        return System.Text.RegularExpressions.Regex.IsMatch(
            s,
            @"^(?:please[,\s]+)?(?:(?:open|launch|start|run|switch to|go to|focus)\s+|(?:打开|打開|启动|啟動|切换到|切換到|开启|開啟))",
            System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.CultureInvariant);
    }

    internal static bool IsUnambiguousAppLaunch(string appQuery)
    {
        string key = appQuery.Trim().ToLowerInvariant();
        return key is not ("settings" or "setting" or "preferences" or "设置" or "設定" or "files" or "file" or "store" or "code");
    }

    internal static bool TrySplitLeadingLaunch(string rawInput, out string appQuery, out string remainder)
    {
        appQuery = "";
        remainder = "";
        var match = System.Text.RegularExpressions.Regex.Match(
            rawInput.Trim(),
            @"^(?:please[,\s]+)?(?:open|launch|start|switch to|打开|打開|启动|啟動|切换到|切換到)\s*(.+?)\s*(?:,?\s+(?:and\s+)?then\s+|，?\s*(?:然后|然後|接着|接著|并|並)\s*)(.+)$",
            System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.CultureInvariant);
        if (!match.Success) return false;
        string candidate = match.Groups[1].Value.Trim().TrimEnd(',', '，', '.', '。');
        string rest = match.Groups[2].Value.Trim();
        if (candidate.Length is 0 or > 80 || rest.Length == 0) return false;
        appQuery = candidate;
        remainder = rest;
        return true;
    }

    private void SpeakAnswer(string answer, bool resumeVoiceAfter = false)
    {
        try
        {
            liveMic?.SetEchoMuted(true);
            var voice = new SpeechSynthesizer();
            speaker = voice;
            voice.SpeakCompleted += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (speaker != voice) return;
                speaker = null;
                voice.Dispose();
                liveMic?.SetEchoMuted(false);
                UpdateActions();
                if (resumeVoiceAfter && !args.Cancelled && liveMic != null)
                    desktopHud.ShowListening("Listening…", settings.Animate);
                else if (resumeVoiceAfter && !args.Cancelled && handsFreeLoop)
                    ScheduleNextVoiceTurn(voiceSender ?? this, voiceArgs ?? new RoutedEventArgs());
            });
            voice.SpeakAsync(answer);
            UpdateActions();
        }
        catch (Exception)
        {
            speaker?.Dispose();
            speaker = null;
            liveMic?.SetEchoMuted(false);
            Report("");
            AnswerHeading.Text = "Answer · Voice playback unavailable";
            if (resumeVoiceAfter && handsFreeLoop && liveMic == null)
                ScheduleNextVoiceTurn(voiceSender ?? this, voiceArgs ?? new RoutedEventArgs());
        }
    }

    private async void Execute(object sender, RoutedEventArgs e)
    {
        if (review == null || running != null) return;
        var proposal = review;
        if (settings.GuideMode.IsChecked == true)
        {
            Cancel(outcome: null);
            Highlight(proposal.Initial ?? proposal.Editor, caption: $"Guide · {proposal.Command.Summary}", guide: true);
            FinishPhoneCommand(CommandStatus.Completed);
            LocalTiming.Mark(TimingStage.Completed);
            activeTiming = null;
            Report("Guide mode: preview only. Nothing was clicked or typed.");
            if (!IsVisible) Show();
            Position(proposal.TargetBounds);
            return;
        }
        Cancel(outcome: null);
        activeTiming = proposal.Timing;
        using var timingScope = LocalTiming.Enter(proposal.Timing);
        LocalTiming.Mark(TimingStage.Confirmed);
        using var work = new CancellationTokenSource();
        running = work;
        executing = true;
        try
        {
            if (!Native.IsWindow(proposal.Window.Handle)) throw new InvalidOperationException("Target window was closed.");
            ResetEscapePairing();
            if (!Native.RegisterHotKey(handle, 2, 0x4000, 0x1B)) throw new InvalidOperationException("Escape is unavailable.");
            UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
            await RestoreTargetAsync(proposal.Window, work.Token);
            await RunProposalAsync(proposal, work);
        }
        catch (Exception error) { EndRun(work, error); }
    }

    private void EndRun(CancellationTokenSource work, Exception error)
    {
        if (running != work) return;
        LocalTiming.Mark(error is OperationCanceledException ? TimingStage.Stopped : TimingStage.Failed);
        if (barge.Held && error is OperationCanceledException)
        {
            running = null;
            executing = false;
            UserTakeover.End();
            Native.UnregisterHotKey(handle, 2);
            review = null;
            Highlight(null);
            FinishPhoneCommand(CommandStatus.Cancelled);
            if (target?.CurrentOrPanel(handle) != true)
            {
                target = FrontWindow.TopExternal();
            }
            // Keep at most the current local utterance, never the old command.
            if (backgroundEar) correction.Restart();
            Report(backgroundEar ? "Paused · Listening for a correction" : CorrectionHint);
            Position();
            Show();
            Activate();
            Input.Focus();
            return;
        }
        Cancel(Describe(error), CommandStatus.Failed);
    }

    private async Task RunProposalAsync(Review proposal, CancellationTokenSource work)
    {
        try
        {
            LocalTiming.Mark(TimingStage.ExecutionStart);
            if (proposal.Command.Steps != null) Fill("");
            heardWords = false;
            barge.BeginCommand(proposal.Window.Handle.ToInt64(), 1, 1, "desktop");
            proposal.AllowDispatch = () => running == work && !work.IsCancellationRequested && barge.AllowsDispatch;
            if (proposal.ListenForCorrection && phoneReceipt == null) StartLiveEar();
            if (phoneReceipt != null) phoneReceipt.Status = CommandStatus.Running;
            var activity = proposal.Command.Kind switch
            {
                Operation.Type => "Typing",
                Operation.Scroll => "Scrolling",
                Operation.Follow => "Following",
                _ => "Clicking"
            };
            ShowHudActing(activity, settings.Animate);
            string result = await proposal.RunAsync(message =>
            {
                string text = "BlinkDive   ·   " + message;
                if (running != work) return;
                ShowHudActing(message, settings.Animate);
                tray.Text = text[..Math.Min(60, text.Length)];
            }, work.Token);
            work.Token.ThrowIfCancellationRequested();
            if (running == work)
            {
                bool resumeHandsFree = handsFreeLoop && proposal.ListenForCorrection;
                Fill("");
                // Return through the same teardown as Stop, including the microphone,
                // global Escape binding and a bar hidden by a full-screen target.
                LocalTiming.Mark(TimingStage.Completed);
                Cancel(result, CommandStatus.Completed, keepVoice: resumeHandsFree);
                if (resumeHandsFree)
                    ScheduleNextVoiceTurn(voiceSender ?? this, voiceArgs ?? new RoutedEventArgs());
            }
        }
        finally { if (running == null || running == work) tray.Text = $"BlinkDive   ·   {shortcut}"; }
    }

    private async Task StartGemini()
    {
        if (settings.GeminiKey.Password.Length == 0)
        {
            Report("Enter a Gemini API key in Settings, or choose BlinkDive Live.");
            return;
        }
        Cancel();
        CloseSettings();
        using var work = new CancellationTokenSource();
        running = work;
        ShowActivity("Connecting to Gemini Live");
        var ear = new GeminiEar();
        var turn = new GeminiLiveTurn();
        var original = target?.CurrentOrPanel(handle) == true ? target : null;
        ear.Received += messages => Dispatcher.InvokeAsync(() =>
        {
            if (gemini == ear && !ear.IsFailed) HearGemini(turn, messages, original);
        });
        ear.Failed += message => Dispatcher.InvokeAsync(() =>
        {
            if (gemini != ear) return;
            Fill("");
            Cancel(message);
        });
        try
        {
            gemini = ear;
            work.CancelAfter(TimeSpan.FromSeconds(15));
            await ear.Start(settings.GeminiKey.Password, work.Token);
            work.Token.ThrowIfCancellationRequested();
            if (running == work)
            {
                // The connected ear now owns its lifetime. Never leave a disposed
                // startup token in the slot used by Enter and Stop.
                running = null;
                ShowActivity("Listening · Gemini Live");
            }
        }
        catch (Exception error)
        {
            if (gemini == ear) gemini = null;
            ear.Dispose();
            if (running == work)
                Cancel(error is InvalidOperationException ? error.Message
                    : "Gemini Live is unavailable. Choose BlinkDive Live to continue on this PC.");
        }
    }

    private void HearGemini(GeminiLiveTurn turn, IReadOnlyList<GeminiMessage> messages, FrontWindow? original)
    {
        foreach (var message in messages)
        {
            switch (turn.Receive(message))
            {
                case GeminiLiveDecision.Partial:
                    Fill(turn.Transcript, requireReview: true);
                    Surface.Visibility = Visibility.Visible;
                    break;
                case GeminiLiveDecision.Final:
                    string transcript = turn.Transcript.Trim();
                    StopGemini();
                    Fill(transcript, requireReview: true);
                    if (transcript.Length == 0)
                    {
                        Report("No speech recognized. Try again.");
                        return;
                    }
                    try
                    {
                        var command = Command.Parse(transcript);
                        if (command.Kind == Operation.Stop)
                        {
                            Fill("");
                            Cancel("Stopped.");
                            return;
                        }
                        bool canLaunchWithoutWindow = command.Kind is Operation.Click or Operation.Find &&
                            LooksLikeOpenAppRequest(transcript) &&
                            AppLauncher.CanResolveOrRunning(command.Text);
                        if (!canLaunchWithoutWindow && !VoiceWindowScope.Allows(command.Kind, original?.CurrentOrPanel(handle) == true))
                        {
                            Fill("");
                            Cancel("No app window is open yet. Say “Open Settings” or “Open Chrome” first.");
                            return;
                        }
                        Report("Check the transcript, then press Enter to preview.");
                    }
                    catch (InvalidOperationException error) { Fill(""); Report(error.Message); }
                    return;
                case GeminiLiveDecision.Hold:
                    Fill("");
                    break;
                case GeminiLiveDecision.Freeze:
                    Fill("");
                    Cancel("Gemini Live disconnected. Check the window before trying again.");
                    return;
            }
        }
    }

    private void HoldForSpeech()
    {
        if (!executing) return;
        if (!barge.Held) barge.Activity(LiveGate.Source.User);
        speaker?.SpeakAsyncCancelAll();
        if (!heardWords) Fill("");
        running?.Cancel();
    }

    // One recognizer stays up for the whole desktop run. A second tap is not installed.
    private void StartLiveEar()
    {
        if (listener != null || gemini != null) return;
        SpeechRecognitionEngine? engine = null;
        try
        {
            engine = new SpeechRecognitionEngine(System.Globalization.CultureInfo.GetCultureInfo("en-US"));
            engine.SetInputToDefaultAudioDevice();
            SpeechTurn.Configure(engine, []);
            var turn = new SpeechTurn();
            // Capture a stable identity: engine is cleared on successful ownership
            // transfer. Capturing that variable silently disables interruption.
            var active = engine;
            active.AudioLevelUpdated += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != active || !executing) return;
                if (barge.SamplePercent(args.AudioLevel) == LiveGate.Sample.Onset) HoldForSpeech();
            });
            active.SpeechHypothesized += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != active) return;
                Hear(turn, args.Result?.Text);
            });
            active.SpeechRecognized += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != active) return;
                Hear(turn, args.Result?.Text);
                if (listener == active && barge.Held) FinishCorrection();
            });
            engine.RecognizeAsync(RecognizeMode.Multiple);
            listener = engine;
            backgroundEar = true;
            engine = null;
        }
        catch (Exception)
        {
            engine?.Dispose();
        }
    }

    private string CorrectionHint => heardWords
        ? "Paused. Check the words, then press Enter to preview."
        : "Paused. Enter a new command to continue.";

    private void FinishCorrection()
    {
        StopRecognizer();
        if (!executing) Report(CorrectionHint);
    }

    private void Hear(SpeechTurn turn, string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        if (executing) HoldForSpeech();
        heardWords = false;
        Fill("");
        try
        {
            var command = turn.Receive(text);
            if (command?.Kind == Operation.Stop) { Cancel("Stopped."); return; }
            if (command == null) return;
            heardWords = true;
            Fill(text, requireReview: true, dictatedLocally: true);
        }
        catch (InvalidOperationException) { /* Incomplete corrections cannot revive a prior action. */ }
    }

    private async Task<FrontWindow> RestoreTargetAsync(FrontWindow window, CancellationToken token)
    {
        Hide();
        var activated = await FrontWindow.ActivateWindowAsync(window.Handle, token);
        token.ThrowIfCancellationRequested();
        target = activated;
        LocalTiming.Mark(TimingStage.ForegroundReady);
        return activated;
    }

    private void BeginVoiceTurn(object sender, RoutedEventArgs e, bool fromRemote)
    {
        voiceSender = sender;
        voiceArgs = e;
        voiceFromRemote = fromRemote;
        earlyStartedText = null;
        earlyStableText = "";
        earlyStableCount = 0;
        dispatchedClauseCores.Clear();
        streamingClauseQueue.Clear();
    }

    private async Task WatchRecorderPartialsAsync(RemoteVoiceRecorder recorder, int finalTier, CancellationToken token)
    {
        int partialTier = LocalWhisperAsr.FastPartialTier();
        if (!LocalWhisperAsr.IsModelDownloaded(partialTier) && !LocalWhisperAsr.IsModelDownloaded(finalTier))
            return;
        if (!LocalWhisperAsr.IsModelDownloaded(partialTier)) partialTier = finalTier;
        while (!token.IsCancellationRequested && remoteRecorder == recorder)
        {
            try { await Task.Delay(450, token); }
            catch (OperationCanceledException) { return; }
            if (!recorder.HeardSpeech) continue;
            byte[]? snap = recorder.SnapshotCaptured();
            if (snap == null || snap.Length < 8000) continue;
            string partial;
            try
            {
                partial = await LocalWhisperAsr.TranscribePcm16Async(
                    snap, partialTier, settings.SpeechLanguage.SelectedIndex, null, token);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception) { continue; }
            if (string.IsNullOrWhiteSpace(partial) || remoteRecorder != recorder) continue;
            await Dispatcher.InvokeAsync(() =>
            {
                if (remoteRecorder != recorder) return;
                ConsiderPartialSpeech(partial);
            });
        }
    }

    private void EnqueueStreamingClause(string clauseRaw, string executable)
    {
        string core = EarlyIntent.ClauseCoreKey(clauseRaw);
        if (core.Length == 0 || EarlyIntent.IsClauseAlreadyDispatched(clauseRaw, dispatchedClauseCores))
            return;
        dispatchedClauseCores.Add(core);
        streamingClauseQueue.Enqueue(executable);
        earlyStartedText = executable;
        remoteRecorder?.KeepOpenForRemainder();
        if (!streamingWorkerRunning)
            _ = DrainStreamingClauseQueueAsync();
    }

    private async Task DrainStreamingClauseQueueAsync()
    {
        streamingWorkerRunning = true;
        var cts = new CancellationTokenSource();
        streamingWorkerCts = cts;
        var token = cts.Token;
        string lastLabel = "Done.";
        try
        {
            ArmStreamingControls();
            while (streamingClauseQueue.Count > 0 && !token.IsCancellationRequested)
            {
                string stepCmd = streamingClauseQueue.Dequeue();
                lastLabel = await ExecuteStreamingStepAsync(stepCmd, token);
                if (remoteRecorder != null)
                    desktopHud.ShowListening(lastLabel.Length > 28 ? lastLabel[..28] + "…" : lastLabel, settings.Animate);
                else
                    ShowHudActing(lastLabel.Length > 28 ? lastLabel[..28] + "…" : lastLabel, settings.Animate);
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception err)
        {
            if (remoteRecorder == null && !handsFreeLoop)
                Report(Describe(err));
            else
                ShowHudActing(Describe(err), settings.Animate);
        }
        finally
        {
            if (streamingWorkerCts == cts)
            {
                streamingWorkerCts = null;
                streamingWorkerRunning = false;
                DisarmStreamingControls();
            }
            cts.Dispose();
            // Once all spoken clauses finish, keep listening seamlessly!
            if (liveMic != null && !token.IsCancellationRequested)
                desktopHud.ShowListening(lastLabel.Length > 28 ? lastLabel[..28] + "…" : lastLabel, settings.Animate);
            else if (remoteRecorder == null && voiceWork == null && handsFreeLoop && !token.IsCancellationRequested)
                ScheduleNextVoiceTurn(voiceSender ?? this, voiceArgs ?? new RoutedEventArgs());
        }
    }

    private async Task<string> ExecuteStreamingStepAsync(string stepCmd, CancellationToken token)
    {
        conversationMemory.Add("action", $"Started: {stepCmd}");
        // 1. Instant native browser/tab shortcuts (10 ms, zero LLM delay)
        if (EarlyIntent.TryBrowserShortcut(stepCmd, out string scCmd, out string scLabel))
        {
            desktopHud.ClearSubtitle();
            var sc = Command.Parse(scCmd);
            var win = target?.Refresh() ?? FrontWindow.Current() ?? FrontWindow.TopExternal();
            if (win != null && sc.Shortcut != null)
            {
                ShowHudActing($"{scLabel}…", settings.Animate);
                for (int attempt = 0; attempt < 2; attempt++)
                {
                    try
                    {
                        win = await FrontWindow.ActivateWindowAsync(win.Handle, token);
                        target = win;
                        await win.SendShortcutAsync(sc.Shortcut, () => token.ThrowIfCancellationRequested(), token);
                        break;
                    }
                    catch (InvalidOperationException) when (attempt == 0)
                    {
                        // Wait briefly for newly launched app focus to settle instead of failing the step.
                        await Task.Delay(280, token);
                        win = FrontWindow.Current() ?? FrontWindow.TopExternal() ?? win;
                    }
                }
                await Task.Delay(220, token);
                if (FrontWindow.Current() is { } afterWin) target = afterWin;
                return scLabel;
            }
        }

        Command parsed;
        try { parsed = Command.Parse(stepCmd); }
        catch (InvalidOperationException)
        {
            if (model is TextModel tm)
            {
                ShowHudActing("Thinking…", settings.Animate);
                var res = await DesktopAgent.RunAutonomousAsync(
                    stepCmd, tm, agentOverlay,
                    guideMode: settings.GuideMode.IsChecked == true,
                    getTargetWindow: () => target,
                    setTargetWindow: w => target = w,
                    progress: msg => Dispatcher.InvokeAsync(() => ShowHudActing(msg, settings.Animate)),
                    token: token, previousExchange: conversationMemory.LastExchange() ?? previous,
                    conversationHistory: conversationMemory.Snapshot());
                if (res.IsQuestion)
                {
                    conversationMemory.PendingQuestion = new PendingQuestionState(stepCmd, res.Message, res.Trace.ToArray());
                    conversationMemory.Add("assistant", res.Message);
                    if (settings.Speak.IsChecked == true)
                        SpeakAnswer(res.Message, resumeVoiceAfter: true);
                    return res.Message;
                }
                conversationMemory.Add(res.IsReply ? "assistant" : "action", res.Message);
                return res.Message;
            }
            return stepCmd;
        }

        // 2. App Launch / Open URL
        if (parsed.Kind == Operation.Open)
        {
            ShowHudActing($"Opening {parsed.Text}…", settings.Animate);
            AppLauncher.OpenUrlDefault(parsed.Text);
            await Task.Delay(450, token);
            if (FrontWindow.Current() is { } win) target = win;
            return $"Opened {parsed.Text}";
        }
        if (parsed.Kind == Operation.Launch ||
            (parsed.Kind == Operation.Click && LooksLikeOpenAppRequest(stepCmd) && IsUnambiguousAppLaunch(parsed.Text)))
        {
            string appName = parsed.Text;
            ShowHudActing($"Opening {appName}…", settings.Animate);
            var (opened, launched) = await AppLauncher.LaunchOrSwitchAsync(
                appName, url: null, newWindow: false, TimeSpan.FromSeconds(18), token);
            target = opened;
            await Task.Delay(280, token);
            return launched ? $"Opened {opened.ProcessName}" : $"Switched to {opened.ProcessName}";
        }

        // 3. Direct search query in current app
        if (DesktopAgent.TrySearchQuery(stepCmd) is { } searchQ)
        {
            ShowHudActing($"Searching {searchQ}…", settings.Animate);
            return await SearchInFrontAppAsync(searchQ, token);
        }

        // 4. Direct UI action (Click / Type / Press / Scroll)
        var activeWin = target?.Refresh() ?? FrontWindow.Current() ?? FrontWindow.TopExternal();
        if (activeWin != null)
        {
            activeWin = await FrontWindow.ActivateWindowAsync(activeWin.Handle, token);
            target = activeWin;
            if (parsed.Kind == Operation.Press && parsed.Shortcut != null)
            {
                ShowHudActing($"Pressing {parsed.Shortcut.Label}…", settings.Animate);
                await activeWin.SendShortcutAsync(parsed.Shortcut, () => token.ThrowIfCancellationRequested(), token);
                await Task.Delay(180, token);
                return $"Pressed {parsed.Shortcut.Label}";
            }
            if (parsed.Kind == Operation.Type && !string.IsNullOrWhiteSpace(parsed.Text))
            {
                ShowHudActing("Typing…", settings.Animate);
                await activeWin.TypeDirectAsync(parsed.Text, () => token.ThrowIfCancellationRequested(), token);
                return "Typed text";
            }
            var proposal = await Review.PrepareAsync(parsed, activeWin, model, token);
            ShowHudActing(parsed.Summary, settings.Animate);
            return await proposal.RunAsync(_ => { }, token);
        }

        return "No window open.";
    }

    private void ConsiderPartialSpeech(string partial)
    {
        if (string.IsNullOrWhiteSpace(partial)) return;
        Fill(partial, requireReview: false);
        if (desktopHud.IsVisible)
        {
            string shown = partial.Length > 30 ? "…" + partial[^29..] : partial;
            desktopHud.ShowListening(shown, settings.Animate);
        }
        if (EarlyIntent.IsStop(partial))
        {
            Fill("");
            Cancel("Stopped.");
            return;
        }
        if (model is LayaModel) return;
        // Only abort active queue on explicit user stop words — NEVER abort just because
        // Whisper slightly reworded the beginning or the user added "然后..."!
        var readyClauses = EarlyIntent.ExtractReadyClauses(partial, isFinal: false, dispatchedClauseCores, out string? tail);
        foreach (string clauseExec in readyClauses)
            EnqueueStreamingClause(clauseExec, clauseExec);

        if (string.IsNullOrWhiteSpace(tail))
        {
            earlyStableCount = 0;
            return;
        }
        if (!EarlyIntent.IsActionableClause(tail, out string tailExec) ||
            EarlyIntent.IsClauseAlreadyDispatched(tail, dispatchedClauseCores))
        {
            earlyStableCount = 0;
            return;
        }
        if (EarlyIntent.SameCommand(tailExec, earlyStableText)) earlyStableCount++;
        else
        {
            earlyStableText = tailExec;
            earlyStableCount = 1;
        }
        // Browser shortcuts trigger after just 1 clear read; other actions after 2 steady reads (~900ms)
        int needed = EarlyIntent.TryBrowserShortcut(tail, out _, out _) ? 1 : 2;
        if (earlyStableCount < needed) return;
        EnqueueStreamingClause(tail, tailExec);
        earlyStableText = "";
        earlyStableCount = 0;
    }

    private void FinishSpokenTranscript(string transcript, object sender, RoutedEventArgs e, LocalTiming.Round? micTiming, bool fromRemoteVoice)
    {
        if (string.IsNullOrWhiteSpace(transcript))
        {
            if (dispatchedClauseCores.Count > 0) return;
            if (handsFreeLoop) { ScheduleNextVoiceTurn(sender, e, afterEmpty: true); return; }
            Cancel("No speech recognized. Try again.");
            return;
        }
        handsFreeEmptyCount = 0;
        string spoken = transcript.Trim();
        if (EarlyIntent.IsStop(spoken))
        {
            Fill("");
            Cancel("Stopped.");
            return;
        }

        if (model is LayaModel)
        {
            dispatchedClauseCores.Clear();
            Fill(spoken, requireReview: false, dictatedLocally: true);
            StartPreview(sender, e, micTiming, fromRemoteVoice);
            return;
        }

        // If we already began executing clauses incrementally while speaking, enqueue ONLY
        // the remaining undispatched tail clauses — NEVER cancel or restart from scratch!
        if (dispatchedClauseCores.Count > 0)
        {
            var remaining = EarlyIntent.ExtractReadyClauses(spoken, isFinal: true, dispatchedClauseCores, out _);
            foreach (string clauseExec in remaining)
                EnqueueStreamingClause(clauseExec, clauseExec);
            if (!streamingWorkerRunning && handsFreeLoop)
                ScheduleNextVoiceTurn(sender, e);
            return;
        }

        // Single-clause final transcript: instant browser shortcut or standard full router!
        var clauses = EarlyIntent.ExtractReadyClauses(spoken, isFinal: true, dispatchedClauseCores, out _);
        if (clauses.Count >= 2 || (clauses.Count == 1 && EarlyIntent.TryBrowserShortcut(clauses[0], out _, out _)))
        {
            foreach (string clauseExec in clauses)
                EnqueueStreamingClause(clauseExec, clauseExec);
            return;
        }

        Fill(spoken, requireReview: false, dictatedLocally: true);
        StartPreview(sender, e, micTiming, fromRemoteVoice);
    }

    private async Task<string> TranscribeWithCloudAsync(byte[] pcm, CancellationToken token)
    {
        var config = RemoteAsr.ResolveBestNeuralAsr(ResolveAsrUrl(), activeProviderId)
            ?? throw new InvalidOperationException("No speech recognized. Try again.");
        byte[] wav = RemoteAsr.WrapPcm16ToWav(pcm, 16000);
        var asr = new RemoteAsr(config.Url, model: config.Model, apiKey: config.ApiKey, kind: config.Kind, fallbackModel: config.FallbackModel);
        return await asr.TranscribeWavAsync(wav, language: SelectedAsrLanguageCode(), token);
    }

    private static string Describe(Exception error) => error switch
    {
        InvalidOperationException => error.Message,
        TimeoutException => "The window took too long to respond.",
        OperationCanceledException => "Operation timed out.",
        _ => "Unable to complete this request. Check the window and try again."
    };
}
