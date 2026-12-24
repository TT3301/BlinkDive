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
    private const string QuitEventName = InstanceLauncher.QuitEventName;

    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Length == 3 && args[0] == "--cursor-watchdog" &&
            int.TryParse(args[1], out int watchdogParent))
        {
            return SystemCursorGuard.RunWatchdog(watchdogParent, args[2]);
        }
        if (args is ["--mcp", ..])
        {
            // Permit the protocol handshake even before setup. CodexTools
            // gates every desktop observation/action and session grant.
            CodexTools.Run();
            return 0;
        }
        if (args.Length == 3 && args[0] == "--reset-after" && int.TryParse(args[1], out int previousPid))
        {
            // Only this app's explicitly confirmed, one-time reset can reach cleanup.
            string nonce = Preferences.ReadString("PendingResetNonce");
            if (nonce.Length != 32 || nonce != args[2]) return 2;
            try
            {
                try { using var previous = System.Diagnostics.Process.GetProcessById(previousPid); if (!previous.WaitForExit(30000)) throw new InvalidOperationException("App did not exit."); }
                catch (ArgumentException) { }
                if (Preferences.ReadString("PendingResetNonce") != nonce) return 2;
                ClearOwnedAppData();
                if (!StartSetup.ShouldShow()) throw new InvalidOperationException("Reset did not clear setup.");
            }
            catch (Exception)
            {
                System.Windows.MessageBox.Show("BlinkDive reset could not finish. Restart the app and retry the reset.");
                return 2;
            }
            args = [];
        }
        bool replaceOlderFlag = args.Any(a => a.Equals("--replace-older", StringComparison.OrdinalIgnoreCase));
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
            var single = new Mutex(true, @"Local\BlinkDive.Windows", out bool first);
            if (!first)
            {
                bool handedOff = TryReplaceOlderInstance(ref single, replaceOlderFlag);
                if (!handedOff)
                {
                    single.Dispose();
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
            }
            using (single)
            {
                var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
                StartupLog.InstallHandlers(app, interactive: true);
                // Run onboarding before constructing or exposing the command bar,
                // hotkeys, tray menu, or remote connections. Avoid nested modal
                // reentrancy during WPF's native window initialization.
                if (StartSetup.ShouldShow())
                {
                    var setup = new StartSetup(previewOnly: false);
                    if (setup.ShowDialog() != true || StartSetup.ShouldShow())
                    {
                        app.Shutdown();
                        return 0;
                    }
                }
                var bar = new Bar();
                app.MainWindow = bar;
                app.Run(bar);
                return 0;
            }
        }
        catch (Exception error)
        {
            StartupLog.Write("Bar.Main", error);
            StartupLog.ShowFatalDialog(error);
            return error.HResult != 0 ? error.HResult : 1;
        }
    }

    private static bool TryReplaceOlderInstance(ref Mutex single, bool autoReplace)
    {
        try
        {
            string selfPath = Environment.ProcessPath ?? "";
            if (string.IsNullOrWhiteSpace(selfPath) || !File.Exists(selfPath)) return false;
            var selfVersion = InstanceLauncher.ReadAssemblyVersion();
            var selfWriteUtc = File.GetLastWriteTimeUtc(selfPath);
            var older = InstanceLauncher.FindOtherDesktopInstances(Environment.ProcessId)
                .Where(inst => InstanceLauncher.ShouldReplaceExisting(
                    selfVersion, selfWriteUtc, selfPath, inst.Version, inst.LastWriteUtc, inst.ExecutablePath))
                .ToList();
            if (older.Count == 0) return false;

            string oldDesc = string.Join(", ", older.Select(o => $"v{o.Version} (PID {o.Pid})"));
            StartupLog.Write("startup", $"older_instance_detected self=v{selfVersion} ({selfPath}) older={oldDesc}");

            if (!autoReplace)
            {
                int lang = Preferences.Read("AppLanguage", 1);
                string message = AppUiLocale.T(
                    lang,
                    $"An older BlinkDive instance is already running ({oldDesc}).\nClose it and launch this newer version (v{selfVersion})?",
                    $"偵測到舊版 BlinkDive 正在背景執行（{oldDesc}）。\n要關閉舊版並啟動目前最新版本（v{selfVersion}）嗎？",
                    $"检测到旧版 BlinkDive 正在后台运行（{oldDesc}）。\n要关闭旧版并启动当前最新版本（v{selfVersion}）吗？");
                if (MessageBox.Show(message, "BlinkDive", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
                    return false;
            }

            try
            {
                if (EventWaitHandle.TryOpenExisting(QuitEventName, out var quitEvent))
                {
                    using (quitEvent) quitEvent.Set();
                }
            }
            catch (Exception) { }

            var waitSw = Stopwatch.StartNew();
            while (waitSw.Elapsed < TimeSpan.FromSeconds(2.5))
            {
                if (older.All(o => { try { using var p = Process.GetProcessById(o.Pid); return p.HasExited; } catch { return true; } }))
                    break;
                Thread.Sleep(100);
            }

            foreach (var inst in older)
            {
                try
                {
                    using var proc = Process.GetProcessById(inst.Pid);
                    if (!proc.HasExited)
                    {
                        proc.Kill(entireProcessTree: false);
                        proc.WaitForExit(2000);
                    }
                }
                catch (Exception) { }
            }

            single.Dispose();
            single = new Mutex(true, @"Local\BlinkDive.Windows", out bool acquired);
            if (acquired) return true;
            try
            {
                return single.WaitOne(TimeSpan.FromSeconds(2));
            }
            catch (AbandonedMutexException)
            {
                return true;
            }
        }
        catch (Exception err)
        {
            StartupLog.Write("startup", $"replace_older_failed: {err.Message}");
            return false;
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
    private EventWaitHandle? quitEvent;
    private RegisteredWaitHandle? quitWait;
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
    private readonly SessionContext sessionContext = new();
    private LiveMicStream? liveMic;
    private (FrontWindow Window, string Goal)? voiceGame;
    private int liveMicPartialBusy;
    private string liveLastPartialText = "";
    private string liveLastCorrectionText = "";
    private AsrCoordinator? asrCoordinator;
    private readonly DispatcherTimer asrStatusTimer = new() { Interval = TimeSpan.FromMilliseconds(200) };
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
                quitEvent = new EventWaitHandle(false, EventResetMode.AutoReset, QuitEventName);
                quitWait = ThreadPool.RegisterWaitForSingleObject(
                    quitEvent,
                    (_, _) => Dispatcher.InvokeAsync(() =>
                    {
                        if (!quitting) QuitApplication();
                    }),
                    null,
                    Timeout.Infinite,
                    executeOnlyOnce: false);
            }
            catch (Exception) { }
        }
        asrStatusTimer.Tick += (_, _) => UpdateAsrProgressUi();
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
        settings.ResetAllDataRequested += ResetAllDataAndRestart;
        Loaded += (_, _) =>
        {
            if (!preview && !SkipFirstRunSetup)
            {
                ScheduleLaunchUpdateCheck();
                Dispatcher.InvokeAsync(() =>
                {
                    if (!quitting && IsVisible)
                        screenEdgeGlow.ShowStartupPulse(target?.Handle ?? handle, settings.Animate);
                }, DispatcherPriority.Loaded);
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
        // Wait for button-up before locking again so Windows never keeps
        // the physical button held across a resume.
        desktopHud.Live.ControlActionBtn.Click += (_, _) => UserTakeover.ResumeFromUser();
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
        Disconnect(clearSavedKey: false);
        deferredConnectionsRestored = false;
        RestoreDeferredConnections();
        ApplyCustomizationToBarAndHud();
        ScheduleLaunchUpdateCheck();
    }

    private void ResetAllDataAndRestart()
    {
        try
        {
            Cancel();
            Disconnect(clearSavedKey: false);
            StopHandsFreeLoop();
            ApplyLaunchAtLogin(false);
            // The UI confirms before this nonce is generated. The old process
            // must exit, releasing its file handles, before destructive cleanup.
            string nonce = Guid.NewGuid().ToString("N");
            Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", "PendingResetNonce", nonce);
            string exe = Environment.ProcessPath ?? throw new InvalidOperationException("App path unavailable.");
            var start = new System.Diagnostics.ProcessStartInfo(exe) { UseShellExecute = false };
            start.ArgumentList.Add("--reset-after"); start.ArgumentList.Add(Environment.ProcessId.ToString()); start.ArgumentList.Add(nonce);
            System.Diagnostics.Process.Start(start);
            QuitApplication();
        }
        catch (Exception)
        {
            settings.ShowFeedback("Could not start reset. Your data has not been reported as cleared.");
        }
    }

    private static void ClearOwnedAppData()
    {
        ResetDataScope.Clear(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BlinkDive"));
        using (var run = Registry.CurrentUser.OpenSubKey(RunKeyPath, writable:true)) run?.DeleteValue("BlinkDive",throwOnMissingValue:false);
        Registry.CurrentUser.DeleteSubKeyTree(@"Software\BlinkDive", throwOnMissingSubKey: false);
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
        settings.ShortcutHint.Text = settings.Shortcut = $"{shortcut} to show   ·   Esc to exit control   ·   F11 full screen";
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
        settings.ShortcutHint.Text = settings.Shortcut = $"{shortcut} to show   ·   Esc to exit control   ·   F11 full screen";
        settings.UpdateShortcutDisplay(activeShortcut);
        CloseButton.ToolTip = AppUiLocale.T(settings.SelectedAppLanguage, $"Hide to tray ({shortcut})", $"縮小至系統匣（{shortcut}）", $"最小化到托盘（{shortcut}）");
        UpdateTrayLocalization();
        var overlay = new WindowInteropHelper(ring).EnsureHandle();
        Native.SetWindowLongPtrW(overlay, -20, Native.GetWindowLongPtrW(overlay, -20) | 0x08000020);
        watch.Start();
        UserTakeover.StateChanged = state => Dispatcher.InvokeAsync(() =>
        {
            if (state != UserTakeover.State || quitting) return;
            nint monTarget = target?.Handle ?? handle;
            switch (state)
            {
                case ControlSessionState.Active:
                    controlHintTimer.Stop();
                    screenEdgeGlow.ShowActive(monTarget, settings.Animate);
                    if (desktopHud.Live.ControlActionBtn.IsVisible) desktopHud.ShowActing(lastActingLabel, settings.Animate);
                    break;
                case ControlSessionState.Paused:
                    StopGemini();
                    StopLiveMic();
                    controlHintTimer.Stop();
                    agentOverlay.HideCursor();
                    screenEdgeGlow.ShowPaused(monTarget, settings.Animate);
                    desktopHud.ShowPaused(PauseKeyConfig.PausedHint(settings.SelectedAppLanguage), settings.Animate);
                    break;
                case ControlSessionState.Idle:
                    controlHintTimer.Stop();
                    agentOverlay.HideCursor();
                    screenEdgeGlow.HideGlow(settings.Animate);
                    if (desktopHud.Live.ControlActionBtn.IsVisible) desktopHud.HideHud();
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
            if (UserTakeover.Armed) Cancel("Stopped.");
        }, DispatcherPriority.Send);
        Position();
        Report("");
    }

    protected override void OnClosed(EventArgs e)
    {
        watch.Stop();
        asrStatusTimer.Stop();
        controlHintTimer.Stop();
        try { showWait?.Unregister(null); } catch (Exception) { }
        try { showEvent?.Dispose(); } catch (Exception) { }
        try { quitWait?.Unregister(null); } catch (Exception) { }
        try { quitEvent?.Dispose(); } catch (Exception) { }
        // Quit can come from the tray while the panel is hidden during a review.
        executing = false;
        UserTakeover.End();
        SystemCursorGuard.Restore();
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
        Surface.Visibility = Visibility.Visible;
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

    private void ArmStreamingControls()
    {
        executing = true;
        autonomousRunning = true;
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
    }

    private void DisarmStreamingControls()
    {
        if (!executing) return;
        executing = false;
        autonomousRunning = false;
        UserTakeover.End();
    }

    private void ShowHudActing(string text, bool animate)
    {
        lastActingLabel = text;
        if (UserTakeover.Paused || controlHintTimer.IsEnabled) return;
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
            Dismiss();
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
        bool returnFocus = KeepFocusModeValue() == 2;
        if (!IsVisible)
        {
            if (returnFocus) ShowActivated = false;
            Show();
            ShowActivated = true;
        }
        UpdateLayout();
        Position();
        if (returnFocus)
        {
            if (target != null) Native.SetForegroundWindow(target.Handle);
        }
        else
        {
            Activate();
        }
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
                {
                    if (message.Length > 34)
                    {
                        int lang = settings.SelectedAppLanguage;
                        if (liveMic != null)
                            desktopHud.ShowListening(AppUiLocale.T(lang, "Listening…", "聆聽中…", "聆听中…"), settings.Animate, subtitle: message);
                        else
                        {
                            ShowHudActing(AppUiLocale.T(lang, "Notice", "提示", "提示"), settings.Animate);
                            desktopHud.Live.ShowSubtitle(message, stream: false);
                        }
                    }
                    else
                    {
                        ShowHudActing(message, settings.Animate);
                    }
                }
                UpdateActions();
                return;
            }
            Live.Reset();
            Live.Visibility = Visibility.Collapsed;
            if (message == "Stopped.") desktopHud.ShowStopped(settings.Animate);
            else desktopHud.HideHud();
            agentOverlay.HideAll();
            Surface.Visibility = Visibility.Visible;
            int keepFocus = KeepFocusModeValue();
            if (keepFocus == 2)
            {
                if (review == null && running == null && target != null)
                    Native.SetForegroundWindow(target.Handle);
            }
            else if (keepFocus == 1 && review == null && running == null)
            {
                if (!IsVisible) { Show(); Position(); }
                Activate();
                Input.Focus();
            }
            else if (IsActive) Input.Focus();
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
        bool asrBusy = asrCoordinator?.IsBusy == true;
        bool active = running != null || review != null || listener != null || winRtSpeech != null || remoteRecorder != null || liveMic != null || streamingWorkerRunning || asrBusy || speaker != null || gemini != null || voiceWork != null;
        bool empty = string.IsNullOrWhiteSpace(Input.Text);
        Voice.Visibility = active ? Visibility.Collapsed : Visibility.Visible;
        Submit.Visibility = !active && !empty ? Visibility.Visible : Visibility.Collapsed;
        Halt.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
        CloseButton.Visibility = !active && empty ? Visibility.Visible : Visibility.Collapsed;
        int lang = settings.SelectedAppLanguage;
        if (asrBusy)
        {
            string cancelTip = AppUiLocale.T(lang, "Cancel recognition (Esc)", "取消辨識 (Esc)", "取消识别 (Esc)");
            desktopHud.Live.SetStopButtonHint(cancelTip, cancelTip);
            Live.SetStopButtonHint(cancelTip, cancelTip);
        }
        else
        {
            string stopTip = AppUiLocale.T(lang, "Stop", "停止", "停止");
            desktopHud.Live.SetStopButtonHint($"{stopTip} (Esc)", stopTip);
            Live.SetStopButtonHint($"{stopTip} (Esc)", stopTip);
        }
    }

    private static int KeepFocusModeValue() => Math.Clamp(Preferences.Read("KeepFocusMode", 0), 0, 2);

    private void ShowActivity(string text, bool microphone = false)
    {
        if (UserTakeover.Paused) return;
        AnswerCard.Visibility = Visibility.Collapsed;
        bool pinInBar = barPinnedDuringRun || KeepFocusModeValue() == 1;
        if (!pinInBar)
            Surface.Visibility = Visibility.Collapsed;
        else if (!IsVisible)
        {
            Show();
            Position();
        }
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
        asrStatusTimer.Stop();
        var oldCoord = asrCoordinator;
        asrCoordinator = null;
        oldCoord?.CancelAll();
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
        voiceGame = null;
        streamingClauseQueue.Clear();
        var scts = streamingWorkerCts;
        streamingWorkerCts = null;
        scts?.Cancel();
        scts?.Dispose();
        streamingWorkerRunning = false;

        var activeRun = running;
        running = null;
        activeRun?.Cancel();
        autonomousRunning = false;
        if (executing)
        {
            executing = false;
            UserTakeover.End();
        }
    }

    private void StopStreamingQueue()
    {
        voiceGame = null;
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
                    liveMic != null || streamingWorkerRunning || running != null || review != null || remoteRecorder != null || winRtSpeech != null || listener != null || gemini != null || speaker != null)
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
            if (asrCoordinator?.IsBusy == true)
            {
                asrCoordinator.CancelAll();
                UpdateAsrProgressUi();
            }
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
        var coord = new AsrCoordinator(
            transcribe: async (pcm, token, reportPhase) =>
            {
                string transcript = await TranscribeLiveSegmentAsync(pcm, isPartial: false, token, reportPhase).ConfigureAwait(false);
                if (string.IsNullOrWhiteSpace(transcript) && !string.IsNullOrWhiteSpace(liveLastPartialText))
                {
                    StartupLog.Write("voice", $"rescued_partial={liveLastPartialText}");
                    transcript = liveLastPartialText;
                }
                return transcript;
            },
            onCompleted: text => Dispatcher.InvokeAsync(() =>
            {
                if (liveMic != mic) return;
                HandleLiveFinalSpeech(text, sender, e);
            }),
            onError: errMsg => Dispatcher.InvokeAsync(() =>
            {
                if (liveMic != mic) return;
                StartupLog.Write("voice", $"final_err={errMsg}");
                desktopHud.ShowListening("Listening…", settings.Animate, subtitle: errMsg);
            }),
            onStatus: _ => Dispatcher.InvokeAsync(() =>
            {
                if (liveMic == mic || asrCoordinator?.IsBusy == true) UpdateAsrProgressUi();
            }),
            onCancelled: () => Dispatcher.InvokeAsync(() =>
            {
                int lang = settings.SelectedAppLanguage;
                string msg = AppUiLocale.T(lang, "Recognition cancelled.", "已取消辨識。", "已取消识别。");
                if (liveMic == mic)
                    desktopHud.ShowListening("Listening…", settings.Animate, subtitle: msg);
                else if (desktopHud.IsVisible)
                    desktopHud.ShowActing(msg, settings.Animate);
                UpdateActions();
            }));
        asrCoordinator = coord;
        asrStatusTimer.Start();
        liveMic = mic;
        mic.Start();
        string? startNotice = null;
        if (settings.LiveVoice.SelectedIndex == 2)
        {
            int lang = settings.SelectedAppLanguage;
            if (!ChatGPTAccount.HasCodexVoiceConsent())
            {
                StartupLog.Write("voice", "codex_voice_consent_off");
                startNotice = AppUiLocale.T(
                    lang,
                    "ChatGPT Voice mic consent is OFF (Settings → Voice). Using local Whisper for now.",
                    "ChatGPT 語音尚未開啟麥克風授權（設定 → 語音與控制），暫時改用本機 Whisper。",
                    "ChatGPT 语音尚未开启麦克风授权（设置 → 语音与控制），暂时改用本地 Whisper。");
            }
            else if (!ChatGPTAccount.HasCodexOrSavedSession())
            {
                StartupLog.Write("voice", "codex_voice_no_session");
                startNotice = AppUiLocale.T(
                    lang,
                    "Not signed in to ChatGPT (Settings → Models). Using local Whisper for now.",
                    "尚未登入 ChatGPT（設定 → AI 模型），暫時改用本機 Whisper。",
                    "尚未登录 ChatGPT（设置 → AI 模型），暂时改用本地 Whisper。");
            }
        }
        if (startNotice != null)
            desktopHud.ShowListening("Listening…", settings.Animate, subtitle: startNotice);
        else
            ShowActivity("Listening…", microphone: true);
    }

    private sealed record VoiceRuntimeConfig(int LiveVoiceMode, int WhisperTier, int SpeechLanguageIndex, string? CustomAsrUrl, string? AsrLanguageCode);
    private volatile VoiceRuntimeConfig? liveVoiceConfig;
    private int liveMicFinalBusy;

    private string FormatAsrStatusText(AsrProgressSnapshot snap)
    {
        int lang = settings.SelectedAppLanguage;
        if (snap.Phase == AsrPhase.Cancelling)
            return AppUiLocale.T(lang, "Cancelling recognition…", "正在取消辨識…", "正在取消识别…");
        return AppUiLocale.T(lang, "One moment…", "稍等一下…", "稍等一下…");
    }

    private void UpdateAsrProgressUi()
    {
        var coord = asrCoordinator;
        if (coord == null) { asrStatusTimer.Stop(); return; }
        var snap = coord.Snapshot();
        if (snap.Phase == AsrPhase.Idle)
        {
            UpdateActions();
            return;
        }
        string text = FormatAsrStatusText(snap);
        if (streamingWorkerRunning)
            desktopHud.Live.ShowSubtitle(text, stream: false);
        else
            ShowHudActing(text, settings.Animate);
        UpdateActions();
    }

    private async Task<string> TranscribeLiveSegmentAsync(
        byte[] pcm,
        bool isPartial,
        CancellationToken token,
        Action<AsrPhase, string, string?>? onPhase = null)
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
                pcm, fastTier, cfg.SpeechLanguageIndex, null, token, isPartial: true);
        }

        string? fallbackNote = null;

        // Final pass uses the user's selected engine with seamless local Whisper fallback.
        if (cfg.LiveVoiceMode == 2)
        {
            if (!ChatGPTAccount.HasCodexVoiceConsent())
            {
                fallbackNote = "consent off";
            }
            else
            {
                var gpt = (model as ChatGPTAccount) ?? ChatGPTAccount.TryRestoreSaved();
                if (gpt != null)
                {
                    try
                    {
                        onPhase?.Invoke(AsrPhase.Transcribing, "ChatGPT Voice", null);
                        using var codexTimeout = CancellationTokenSource.CreateLinkedTokenSource(token);
                        codexTimeout.CancelAfter(TimeSpan.FromSeconds(12));
                        byte[] wav = RemoteAsr.WrapPcm16ToWav(pcm, 16000);
                        string text = await gpt.TranscribeWavAsync(wav, codexTimeout.Token);
                        StartupLog.Write("voice", $"codex_transcribe len={text.Length} preview={(text.Length > 40 ? text[..40] : text)}");
                        if (!string.IsNullOrWhiteSpace(text)) return text;
                        fallbackNote = "empty";
                        StartupLog.Write("voice", "codex_transcribe_empty");
                    }
                    catch (OperationCanceledException) when (token.IsCancellationRequested) { throw; }
                    catch (Exception err)
                    {
                        fallbackNote = ExtractShortAsrReason(err);
                        StartupLog.Write("voice", $"codex_transcribe_err={err.GetType().Name}: {err.Message}");
                    }
                    finally { if (gpt != model) gpt.Dispose(); }
                }
                else
                {
                    fallbackNote = "no login";
                    StartupLog.Write("voice", "codex_transcribe_no_session");
                }
            }
        }
        if (RemoteAsr.ResolveCustomAsr(cfg.CustomAsrUrl) is { } custom)
        {
            bool skipRemote = asrCoordinator?.ShouldSkipRemoteAsr() == true;
            if (skipRemote)
            {
                fallbackNote = "remote paused";
                StartupLog.Write("voice", "custom_asr skipped (circuit open)");
            }
            else
            {
                try
                {
                    onPhase?.Invoke(AsrPhase.Transcribing, "GPU ASR", null);
                    byte[] wav = RemoteAsr.WrapPcm16ToWav(pcm, 16000);
                    var asr = new RemoteAsr(custom.Url, model: custom.Model, apiKey: custom.ApiKey, kind: custom.Kind, fallbackModel: custom.FallbackModel);
                    string text = await asr.TranscribeWavAsync(wav, language: cfg.AsrLanguageCode, token);
                    asrCoordinator?.RecordRemoteSuccess();
                    StartupLog.Write("voice", $"custom_asr len={text.Length}");
                    if (!string.IsNullOrWhiteSpace(text)) return text;
                }
                catch (OperationCanceledException) when (token.IsCancellationRequested) { throw; }
                catch (Exception err)
                {
                    asrCoordinator?.RecordRemoteFailure();
                    fallbackNote = ExtractShortAsrReason(err);
                    StartupLog.Write("voice", $"custom_asr_err={err.GetType().Name}: {err.Message}");
                }
            }
        }
        if (LocalWhisperAsr.HasReadyModel())
        {
            int tier = fallbackNote != null
                ? LocalWhisperAsr.FastFallbackTier(cfg.WhisperTier)
                : cfg.WhisperTier;
            if (!LocalWhisperAsr.IsModelDownloaded(tier))
                tier = LocalWhisperAsr.FindAnyDownloadedModel()?.Index ?? 0;
            var spec = LocalWhisperAsr.GetSpec(tier);
            onPhase?.Invoke(
                fallbackNote != null ? AsrPhase.Fallback : AsrPhase.Transcribing,
                $"Whisper {spec.Key}",
                fallbackNote);
            using var localTimeout = CancellationTokenSource.CreateLinkedTokenSource(token);
            localTimeout.CancelAfter(TimeSpan.FromSeconds(18));
            try
            {
                string text = await LocalWhisperAsr.TranscribePcm16Async(
                    pcm, tier, cfg.SpeechLanguageIndex, null, localTimeout.Token, isPartial: false);
                StartupLog.Write("voice", $"local_whisper tier={tier} len={text.Length} preview={(text.Length > 40 ? text[..40] : text)}");
                return text;
            }
            catch (OperationCanceledException) when (!token.IsCancellationRequested && localTimeout.IsCancellationRequested)
            {
                throw new TimeoutException($"Local Whisper ({spec.Key}) timed out after 18s.");
            }
        }
        return "";
    }

    private async Task HandleLivePartialPcmAsync(LiveMicStream mic, byte[] pcm)
    {
        if (liveMic != mic) return;
        // Skip partial pass while silence returned OR while finalizing a segment (prevents stealing EngineLock!).
        if (!mic.IsSpeechActive || Volatile.Read(ref liveMicFinalBusy) != 0 || asrCoordinator?.IsBusy == true) return;
        if (Interlocked.CompareExchange(ref liveMicPartialBusy, 1, 0) != 0) return;
        try
        {
            string partial = await TranscribeLiveSegmentAsync(pcm, isPartial: true, CancellationToken.None);
            if (string.IsNullOrWhiteSpace(partial) || liveMic != mic || Volatile.Read(ref liveMicFinalBusy) != 0 || asrCoordinator?.IsBusy == true) return;
            liveLastPartialText = partial;
            await Dispatcher.InvokeAsync(() =>
            {
                if (liveMic != mic || asrCoordinator?.IsBusy == true) return;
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

    private Task HandleLiveFinalPcmAsync(LiveMicStream mic, byte[] pcm, object sender, RoutedEventArgs e)
    {
        if (liveMic != mic) return Task.CompletedTask;
        if (asrCoordinator is { } coord)
            coord.Submit(pcm);
        return Task.CompletedTask;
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
        if (SessionContext.IsNoiseUtterance(spoken))
        {
            StartupLog.Write("voice", $"ignored_noise spoken=\"{spoken}\"");
            if (!streamingWorkerRunning && liveMic != null)
                desktopHud.ShowListening(AppUiLocale.T(settings.SelectedAppLanguage, "Listening…", "聆聽中…", "聆听中…"), settings.Animate);
            return;
        }
        if (EarlyIntent.IsStop(spoken))
        {
            Fill("");
            Cancel("Stopped.");
            return;
        }

        if (Command.RequiresAtomicRouting(spoken) || settings.GuideMode.IsChecked == true)
        {
            CancelInFlightStepOnly();
            dispatchedClauseCores.Clear();
            conversationMemory.PendingQuestion = null;
            Fill(spoken, requireReview: false, dictatedLocally: true);
            StartPreview(sender, e, LocalTiming.Begin(), fromRemoteVoice: true, keepVoice: true);
            return;
        }

        // The voice segmenter can split "Play 2048. Keep playing until the game ends."
        if (voiceGame is { } activeGame && streamingWorkerRunning &&
            TileBoard.Requested(activeGame.Goal) && TileBoard.ContinuesPlay(spoken))
            return;

        // A spoken move can arrive while the previous move is still being verified.
        if (voiceGame is { } game && model is LayaModel && VisionAgentLoop.SpokenArrow(spoken) is { } direction)
        {
            var front = FrontWindow.Current();
            conversationMemory.PendingQuestion = null;
            CancelInFlightStepOnly();
            if (game.Window.Refresh() == null || !game.Window.SameWindow(front ?? target))
            {
                DisarmStreamingControls();
                desktopHud.ShowListening("Return to the game window to continue.", settings.Animate);
                return;
            }
            conversationMemory.Add("user", spoken);
            target = game.Window;
            _ = RunDesktopGoalWithOpenMicAsync(game.Goal, "", "", direction);
            return;
        }

        var fgContextWin = FrontWindow.Current() ?? target ?? FrontWindow.TopExternal();
        bool hasContextAction =
            DesktopAgent.TryDecomposeCompoundPlan(spoken) is not { Count: >= 2 } &&
            sessionContext.ResolveContextualAction(
                spoken,
                fgContextWin?.ProcessName,
                fgContextWin?.Title,
                name => AppLauncher.Resolve(name) != null,
                AppLauncher.ResolveFuzzyName) != null;

        // If the agent just asked a clarifying question (e.g. "Product A or B?"),
        // resume ONLY when the user is actually answering it — never hijack standalone commands!
        if (conversationMemory.PendingQuestion is { } pending)
        {
            if (hasContextAction || IsStandaloneInterruptingCommand(spoken))
            {
                StartupLog.Write("voice", $"pending_question_bypassed spoken=\"{(spoken.Length > 60 ? spoken[..60] : spoken)}\"");
                conversationMemory.PendingQuestion = null;
            }
            else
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
        }

        if (hasContextAction)
        {
            CancelInFlightStepOnly();
            dispatchedClauseCores.Clear();
            conversationMemory.Add("user", spoken);
            Fill(spoken, requireReview: false, dictatedLocally: true);
            StartPreview(sender, e, LocalTiming.Begin(), fromRemoteVoice: true, keepVoice: true);
            return;
        }

        if (model is LayaModel && DesktopAgent.IsGreetingOrIdentityQuery(spoken))
        {
            conversationMemory.PendingQuestion = null;
            conversationMemory.Add("user", spoken);
            ShowAssistantReply(spoken, BuildLayaGreetingReply(), offlinePrompt: false, fromVoice: true);
            return;
        }

        if (model is LayaModel)
        {
            CancelInFlightStepOnly();
            dispatchedClauseCores.Clear();
            if (EarlyIntent.TryExtractCorrection(spoken, out string revised)) spoken = revised;
            conversationMemory.Add("user", spoken);
            // Decompose mixed control + app + website + search tasks cleanly even on choice-only Laya!
            if (DesktopAgent.TryDecomposeCompoundPlan(spoken) != null)
            {
                Fill(spoken, requireReview: false, dictatedLocally: true);
                StartPreview(sender, e, LocalTiming.Begin(), fromRemoteVoice: true, keepVoice: true);
            }
            // Use the standard preview and confirmation path for explicit commands.
            else if (IsDirectLayaCommand(spoken))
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

        // If spoken input is a compound control + app + website + search pipeline, run it as one cohesive
        // window-aware sequence (handles Chrome profile picker -> browser window replacement cleanly!).
        if (dispatchedClauseCores.Count == 0 &&
            DesktopAgent.TryDecomposeCompoundPlan(spoken) is { Count: >= 2 } compoundSteps &&
            !TryResolveActiveVision(out _, out _) &&
            (model == null || model is LayaModel || compoundSteps.Any(s => s.Kind is CompoundStepKind.OpenWebsite or CompoundStepKind.SearchSite or CompoundStepKind.OpenSearchResult)))
        {
            Fill(spoken, requireReview: false, dictatedLocally: true);
            StartPreview(sender, e, LocalTiming.Begin(), fromRemoteVoice: true, keepVoice: true);
            return;
        }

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

    internal static bool IsStandaloneInterruptingCommand(string text) =>
        EarlyIntent.TryBrowserShortcut(text, out _, out _) ||
        EarlyIntent.TryExtractCorrection(text, out _) ||
        IsDirectLayaCommand(text);

    internal static bool IsDirectLayaCommand(string text)
    {
        if (DesktopAgent.TryDecomposeCompoundPlan(text) != null) return true;
        if (EarlyIntent.TryBrowserShortcut(text, out _, out _)) return true;
        try
        {
            var command = Command.Parse(text);
            if (command.Kind is Operation.Click or Operation.Type or Operation.Press or Operation.Launch
                or Operation.Scroll or Operation.Open or Operation.Follow ||
                command.Kind == Operation.Find && Command.StartsWithGuidance(text) ||
                DesktopAgent.TryParseCompositionalPlan(text) != null)
                return true;
            if (command.Kind == Operation.Find &&
                !DesktopAgent.IsGreetingOrIdentityQuery(text) &&
                !DesktopAgent.IsNaturalQuestionOrSentence(text) &&
                (AppLauncher.Resolve(text) != null || TargetClassifier.ResolveSite(text) != null))
                return true;
            return false;
        }
        catch (InvalidOperationException) { return false; }
    }

    private async Task RunDesktopGoalWithOpenMicAsync(string goal, string visionUrl, string visionModel, string? firstArrow = null)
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
            var window = FrontWindow.Current() ?? target ?? FrontWindow.TopExternal();
            if (planner is LayaModel && window != null && LayaModel.IsArrowGame(goal, window.ProcessName))
                voiceGame = (window, goal);
            var prior = conversationMemory.Snapshot().TakeLast(10).Select(t => $"{t.Role}: {t.Text}").ToList();
            if (sessionContext.FormatHint() is { Length: > 0 } ctxHint)
                prior.Add(ctxHint);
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
                priorHistory: prior.ToArray(), firstArrow: firstArrow);
            if (cts.IsCancellationRequested) return;

            if (result.IsQuestion)
            {
                bool armPending = planner is not LayaModel || LayaModel.IsArrowGame(goal, window?.ProcessName ?? "");
                if (armPending)
                    conversationMemory.PendingQuestion = new PendingQuestionState(goal, result.Message, result.Trace.ToArray());
                else
                    StartupLog.Write("action", $"laya_ask_no_trap goal=\"{(goal.Length > 60 ? goal[..60] : goal)}\"");
                conversationMemory.Add("assistant", result.Message);
                desktopHud.ShowListening(
                    AppUiLocale.T(settings.SelectedAppLanguage, armPending ? "Waiting for your answer…" : "Listening…", armPending ? "等待你的回答…" : "聆聽中…", armPending ? "等待你的回答…" : "聆听中…"),
                    settings.Animate, subtitle: result.Message, streamSubtitle: true);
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
                if (conversationMemory.PendingQuestion == null) voiceGame = null;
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
                desktopHud.ShowListening(
                    AppUiLocale.T(settings.SelectedAppLanguage, "Waiting for your answer…", "等待你的回答…", "等待你的回答…"),
                    settings.Animate, subtitle: result.Message, streamSubtitle: true);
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
            ShowActivity(FormatSingleShotAsrProgress("ChatGPT Voice", TimeSpan.Zero));
            var codexClock = Stopwatch.StartNew();
            using var codexProgressTimer = new CancellationTokenSource();
            var codexTick = UpdateSingleShotAsrProgressAsync(
                () => FormatSingleShotAsrProgress("ChatGPT Voice", codexClock.Elapsed),
                work.Token,
                codexProgressTimer.Token);
            string transcript;
            try
            {
                using var codexTimeout = CancellationTokenSource.CreateLinkedTokenSource(work.Token);
                codexTimeout.CancelAfter(TimeSpan.FromSeconds(12));
                byte[] wav = RemoteAsr.WrapPcm16ToWav(pcm, 16000);
                transcript = await gpt.TranscribeWavAsync(wav, codexTimeout.Token);
                StartupLog.Write("voice", $"codex_single_transcribe len={transcript.Length}");
            }
            catch (OperationCanceledException) when (work.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception err) when (LocalWhisperAsr.HasReadyModel())
            {
                StartupLog.Write("voice", $"codex_single_err={err.GetType().Name}: {err.Message}");
                codexProgressTimer.Cancel();
                try { await codexTick; } catch (OperationCanceledException) { }
                int tier = LocalWhisperAsr.FastFallbackTier(settings.WhisperModelTier.SelectedIndex);
                var spec = LocalWhisperAsr.GetSpec(tier);
                string reason = ExtractShortAsrReason(err);
                using var fbTimer = new CancellationTokenSource();
                var fbClock = Stopwatch.StartNew();
                var fbTick = UpdateSingleShotAsrProgressAsync(
                    () => FormatSingleShotFallbackProgress($"Whisper {spec.Key}", reason, fbClock.Elapsed),
                    work.Token,
                    fbTimer.Token);
                try
                {
                    using var localTimeout = CancellationTokenSource.CreateLinkedTokenSource(work.Token);
                    localTimeout.CancelAfter(TimeSpan.FromSeconds(18));
                    transcript = await LocalWhisperAsr.TranscribePcm16Async(
                        pcm, tier, settings.SpeechLanguage.SelectedIndex, null, localTimeout.Token);
                }
                finally
                {
                    fbTimer.Cancel();
                    try { await fbTick; } catch (OperationCanceledException) { }
                }
            }
            finally
            {
                codexProgressTimer.Cancel();
                try { await codexTick; } catch (OperationCanceledException) { }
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
            ShowActivity(FormatSingleShotAsrProgress("GPU ASR", TimeSpan.Zero));
            var asrClock = Stopwatch.StartNew();
            using var progressTimer = new CancellationTokenSource();
            var tickTask = UpdateSingleShotAsrProgressAsync(
                () => FormatSingleShotAsrProgress("GPU ASR", asrClock.Elapsed),
                work.Token,
                progressTimer.Token);
            string transcript;
            try
            {
                byte[] wav = RemoteAsr.WrapPcm16ToWav(pcm, 16000);
                var asr = new RemoteAsr(config.Url, model: config.Model, apiKey: config.ApiKey, kind: config.Kind, fallbackModel: config.FallbackModel);
                transcript = await asr.TranscribeWavAsync(wav, language: SelectedAsrLanguageCode(), work.Token);
            }
            catch (OperationCanceledException) when (work.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception err) when (LocalWhisperAsr.HasReadyModel())
            {
                StartupLog.Write("voice", $"single_asr_err={err.GetType().Name}: {err.Message}");
                int tier = LocalWhisperAsr.FastFallbackTier(settings.WhisperModelTier.SelectedIndex);
                var spec = LocalWhisperAsr.GetSpec(tier);
                string reason = err.Message.Contains("HTTP 500", StringComparison.OrdinalIgnoreCase) ? "HTTP 500"
                    : err is TimeoutException ? "timeout" : "error";
                progressTimer.Cancel();
                try { await tickTask; } catch (OperationCanceledException) { }
                using var fbTimer = new CancellationTokenSource();
                var fbClock = Stopwatch.StartNew();
                var fbTick = UpdateSingleShotAsrProgressAsync(
                    () => FormatSingleShotFallbackProgress($"Whisper {spec.Key}", reason, fbClock.Elapsed),
                    work.Token,
                    fbTimer.Token);
                try
                {
                    using var localTimeout = CancellationTokenSource.CreateLinkedTokenSource(work.Token);
                    localTimeout.CancelAfter(TimeSpan.FromSeconds(18));
                    transcript = await LocalWhisperAsr.TranscribePcm16Async(
                        pcm, tier, settings.SpeechLanguage.SelectedIndex, null, localTimeout.Token);
                }
                finally
                {
                    fbTimer.Cancel();
                    try { await fbTick; } catch (OperationCanceledException) { }
                }
            }
            finally
            {
                progressTimer.Cancel();
                try { await tickTask; } catch (OperationCanceledException) { }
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
        if (keepVoice && (executing || running != null))
        {
            StartupLog.Write("action", $"start_preview_skipped executing={executing} running={running != null} text=\"{Input.Text.Trim()}\"");
            return;
        }
        if (!keepVoice && ((listener != null && !backgroundEar) || gemini != null)) return;
        var submittedWindow = FrontWindow.TopExternal() ?? target?.Refresh();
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
            string rawInput = Input.Text.TrimStart();
            bool atomicRouting = Command.RequiresAtomicRouting(rawInput);
            bool guideOnly = settings.GuideMode.IsChecked == true;
            if (EarlyIntent.IsStop(rawInput)) { Cancel("Stopped."); return; }
            if (DisplayDirective.Parse(rawInput) is { } displayRequest)
            {
                if (guideOnly) throw new InvalidOperationException("Guide mode: switch displays manually.");
                if (displayRequest.Number > DisplayLayout.Ordered().Length)
                    throw new InvalidOperationException($"Display {displayRequest.Number} is not connected.");
                var candidate = FrontWindow.ListWindows().FirstOrDefault(w => !w.Minimized &&
                    DisplayLayout.Number(w.Bounds) == displayRequest.Number);
                if (candidate == null) throw new InvalidOperationException($"No visible window on display {displayRequest.Number}.");
                submittedWindow = await FrontWindow.ActivateWindowAsync((nint)candidate.Hwnd, token);
                if (DisplayLayout.Number(submittedWindow.Bounds) != displayRequest.Number)
                    throw new InvalidOperationException("The window moved to another display.");
                target = submittedWindow;
                if (displayRequest.Command == null)
                {
                    running = null; Fill(""); Report($"Switched to display {displayRequest.Number}.");
                    return;
                }
                rawInput = displayRequest.Command;
                atomicRouting = true;
            }
            bool hasDesktopPlanner = TryResolveActiveVision(out string visionUrl, out string visionModel) || model is LayaModel;

            // Lock the submitted window before classifying "open". It is a neutral
            // intent until a site, exact installed app, or visible control is proven.
            target = submittedWindow;
            bool strictOpenControl = false;
            if (!atomicRouting && !guideOnly &&
                !EarlyIntent.TryBrowserShortcut(rawInput, out _, out _) &&
                OpenRouting.Parse(rawInput) is { } openRequest)
            {
                var labels = new List<string>();
                bool browser = submittedWindow != null && AppLauncher.IsBrowser(submittedWindow.ProcessName);
                // Explicit addresses/app requests need no screen read. Ambiguous open
                // commands must inspect the submitted window before considering an app.
                if ((openRequest.Kind == OpenKind.Visible || (openRequest.Kind == OpenKind.Automatic &&
                    TargetClassifier.ResolveSite(openRequest.Target) == null)) && submittedWindow != null)
                {
                    try
                    {
                        var live = submittedWindow.Refresh() ?? throw new InvalidOperationException("The submitted window changed.");
                        var controls = await live.ReadControlsSnapshotAsync(token);
                        labels.AddRange(controls.Where(t => t.Role is "Button" or "Hyperlink" or "MenuItem" or "TabItem" or
                            "ListItem" or "TreeItem" or "SplitButton" or "ComboBox" or "RadioButton" or "CheckBox")
                            .Select(t => t.Name));
                    }
                    catch (Exception) when (!token.IsCancellationRequested)
                    {
                        // An inaccessible observation is not evidence that no control exists.
                        throw new InvalidOperationException("I couldn't inspect the current window. Use an explicit app name or website address.");
                    }
                }
                var openDecision = OpenRouting.Resolve(openRequest, browser, submittedWindow != null, labels,
                    name => AppLauncher.CanResolveOrRunning(name), AppLauncher.ResolveFuzzyName,
                    allowFuzzy: fromRemoteVoice || listenForCorrection);
                conversationMemory.PendingQuestion = null;
                StartupLog.Write("action", $"open_route kind={openDecision.Route} window={submittedWindow?.ProcessName ?? "<none>"} visibleCandidates={labels.Count}");
                if (openDecision.Route == OpenRoute.Website && openDecision.Site is { } site)
                {
                    await ExecuteContextualActionAsync(new(ContextualActionKind.OpenWebsite, site.DisplayName, Site: site),
                        rawInput, submittedWindow, sender, e, work, token, fromRemoteVoice);
                    return;
                }
                if (openDecision.Route == OpenRoute.Application)
                {
                    await LaunchAppDirectAsync(openDecision.Target, sender, e, work, token, fromRemoteVoice);
                    return;
                }
                if (openDecision.Route == OpenRoute.Clarify)
                    throw new InvalidOperationException(openDecision.Reason ?? "Do you mean an app, a website, or a visible control?");
                // Use the regular exact-control preview/revalidation path. Never
                // reconsider an open control as an application or fuzzy click.
                strictOpenControl = true;
                rawInput = "click " + openDecision.Target;
                atomicRouting = true;
            }

            if (!atomicRouting && !guideOnly && model is LayaModel && conversationMemory.PendingQuestion is { } pending)
            {
                conversationMemory.PendingQuestion = null;
                if (!EarlyIntent.IsStop(rawInput) && !IsDirectLayaCommand(rawInput))
                {
                    string resumed = $"{pending.OriginalGoal}\n[Clarification: {rawInput}]";
                    await RunDesktopPlannerAsync(resumed, visionUrl, visionModel, sender, e, work, token, fromRemoteVoice);
                    return;
                }
            }

            string? observedBrowserAddress = null;
            if (!atomicRouting && !guideOnly && submittedWindow != null && AppLauncher.IsBrowser(submittedWindow.ProcessName) &&
                System.Text.RegularExpressions.Regex.IsMatch(rawInput,
                    @"(?i)\b(?:search|look up|find|watch|play|result|video|first|second|third)\b|搜索|搜尋|搜|视频|視頻|影片|结果|結果|第[一二三]"))
            {
                try { observedBrowserAddress = await submittedWindow.ReadBrowserAddressAsync(false,token,requireFront:false); }
                catch (Exception) when (!token.IsCancellationRequested) { }
            }

            // 0. Context-aware & fuzzy ASR intent resolution (active site/browser/topic/pronouns/ordinals)
            //    e.g. "Hello, open Chrome.", "And open YouTube.", "Also I want see OpenAI SkyDive.",
            //         "Search this one.", "Search about OpenAI SkyDrive.", "Uh, check, uh, first one.", "Open one video."
            if (!atomicRouting && !guideOnly && DesktopAgent.TryDecomposeCompoundPlan(rawInput) is not { Count: >= 2 } &&
                sessionContext.ResolveContextualAction(
                    rawInput,
                    submittedWindow?.ProcessName,
                    submittedWindow?.Title,
                    name => AppLauncher.Resolve(name) != null,
                    AppLauncher.ResolveFuzzyName,
                    observedBrowserAddress) is { } ctxAction)
            {
                conversationMemory.PendingQuestion = null;
                StartupLog.Write("action", $"context_route text=\"{(rawInput.Length > 60 ? rawInput[..60] : rawInput)}\" kind={ctxAction.Kind} value=\"{ctxAction.Value}\" note={ctxAction.Note ?? "-"} window={submittedWindow?.ProcessName ?? "<none>"}");
                await ExecuteContextualActionAsync(ctxAction, rawInput, submittedWindow, sender, e, work, token, fromRemoteVoice);
                return;
            }

            // 1. General compositional multi-clause commands involving apps/websites/search/controls (works offline & with Laya!)
            //    e.g. "選xxx 然後幫我打開Youtube 搜索Openai Skydive發佈視頻打開",
            //         "go to chrome and open chatgpt.com", "用 Chrome 打开 baidu.com"
            if (!atomicRouting && !guideOnly && DesktopAgent.TryParseCompositionalPlan(rawInput) is { } localPlan &&
                DesktopAgent.TryDecomposeCompoundPlan(rawInput) == null)
            {
                await RunCompositionalPlanAsync(localPlan, sender, e, work, token, fromRemoteVoice);
                return;
            }
            if (!atomicRouting && !guideOnly && DesktopAgent.TryDecomposeCompoundPlan(rawInput) is { } compoundPlan)
            {
                await RunCompoundPlanAsync(compoundPlan, rawInput, sender, e, work, token, fromRemoteVoice);
                return;
            }

            if (!atomicRouting && !guideOnly && EarlyIntent.TryBrowserShortcut(rawInput, out string shortcutCmd, out string shortcutLabel))
            {
                conversationMemory.PendingQuestion = null;
                await RunBrowserShortcutDirectAsync(shortcutCmd, shortcutLabel, sender, e, work, token, fromRemoteVoice);
                return;
            }

            Command command;
            try
            {
                command = Command.Parse(rawInput);
            }
            catch (InvalidOperationException) when (!atomicRouting && !guideOnly && (hasDesktopPlanner || model is TextModel))
            {
                command = new Command(Operation.Task, rawInput);
            }
            StartupLog.Write("action", $"route text=\"{(rawInput.Length > 60 ? rawInput[..60] : rawInput)}\" kind={command.Kind} target=\"{command.Text}\" window={submittedWindow?.ProcessName ?? "<none>"}");
            if (command.Kind == Operation.Stop) { Cancel("Stopped."); return; }
            bool readOnly = command.Kind == Operation.Find &&
                (Command.StartsWithGuidance(rawInput) || atomicRouting || guideOnly);
            if (guideOnly)
            {
                // Guide mode is a capability boundary, not merely an overlay style.
                // Only observe one visible target; do not launch, navigate, type, run
                // a workflow, or fall back to an autonomous executor.
                if (command.Kind is not (Operation.Find or Operation.Click or Operation.Ask or Operation.FollowUp) ||
                    command.Steps != null || LooksLikeOpenAppRequest(rawInput) ||
                    EarlyIntent.TryBrowserShortcut(rawInput, out _, out _))
                    throw new InvalidOperationException("Guide mode: no actions were performed. Ask to find a visible control.");
                if (command.Kind == Operation.Click)
                {
                    command = new Command(Operation.Find, command.Text) { PointX = command.PointX, PointY = command.PointY };
                    readOnly = true;
                }
            }
            if (readOnly && string.IsNullOrWhiteSpace(command.Text))
                throw new InvalidOperationException("Specify a visible control to find.");

            // 2. Unified Conversational + Computer-Use Router!
            //    Free-form natural input (e.g. "hello", "你好", "what's on my screen?", "help me ...")
            //    is NEVER misrouted as a literal UI button click or blocked with "No app window is open yet"!
            bool isFreeFormNatural = command.Kind == Operation.Find && !readOnly;
            if (isFreeFormNatural)
            {
                if (Command.NormalizeUrl(rawInput) is { } bareUrl)
                {
                    ForgetAnswer();
                    target = await NavigateOrOpenUrlAsync(bareUrl, token);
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
                if (!DesktopAgent.IsGreetingOrIdentityQuery(rawInput) &&
                    !DesktopAgent.IsNaturalQuestionOrSentence(rawInput) &&
                    TargetClassifier.ResolveSiteFuzzy(rawInput, out _) is { } bareSite)
                {
                    ForgetAnswer();
                    var siteWin = await NavigateOrOpenUrlAsync(bareSite.HomeUrl, token);
                    if (siteWin != null) target = siteWin;
                    sessionContext.RecordOpenSite(bareSite.Key, siteWin?.ProcessName);
                    running = null;
                    LocalTiming.Mark(TimingStage.Completed);
                    activeTiming = null;
                    Fill("");
                    Report(AppUiLocale.T(
                        settings.SelectedAppLanguage,
                        $"Opened {bareSite.DisplayName}.",
                        $"已開啟 {bareSite.DisplayName}。",
                        $"已打开 {bareSite.DisplayName}。"));
                    return;
                }
                if (model is LayaModel && DesktopAgent.IsGreetingOrIdentityQuery(rawInput))
                {
                    running = null;
                    LocalTiming.Mark(TimingStage.Completed);
                    activeTiming = null;
                    ShowAssistantReply(rawInput, BuildLayaGreetingReply(), offlinePrompt: false, fromVoice: fromRemoteVoice);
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
            bool isMultiClauseNatural = !atomicRouting && !guideOnly && DesktopAgent.SplitClauses(rawInput).Count >= 2 && command.Steps == null &&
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
                var openedSite = TargetClassifier.ResolveSiteFuzzy(command.Text, out _);
                string display = openedSite?.DisplayName ?? command.Text;
                int lang = settings.SelectedAppLanguage;
                ShowActivity(AppUiLocale.T(lang, $"Opening {display}…", $"開啟 {display}…", $"打开 {display}…"));
                var navWin = await NavigateOrOpenUrlAsync(command.Text, token);
                if (navWin != null) target = navWin;
                if (openedSite != null) sessionContext.RecordOpenSite(openedSite.Key, navWin?.ProcessName);
                autonomousRunning = false;
                running = null;
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                Fill("");
                Report(AppUiLocale.T(lang, $"Opened {display}.", $"已開啟 {display}。", $"已打开 {display}。"));
                await ContinueListeningIfEnabledAsync(sender, e, token);
                return;
            }
            if (command.Kind == Operation.Launch)
            {
                if (!AppLauncher.CanResolveOrRunning(command.Text))
                    throw new InvalidOperationException($"No installed app exactly matches “{command.Text}”.");
                await LaunchAppDirectAsync(command.Text, sender, e, work, token, fromRemoteVoice);
                return;
            }
            // Do NOT assume "Open <xxx>" is a missing desktop app when a window is open (e.g. "Open one video", "Open Calendar").
            // Try fuzzy website first, then let open-window control/result matching handle it cleanly!
            if (command.Kind == Operation.Click &&
                command.Steps == null &&
                LooksLikeOpenAppRequest(rawInput) &&
                TargetClassifier.ResolveSiteFuzzy(command.Text, out _) is { } fuzzyOpenSite)
            {
                ForgetAnswer();
                int lang = settings.SelectedAppLanguage;
                ShowActivity(AppUiLocale.T(lang, $"Opening {fuzzyOpenSite.DisplayName}…", $"開啟 {fuzzyOpenSite.DisplayName}…", $"打开 {fuzzyOpenSite.DisplayName}…"));
                var navWin = await NavigateOrOpenUrlAsync(fuzzyOpenSite.HomeUrl, token);
                if (navWin != null) target = navWin;
                sessionContext.RecordOpenSite(fuzzyOpenSite.Key, navWin?.ProcessName);
                running = null;
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                Fill("");
                Report(AppUiLocale.T(lang, $"Opened {fuzzyOpenSite.DisplayName}.", $"已開啟 {fuzzyOpenSite.DisplayName}。", $"已打开 {fuzzyOpenSite.DisplayName}。"));
                await ContinueListeningIfEnabledAsync(sender, e, token);
                return;
            }
            if (command.Kind == Operation.Click &&
                command.Steps == null &&
                LooksLikeOpenAppRequest(rawInput) &&
                IsUnambiguousAppLaunch(command.Text) &&
                DesktopAgent.SplitClauses(rawInput).Count == 1 &&
                submittedWindow == null &&
                !hasDesktopPlanner &&
                model is not TextModel &&
                !AppLauncher.CanResolveOrRunning(command.Text) &&
                AppLauncher.ResolveFuzzyName(command.Text) == null)
            {
                running = null;
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                Fill("");
                Report(AppUiLocale.T(
                    settings.SelectedAppLanguage,
                    $"Could not find an app or website named “{command.Text}”.",
                    $"找不到名為「{command.Text}」的應用程式或網站。",
                    $"找不到名为“{command.Text}”的应用或网站。"));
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
            // Never retarget a submitted command to a window raised while parsing it.
            target = submittedWindow;
            bool hasTargetWindow = target != null && Native.IsWindow(target.Handle);
            if (!hasTargetWindow)
            {
                if (readOnly || guideOnly || atomicRouting)
                    throw new InvalidOperationException("No target window is open.");
                if (command.Kind is Operation.Click or Operation.Find)
                {
                    if (AppLauncher.CanResolveOrRunning(command.Text))
                    {
                        await LaunchAppDirectAsync(command.Text, sender, e, work, token, fromRemoteVoice);
                        return;
                    }
                    if (TargetClassifier.ResolveSite(command.Text) is { } siteTarget)
                    {
                        var siteWin = await NavigateOrOpenUrlAsync(siteTarget.HomeUrl, token);
                        if (siteWin != null) target = siteWin;
                        running = null;
                        LocalTiming.Mark(TimingStage.Completed);
                        activeTiming = null;
                        Fill("");
                        Report(AppUiLocale.T(
                            settings.SelectedAppLanguage,
                            $"Opened {siteTarget.DisplayName}.",
                            $"已開啟 {siteTarget.DisplayName}。",
                            $"已打开 {siteTarget.DisplayName}。"));
                        return;
                    }
                    if (Command.NormalizeUrl(command.Text) is { } bareUrl)
                    {
                        target = await NavigateOrOpenUrlAsync(bareUrl, token);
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
                !strictOpenControl && !guideOnly && !atomicRouting &&
                LooksLikeOpenAppRequest(rawInput) &&
                IsUnambiguousAppLaunch(command.Text) &&
                AppLauncher.Resolve(command.Text) is { } resolvedApp &&
                !window.ProcessName.Equals(resolvedApp.ProcessName, StringComparison.OrdinalIgnoreCase))
            {
                await LaunchAppDirectAsync(command.Text, sender, e, work, token, fromRemoteVoice);
                return;
            }
            executing = true;
            UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true || command.Kind == Operation.Find);
            window = await RestoreTargetAsync(window, token);
            ShowBeside(window, command.Kind == Operation.Task ? "Preparing preview" : "Checking window");

            Review proposal;
            try
            {
                proposal = await Review.PrepareAsync(command, window, model, token, allowSpeechRecovery: fromRemoteVoice || listenForCorrection);
                await UserTakeover.WaitWhilePausedAsync(token);
            }
            catch (InvalidOperationException) when (
                !strictOpenControl && !guideOnly && !atomicRouting &&
                command.Kind == Operation.Click &&
                command.Steps == null &&
                LooksLikeOpenAppRequest(rawInput) &&
                AppLauncher.CanResolveOrRunning(command.Text))
            {
                executing = false;
                UserTakeover.End();
                await LaunchAppDirectAsync(command.Text, sender, e, work, token, fromRemoteVoice);
                return;
            }
            catch (InvalidOperationException) when (!UserTakeover.Paused)
            {
                // Try fuzzy control / media result match on the active window before falling back to an LLM planner.
                if (readOnly || guideOnly || atomicRouting)
                    throw;
                if (command.Kind == Operation.Click && command.Steps == null)
                {
                    try
                    {
                        if (SessionContext.IsGenericMediaOrResultPhrase(command.Text) && AppLauncher.IsBrowser(window.ProcessName))
                        {
                            string? pickedResult = await ClickSearchResultByOrdinalAsync(window, 1, sessionContext.LastSearchQuery ?? sessionContext.LastTopic, token);
                            if (pickedResult != null)
                            {
                                sessionContext.RecordOpenedResult(pickedResult);
                                executing = false;
                                UserTakeover.End();
                                running = null;
                                LocalTiming.Mark(TimingStage.Completed);
                                activeTiming = null;
                                Fill("");
                                Report(AppUiLocale.T(settings.SelectedAppLanguage, $"Opened “{pickedResult}”.", $"已開啟「{pickedResult}」。", $"已打开“{pickedResult}”。"));
                                return;
                            }
                        }
                    }
                    catch (Exception) when (!token.IsCancellationRequested) { }
                }

                // Unmatched in current window -> seamlessly hand off to the Autonomous OS-wide Agent!
                if (hasDesktopPlanner || model is TextModel)
                {
                    executing = false;
                    UserTakeover.End();
                    if (hasDesktopPlanner)
                        await RunDesktopPlannerAsync(rawInput, visionUrl!, visionModel!, sender, e, work, token, fromRemoteVoice);
                    else if (model is TextModel fallbackModel)
                        await RunTextDesktopAgentAsync(rawInput, fallbackModel, sender, e, work, token, fromRemoteVoice);
                    return;
                }
                throw;
            }
            token.ThrowIfCancellationRequested();
            window.RequireFront();
            proposal.ListenForCorrection = listenForCorrection;
            proposal.Timing = timing;
            LocalTiming.Mark(TimingStage.PreviewReady);
            if (!proposal.SpeechRecovered && settings.GuideMode.IsChecked != true &&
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
            }
            string statusMessage = proposal.SpeechRecovered
                ? $"Did you mean “{proposal.Initial?.Name}”? Review before running."
                : review == null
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
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        ShowActivity("Working…");
        try
        {
            var plannerPrior = conversationMemory.Snapshot().TakeLast(6).Select(t => $"{t.Role}: {t.Text}").ToList();
            if (sessionContext.FormatHint() is { Length: > 0 } plannerCtx)
                plannerPrior.Add(plannerCtx);
            var loopResult = await VisionAgentLoop.RunAsync(
                goal,
                planner,
                agentOverlay,
                guideMode: settings.GuideMode.IsChecked == true,
                getTargetWindow: () => target,
                setTargetWindow: win => target = win,
                progress: msg => Dispatcher.InvokeAsync(() => { if (running == work) ShowActivity(msg); }),
                token: token,
                priorHistory: plannerPrior.ToArray());
            token.ThrowIfCancellationRequested();
            running = null;
            executing = false;
            autonomousRunning = false;
            UserTakeover.End();
            LocalTiming.Mark(loopResult.Succeeded ? TimingStage.Completed : TimingStage.Failed);
            activeTiming = null;
            if (loopResult.IsQuestion && planner is LayaModel)
            {
                string proc = target?.ProcessName ?? FrontWindow.Current()?.ProcessName ?? "";
                bool armPending = LayaModel.IsArrowGame(goal, proc);
                if (armPending)
                    conversationMemory.PendingQuestion = new PendingQuestionState(goal, loopResult.Message, loopResult.Trace.ToArray());
                else
                    StartupLog.Write("action", $"laya_ask_no_trap goal=\"{(goal.Length > 60 ? goal[..60] : goal)}\"");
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
                }
            }
        }
    }

    private static string ExtractShortAsrReason(Exception err)
    {
        if (err is TimeoutException or OperationCanceledException) return "timeout";
        var match = System.Text.RegularExpressions.Regex.Match(err.Message ?? "", @"HTTP\s+\d{3}");
        return match.Success ? match.Value : "error";
    }

    private string FormatSingleShotAsrProgress(string engine, TimeSpan elapsed)
    {
        int lang = settings.SelectedAppLanguage;
        return AppUiLocale.T(lang, "One moment…", "稍等一下…", "稍等一下…");
    }

    private string FormatSingleShotFallbackProgress(string engine, string reason, TimeSpan elapsed)
    {
        int lang = settings.SelectedAppLanguage;
        return AppUiLocale.T(
            lang,
            "Still listening to your request…", "正在整理你的指令…", "正在整理你的指令…");
    }

    private async Task UpdateSingleShotAsrProgressAsync(Func<string> formatter, CancellationToken workToken, CancellationToken timerToken)
    {
        try
        {
            while (!workToken.IsCancellationRequested && !timerToken.IsCancellationRequested)
            {
                await Task.Delay(250, timerToken);
                await Dispatcher.InvokeAsync(() =>
                {
                    if (!workToken.IsCancellationRequested && !timerToken.IsCancellationRequested)
                        ShowActivity(formatter());
                });
            }
        }
        catch (OperationCanceledException) { }
    }

    private async Task<FrontWindow?> NavigateOrOpenUrlAsync(string url, CancellationToken token)
    {
        var opened = await BrowserNavigation.NavigateAsync(url, target, token);
        target = opened;
        return opened;
    }

    private static async Task<FrontWindow?> WaitForNewOrActiveWindowAsync(
        string? preferredProcess,
        HashSet<long>? knownBefore,
        TimeSpan timeout,
        CancellationToken token)
    {
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < timeout)
        {
            token.ThrowIfCancellationRequested();
            var all = FrontWindow.ListWindows();
            WindowSummary? picked = null;
            if (knownBefore != null)
            {
                picked = all.FirstOrDefault(w => !knownBefore.Contains(w.Hwnd) && !w.Minimized &&
                    (preferredProcess == null || w.Process.Equals(preferredProcess, StringComparison.OrdinalIgnoreCase)));
            }
            if (picked == null && !string.IsNullOrWhiteSpace(preferredProcess))
            {
                picked = all.FirstOrDefault(w => !w.Minimized && w.Active && w.Process.Equals(preferredProcess, StringComparison.OrdinalIgnoreCase))
                    ?? all.FirstOrDefault(w => !w.Minimized && w.Process.Equals(preferredProcess, StringComparison.OrdinalIgnoreCase));
            }
            if (picked == null && FrontWindow.Current() is { } fg)
                return fg;
            if (picked != null && FrontWindow.Read((nint)picked.Hwnd) is { } live)
                return live;
            await Task.Delay(180, token);
        }
        return FrontWindow.Current() ?? FrontWindow.TopExternal();
    }

    private async Task RunCompoundPlanAsync(
        List<CompoundStep> steps,
        string originalGoal,
        object sender,
        RoutedEventArgs e,
        CancellationTokenSource work,
        CancellationToken token,
        bool fromRemoteVoice)
    {
        ForgetAnswer();
        executing = true;
        autonomousRunning = true;
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        int lang = settings.SelectedAppLanguage;
        string lastMessage = AppUiLocale.T(lang, "Done.", "已完成。", "已完成。");
        try
        {
            for (int i = 0; i < steps.Count; i++)
            {
                token.ThrowIfCancellationRequested();
                await UserTakeover.WaitWhilePausedAsync(token);
                var step = steps[i];
                string stepPrefix = $"{i + 1}/{steps.Count} · ";

                if (step.Kind == CompoundStepKind.OpenTarget)
                {
                    // Re-observe the actual window after each earlier action.
                    // A neutral open is never preclassified as an app.
                    lastMessage = await ExecuteStreamingStepAsync(step.Value,token);
                    await Task.Delay(180,token);
                }
                else if (step.Kind == CompoundStepKind.LaunchApp)
                {
                    ShowActivity(stepPrefix + AppUiLocale.T(lang, $"Opening {step.Value}…", $"開啟應用程式 {step.Value}…", $"打开应用 {step.Value}…"));
                    var (opened, launched) = await AppLauncher.LaunchOrSwitchAsync(
                        step.Value, step.Url, newWindow: false, TimeSpan.FromSeconds(15), token, target?.Handle.ToInt64());
                    target = opened;
                    sessionContext.RecordLaunchApp(opened.ProcessName);
                    lastMessage = launched ? $"Opened {opened.ProcessName}." : $"Switched to {opened.ProcessName}.";
                    await Task.Delay(350, token);
                }
                else if (step.Kind == CompoundStepKind.OpenWebsite && !string.IsNullOrWhiteSpace(step.Url))
                {
                    // Skip redundant homepage load when the very next step searches the exact same site!
                    if (i + 1 < steps.Count &&
                        steps[i + 1].Kind == CompoundStepKind.SearchSite &&
                        !string.IsNullOrWhiteSpace(step.SiteKey) &&
                        string.Equals(step.SiteKey, steps[i + 1].SiteKey, StringComparison.OrdinalIgnoreCase))
                    {
                        lastMessage = AppUiLocale.T(lang, $"Opening {step.Value}…", $"前往網站 {step.Value}…", $"打开网站 {step.Value}…");
                        continue;
                    }
                    ShowActivity(stepPrefix + AppUiLocale.T(lang, $"Opening website {step.Value}…", $"開啟網站 {step.Value}…", $"打开网站 {step.Value}…"));
                    var oldTitle = target?.Refresh()?.Title ?? "";
                    var navWin = await NavigateOrOpenUrlAsync(step.Url!, token);
                    if (navWin != null) target = navWin;
                    if (!string.IsNullOrWhiteSpace(step.SiteKey))
                        sessionContext.RecordOpenSite(step.SiteKey!, navWin?.ProcessName);
                    await WaitForPageChangeAsync(navWin, oldTitle, TimeSpan.FromSeconds(5), token);
                    lastMessage = AppUiLocale.T(lang, $"Opened {step.Value}.", $"已開啟網站 {step.Value}。", $"已打开网站 {step.Value}。");
                }
                else if (step.Kind == CompoundStepKind.ClickControl)
                {
                    ShowActivity(stepPrefix + AppUiLocale.T(lang, $"Selecting “{step.Value}”…", $"選取控制項「{step.Value}」…", $"选择控件“{step.Value}”…"));
                    var activeWin = target?.Refresh() ?? FrontWindow.Current() ?? FrontWindow.TopExternal();
                    if (activeWin == null)
                        throw new InvalidOperationException(AppUiLocale.T(
                            lang,
                            $"No window is currently open to select “{step.Value}”.",
                            $"目前沒有開啟的視窗可供選取「{step.Value}」。",
                            $"当前没有打开的窗口可供选择“{step.Value}”。"));
                    string priorProc = activeWin.ProcessName;
                    var knownBefore = FrontWindow.ListWindows().Select(w => w.Hwnd).ToHashSet();
                    activeWin = await FrontWindow.ActivateWindowAsync(activeWin.Handle, token);
                    target = activeWin;
                    string clickedName = await ClickBestControlAsync(activeWin, step.Value, token);
                    lastMessage = AppUiLocale.T(lang, $"Selected “{clickedName}”.", $"已選取「{clickedName}」。", $"已选择“{clickedName}”。");

                    // Wait for window swap if clicking a Chrome profile picker closes its window and opens the main browser window.
                    await Task.Delay(350, token);
                    var refreshed = activeWin.Refresh();
                    if (refreshed == null || !Native.IsWindow(activeWin.Handle))
                    {
                        var nextWin = await WaitForNewOrActiveWindowAsync(priorProc, knownBefore, TimeSpan.FromSeconds(6), token);
                        if (nextWin != null) target = nextWin;
                    }
                    else
                    {
                        var maybeNew = FrontWindow.ListWindows().FirstOrDefault(w => !knownBefore.Contains(w.Hwnd) && !w.Minimized && w.Process.Equals(priorProc, StringComparison.OrdinalIgnoreCase));
                        if (maybeNew != null && FrontWindow.Read((nint)maybeNew.Hwnd) is { } liveNew)
                            target = liveNew;
                    }
                }
                else if (step.Kind == CompoundStepKind.SearchSite && !string.IsNullOrWhiteSpace(step.Query))
                {
                    var currentWin = target?.Refresh() ?? FrontWindow.Current() ?? FrontWindow.TopExternal();
                    string cleanQuery = TargetClassifier.CleanSearchQuery(step.Query!);
                    string? actualAddress = null;
                    if (currentWin != null && AppLauncher.IsBrowser(currentWin.ProcessName))
                    {
                        try { actualAddress = await currentWin.ReadBrowserAddressAsync(false,token,requireFront:false); }
                        catch (Exception) when (!token.IsCancellationRequested) { }
                    }
                    string? effectiveSiteKey = step.SiteKey ?? (actualAddress != null
                        ? TargetClassifier.ResolveSite(actualAddress)?.Key
                        : TargetClassifier.InferSiteFromTitle(currentWin?.Title)?.Key);
                    string? searchUrl = TargetClassifier.BuildSearchUrl(effectiveSiteKey, currentWin?.Title, cleanQuery);
                    if (searchUrl != null)
                    {
                        ShowActivity(stepPrefix + AppUiLocale.T(lang, $"Searching “{cleanQuery}”…", $"搜尋「{cleanQuery}」…", $"搜索“{cleanQuery}”…"));
                        string oldTitle = currentWin?.Title ?? "";
                        var navWin = await NavigateOrOpenUrlAsync(searchUrl, token);
                        if (navWin != null) target = navWin;
                        sessionContext.RecordSearch(effectiveSiteKey ?? TargetClassifier.InferSiteFromTitle(currentWin?.Title)?.Key, cleanQuery, navWin?.ProcessName);
                        await WaitForPageChangeAsync(navWin, oldTitle, TimeSpan.FromSeconds(6), token);
                        lastMessage = AppUiLocale.T(lang, $"Searched for “{cleanQuery}”.", $"已搜尋「{cleanQuery}」。", $"已搜索“{cleanQuery}”。");
                    }
                    else
                    {
                        ShowActivity(stepPrefix + AppUiLocale.T(lang, $"Searching “{cleanQuery}”…", $"搜尋「{cleanQuery}」…", $"搜索“{cleanQuery}”…"));
                        sessionContext.RecordSearch(effectiveSiteKey, cleanQuery, currentWin?.ProcessName);
                        lastMessage = await SearchInFrontAppAsync(cleanQuery, token);
                        await Task.Delay(600, token);
                    }
                }
                else if (step.Kind == CompoundStepKind.OpenSearchResult && !string.IsNullOrWhiteSpace(step.Query))
                {
                    ShowActivity(stepPrefix + AppUiLocale.T(lang, $"Opening result for “{step.Query}”…", $"開啟「{step.Query}」搜尋結果…", $"打开“{step.Query}”搜索结果…"));
                    var activeWin = target?.Refresh() ?? FrontWindow.Current() ?? FrontWindow.TopExternal();
                    if (activeWin == null)
                        throw new InvalidOperationException(AppUiLocale.T(lang, "Browser window not found after searching.", "搜尋後找不到瀏覽器視窗。", "搜索后找不到浏览器窗口。"));
                    activeWin = await FrontWindow.ActivateWindowAsync(activeWin.Handle, token);
                    target = activeWin;
                    string? openedLabel = await ClickBestSearchResultAsync(activeWin, step.Query!, token);
                    if (openedLabel != null)
                        sessionContext.RecordOpenedResult(openedLabel);
                    if (openedLabel == null)
                    {
                        lastMessage = AppUiLocale.T(
                            lang,
                            $"Searched for “{step.Query}”, but couldn't uniquely match a result yet. Click the video you want or describe its title.",
                            $"已搜尋「{step.Query}」，但尚未找到唯一對應的結果，請點選你要的項目或再說一次標題。",
                            $"已搜索“{step.Query}”，但尚未找到唯一匹配的结果，请点击你要的项目或再说一次标题。");
                    }
                    else
                    {
                        lastMessage = AppUiLocale.T(lang, $"Opened “{openedLabel}”.", $"已打開「{openedLabel}」。", $"已打开“{openedLabel}”。");
                    }
                }
                else
                {
                    string remainder = string.Join(", then ", steps.Skip(i).Select(s => s.Value));
                    if (model is TextModel agentModel)
                    {
                        await RunTextDesktopAgentAsync(remainder, agentModel, sender, e, work, token, fromRemoteVoice);
                        return;
                    }
                    if (TryResolveActiveVision(out string vUrl, out string vModel) || model is LayaModel)
                    {
                        await RunDesktopPlannerAsync(remainder, vUrl, vModel, sender, e, work, token, fromRemoteVoice);
                        return;
                    }
                    var activeWin = target?.Refresh() ?? FrontWindow.Current() ?? FrontWindow.TopExternal();
                    if (activeWin != null)
                    {
                        var cmd = Command.Parse(step.Value);
                        activeWin = await FrontWindow.ActivateWindowAsync(activeWin.Handle, token);
                        target = activeWin;
                        var proposal = await Review.PrepareAsync(cmd, activeWin, model, token);
                        lastMessage = await proposal.RunAsync(_ => { }, token, agentOverlay);
                    }
                    else
                    {
                        lastMessage = AppUiLocale.T(
                            lang,
                            $"Completed earlier steps, then paused because no window is open for “{step.Value}”.",
                            $"已完成前面的步驟；執行「{step.Value}」時目前沒有開啟的視窗。",
                            $"已完成前面的步骤；执行“{step.Value}”时当前没有打开的窗口。");
                    }
                }
            }
            token.ThrowIfCancellationRequested();
            autonomousRunning = false;
            executing = false;
            UserTakeover.End();
            running = null;
            LocalTiming.Mark(TimingStage.Completed);
            activeTiming = null;
            Fill("");
            Report(lastMessage);
            if (target?.Refresh() != null) Native.SetForegroundWindow(target.Handle);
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
                }
            }
        }
    }

    private static async Task WaitForPageChangeAsync(FrontWindow? window, string oldTitle, TimeSpan maxWait, CancellationToken token)
    {
        if (window == null)
        {
            await Task.Delay(800, token);
            return;
        }
        var clock = Stopwatch.StartNew();
        bool sawTitleChange = false;
        while (clock.Elapsed < maxWait)
        {
            await Task.Delay(300, token);
            var live = window.Refresh();
            if (live == null) return;
            if (!string.IsNullOrWhiteSpace(live.Title) &&
                !string.Equals(live.Title, oldTitle, StringComparison.Ordinal))
            {
                sawTitleChange = true;
                await Task.Delay(700, token); // allow DOM/results to populate
                return;
            }
        }
        if (!sawTitleChange) await Task.Delay(350, token);
    }

    private async Task<string> ClickBestControlAsync(FrontWindow window, string query, CancellationToken token)
    {
        List<Target> targets = [];
        try { targets = await window.ReadControlsSnapshotAsync(token); }
        catch (Exception) when (!token.IsCancellationRequested) { }
        try { targets.AddRange(await Vision.WordsAsync(window, new Command(Operation.Find, query), token)); }
        catch (Exception) when (!token.IsCancellationRequested) { }

        Target? chosen = null;
        try { chosen = Target.Resolve(query, targets, find: false, literal: true); }
        catch (InvalidOperationException) { chosen = null; }

        if (chosen == null && !ActionReview.Required(query))
        {
            string key = Target.Key(query);
            var safeControls = targets
                .Where(t => !string.IsNullOrWhiteSpace(t.Name) && !ActionReview.Required(t.Name))
                .Where(t => t.Role is not ("Edit" or "Password"))
                .ToList();
            var candidates = safeControls
                .Where(t => Target.Key(t.Name).Contains(key, StringComparison.Ordinal))
                .OrderByDescending(t => t.Role is "Button" or "ListItem" or "Hyperlink" or "MenuItem" ? 2 : 1)
                .ThenBy(t => Math.Abs(Target.Key(t.Name).Length - key.Length))
                .ToList();
            if (candidates.Count > 0)
            {
                chosen = candidates[0];
            }
            else if (TargetClassifier.FuzzyPickBest(query, safeControls.Select(t => t.Name), minSimilarity: 0.68) is { } fuzzyName)
            {
                chosen = safeControls
                    .OrderByDescending(t => t.Role is "Button" or "ListItem" or "Hyperlink" or "MenuItem" ? 2 : 1)
                    .FirstOrDefault(t => string.Equals(t.Name, fuzzyName, StringComparison.Ordinal));
            }
        }
        if (chosen == null)
            throw Review.NoMatch(query);

        if (ActionReview.Required(chosen.Name))
            throw new InvalidOperationException($"Please confirm “{chosen.Name}” manually.");

        if (settings.GuideMode.IsChecked == true)
        {
            agentOverlay.ShowTarget(chosen.Box, $"Guide · {chosen.Name}", guideMode: true, animate: settings.Animate, hideAfterMs: 3000);
            return chosen.Name;
        }
        agentOverlay.ShowTarget(chosen.Box, chosen.Name, guideMode: false, animate: settings.Animate, hideAfterMs: 1100);
        await agentOverlay.GlideCursorAsync(chosen.Center, chosen.Name, guideMode: false, ripple: true, token);
        await window.ClickPointDirectAsync(chosen.Center, token.ThrowIfCancellationRequested, token);
        return chosen.Name;
    }

    private async Task<string?> TryClickFuzzyControlAsync(FrontWindow window, string query, CancellationToken token)
    {
        List<Target> targets = [];
        try { targets = await window.ReadControlsSnapshotAsync(token); }
        catch (Exception) when (!token.IsCancellationRequested) { }
        try { targets.AddRange(await Vision.WordsAsync(window, new Command(Operation.Find, query), token)); }
        catch (Exception) when (!token.IsCancellationRequested) { }

        var safe = targets
            .Where(t => !string.IsNullOrWhiteSpace(t.Name) && !ActionReview.Required(t.Name))
            .Where(t => t.Role is not ("Edit" or "Password"))
            .ToList();
        string? bestName = TargetClassifier.FuzzyPickBest(query, safe.Select(t => t.Name), minSimilarity: 0.70);
        if (bestName == null) return null;
        var matches = safe.Where(t => string.Equals(t.Name, bestName, StringComparison.Ordinal) &&
            t.Role is "Hyperlink" or "Button" or "ListItem" or "MenuItem").ToArray();
        if (matches.Length != 1) return null;
        var chosen = matches[0];
        if (chosen == null || ActionReview.Required(chosen.Name)) return null;

        if (settings.GuideMode.IsChecked == true)
        {
            agentOverlay.ShowTarget(chosen.Box, $"Guide · {chosen.Name}", guideMode: true, animate: settings.Animate, hideAfterMs: 3000);
            return chosen.Name;
        }
        agentOverlay.ShowTarget(chosen.Box, chosen.Name, guideMode: false, animate: settings.Animate, hideAfterMs: 1100);
        await agentOverlay.GlideCursorAsync(chosen.Center, chosen.Name, guideMode: false, ripple: true, token);
        await window.ClickPointDirectAsync(chosen.Center, token.ThrowIfCancellationRequested, token);
        return chosen.Name;
    }

    private string BuildLayaGreetingReply() => AppUiLocale.T(
        settings.SelectedAppLanguage,
        "Hi! I’m currently using Laya (fast button-choice mode). I can open apps or websites, search, play videos, and click visible controls directly. For open-ended chat, switch to ChatGPT or another chat model in Settings → Models.",
        "你好！目前使用的是 Laya（快速操作模式）。我可以直接幫你打開 App 或網站、搜尋、打開影片與點擊控制項；若想自由聊天對話，可在「設定 → AI 模型」切換成 ChatGPT 或其他對話模型。",
        "你好！当前使用的是 Laya（快速操作模式）。我可以直接帮你打开应用或网站、搜索、打开视频与点击控件；如果想自由聊天对话，可在“设置 → AI 模型”切换成 ChatGPT 或其他对话模型。");

    private static List<SearchCardNode> ToSearchCardNodes(IReadOnlyList<Target> targets)
    {
        var nodes = new List<SearchCardNode>(targets.Count);
        for (int i = 0; i < targets.Count; i++)
        {
            var t = targets[i];
            nodes.Add(new SearchCardNode(t.Name, t.Role, t.Box.Left, t.Box.Top, t.Box.Right, t.Box.Bottom, i));
        }
        return nodes;
    }

    private async Task<string?> ClickSearchResultByOrdinalAsync(FrontWindow window, int ordinal, string? preferredQuery, CancellationToken token)
    {
        var live = window.Refresh() ?? window;
        var captureRect = ScreenVerify.VisibleRectFor(live);
        if (captureRect.IsEmpty) captureRect = live.Bounds;
        var targets = new List<Target>();
        try { targets.AddRange(await live.ReadControlsSnapshotAsync(token)); }
        catch (Exception) when (!token.IsCancellationRequested) { }
        if (targets.Count(t => (t.Box.Top - captureRect.Top) >= 160) < 6)
        {
            try { targets.AddRange(await Vision.WordsAsync(live, new Command(Operation.Find, ""), token)); }
            catch (Exception) when (!token.IsCancellationRequested) { }
        }

        var cards = TargetClassifier.BuildSearchResultCards(
            ToSearchCardNodes(targets), captureRect.Left, captureRect.Top, captureRect.Width)
            .Where(c => !c.IsSponsored)
            .Where(c => !ActionReview.Required(c.Primary.Name))
            .ToList();

        // If we know the search query, prefer cards matching the query (title + channel + description + fuzzy ASR)
        // in top-to-bottom feed order so unrelated chrome links never beat real results.
        if (!string.IsNullOrWhiteSpace(preferredQuery) && cards.Count > 1)
        {
            var matched = cards
                .Select(c => (Card: c, Score: TargetClassifier.ScoreSearchResultCard(c, preferredQuery!)))
                .Where(x => x.Score >= 14)
                .OrderBy(x => x.Card.Primary.Top)
                .Select(x => x.Card)
                .ToList();
            if (matched.Count > 0)
                cards = matched;
        }

        if (cards.Count == 0) return null;
        int idx = Math.Clamp(ordinal - 1, 0, cards.Count - 1);
        int srcIdx = cards[idx].Primary.SourceIndex;
        if (srcIdx < 0 || srcIdx >= targets.Count) return null;
        var chosen = targets[srcIdx];
        if (settings.GuideMode.IsChecked == true)
        {
            agentOverlay.ShowTarget(chosen.Box, $"Guide · {chosen.Name}", guideMode: true, animate: settings.Animate, hideAfterMs: 3000);
            return chosen.Name;
        }
        agentOverlay.ShowTarget(chosen.Box, chosen.Name, guideMode: false, animate: settings.Animate, hideAfterMs: 1200);
        await agentOverlay.GlideCursorAsync(chosen.Center, chosen.Name, guideMode: false, ripple: true, token);
        await window.ClickPointDirectAsync(chosen.Center, token.ThrowIfCancellationRequested, token);
        await Task.Delay(350, token);
        return chosen.Name;
    }

    private async Task ExecuteContextualActionAsync(
        ContextualAction action,
        string rawInput,
        FrontWindow? submittedWindow,
        object sender,
        RoutedEventArgs e,
        CancellationTokenSource work,
        CancellationToken token,
        bool fromRemoteVoice)
    {
        ForgetAnswer();
        target = submittedWindow;
        int lang = settings.SelectedAppLanguage;
        if (action.Kind == ContextualActionKind.LaunchApp)
        {
            await LaunchAppDirectAsync(action.Value, sender, e, work, token, fromRemoteVoice);
            return;
        }

        executing = true;
        autonomousRunning = true;
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        try
        {
            string message;
            if (action.Kind == ContextualActionKind.OpenWebsite && action.Site != null)
            {
                ShowActivity(AppUiLocale.T(lang, $"Opening {action.Site.DisplayName}…", $"開啟 {action.Site.DisplayName}…", $"打开 {action.Site.DisplayName}…"));
                var navWin = await NavigateOrOpenUrlAsync(action.Site.HomeUrl, token);
                if (navWin != null) target = navWin;
                sessionContext.RecordOpenSite(action.Site.Key, navWin?.ProcessName);
                message = AppUiLocale.T(lang, $"Opened {action.Site.DisplayName}.", $"已開啟 {action.Site.DisplayName}。", $"已打开 {action.Site.DisplayName}。");
            }
            else if (action.Kind == ContextualActionKind.SearchSite && action.Site != null && !string.IsNullOrWhiteSpace(action.Query))
            {
                string query = action.Query!;
                string? searchUrl = TargetClassifier.BuildSearchUrl(action.Site.Key, submittedWindow?.Title, query);
                if (searchUrl == null)
                    throw new InvalidOperationException(AppUiLocale.T(lang, $"Cannot search {action.Site.DisplayName} directly.", $"無法直接搜尋 {action.Site.DisplayName}。", $"无法直接搜索 {action.Site.DisplayName}。"));
                ShowActivity(AppUiLocale.T(lang, $"Searching {action.Site.DisplayName} for “{query}”…", $"在 {action.Site.DisplayName} 搜尋「{query}」…", $"在 {action.Site.DisplayName} 搜索“{query}”…"));
                string oldTitle = submittedWindow?.Title ?? "";
                var navWin = await NavigateOrOpenUrlAsync(searchUrl, token);
                if (navWin != null) target = navWin;
                sessionContext.RecordSearch(action.Site.Key, query, navWin?.ProcessName);
                await WaitForPageChangeAsync(navWin, oldTitle, TimeSpan.FromSeconds(6), token);
                message = AppUiLocale.T(
                    lang,
                    $"Searched {action.Site.DisplayName} for “{query}”.",
                    $"已在 {action.Site.DisplayName} 搜尋「{query}」。",
                    $"已在 {action.Site.DisplayName} 搜索“{query}”。");
            }
            else if (action.Kind == ContextualActionKind.OpenResultOrdinal)
            {
                ShowActivity(AppUiLocale.T(lang, $"Opening result #{action.Ordinal}…", $"開啟第 {action.Ordinal} 個結果…", $"打开第 {action.Ordinal} 个结果…"));
                var activeWin = target?.Refresh() ?? submittedWindow ?? FrontWindow.Current() ?? FrontWindow.TopExternal();
                if (activeWin == null)
                    throw new InvalidOperationException(AppUiLocale.T(lang, "No browser window is open.", "目前沒有開啟瀏覽器視窗。", "当前没有打开浏览器窗口。"));
                if (IsVisible && !barPinnedDuringRun) Hide();
                activeWin = await FrontWindow.ActivateWindowAsync(activeWin.Handle, token);
                target = activeWin;
                string? openedLabel = await ClickSearchResultByOrdinalAsync(activeWin, action.Ordinal, action.Query, token);
                if (openedLabel == null)
                {
                    message = AppUiLocale.T(
                        lang,
                        "Couldn't find a matching video or result on this page yet. Scroll slightly or say the title.",
                        "目前頁面上找不到對應的影片或結果，請捲動一下或直接說出標題。",
                        "当前页面上找不到匹配的视频或结果，请滚动一下或直接说出标题。");
                }
                else
                {
                    sessionContext.RecordOpenedResult(openedLabel);
                    message = AppUiLocale.T(lang, $"Opened “{openedLabel}”.", $"已開啟「{openedLabel}」。", $"已打开“{openedLabel}”。");
                }
            }
            else if (action.Kind == ContextualActionKind.OpenResultQuery && !string.IsNullOrWhiteSpace(action.Query))
            {
                string filter = action.Query!;
                ShowActivity(AppUiLocale.T(lang, $"Opening video matching “{filter}”…", $"開啟符合「{filter}」的影片…", $"打开匹配“{filter}”的视频…"));
                var activeWin = target?.Refresh() ?? submittedWindow ?? FrontWindow.Current() ?? FrontWindow.TopExternal();
                if (activeWin == null)
                    throw new InvalidOperationException(AppUiLocale.T(lang, "No browser window is open.", "目前沒有開啟瀏覽器視窗。", "当前没有打开浏览器窗口。"));
                if (IsVisible && !barPinnedDuringRun) Hide();
                activeWin = await FrontWindow.ActivateWindowAsync(activeWin.Handle, token);
                target = activeWin;
                string? openedLabel = await ClickBestSearchResultAsync(activeWin, filter, token);
                if (openedLabel == null)
                    openedLabel = await ClickSearchResultByOrdinalAsync(activeWin, 1, sessionContext.LastSearchQuery ?? sessionContext.LastTopic, token);
                if (openedLabel == null)
                {
                    message = AppUiLocale.T(
                        lang,
                        $"Couldn't find a video matching “{filter}” on this page yet. Scroll slightly or say the exact title.",
                        $"目前頁面上找不到符合「{filter}」的影片，請捲動一下或直接說出標題。",
                        $"当前页面上找不到匹配“{filter}”的视频，请滚动一下或直接说出标题。");
                }
                else
                {
                    sessionContext.RecordOpenedResult(openedLabel);
                    message = AppUiLocale.T(lang, $"Opened “{openedLabel}”.", $"已開啟「{openedLabel}」。", $"已打开“{openedLabel}”。");
                }
            }
            else
            {
                message = AppUiLocale.T(lang, "Done.", "已完成。", "已完成。");
            }

            token.ThrowIfCancellationRequested();
            autonomousRunning = false;
            executing = false;
            UserTakeover.End();
            running = null;
            LocalTiming.Mark(TimingStage.Completed);
            activeTiming = null;
            Fill("");
            Report(message);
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
                }
            }
        }
    }

    private async Task<string?> ClickBestSearchResultAsync(FrontWindow window, string query, CancellationToken token)
    {
        for (int attempt = 0; attempt < 2; attempt++)
        {
            var clock = Stopwatch.StartNew();
            Target? best = null;
            int bestScore = 0;
            while (clock.Elapsed < TimeSpan.FromSeconds(attempt == 0 ? 5.5 : 2.5))
            {
                token.ThrowIfCancellationRequested();
                var live = window.Refresh() ?? window;
                var captureRect = ScreenVerify.VisibleRectFor(live);
                if (captureRect.IsEmpty) captureRect = live.Bounds;
                var targets = new List<Target>();
                try { targets.AddRange(await live.ReadControlsSnapshotAsync(token)); }
                catch (Exception) when (!token.IsCancellationRequested) { }
                if (targets.Count(t => (t.Box.Top - captureRect.Top) >= 120) < 6)
                {
                    try { targets.AddRange(await Vision.WordsAsync(live, new Command(Operation.Find, ""), token)); }
                    catch (Exception) when (!token.IsCancellationRequested) { }
                }

                var cards = TargetClassifier.BuildSearchResultCards(
                    ToSearchCardNodes(targets), captureRect.Left, captureRect.Top, captureRect.Width)
                    .Where(c => !c.IsSponsored)
                    .Where(c => !ActionReview.Required(c.Primary.Name))
                    .ToList();
                best = null;
                bestScore = 0;
                foreach (var card in cards)
                {
                    int score = TargetClassifier.ScoreSearchResultCard(card, query);
                    if (score > bestScore && card.Primary.SourceIndex >= 0 && card.Primary.SourceIndex < targets.Count)
                    {
                        bestScore = score;
                        best = targets[card.Primary.SourceIndex];
                    }
                }
                if (best != null && bestScore >= 14) break;
                await Task.Delay(400, token);
            }

            if (best != null && bestScore >= 12)
            {
                if (settings.GuideMode.IsChecked == true)
                {
                    agentOverlay.ShowTarget(best.Box, $"Guide · {best.Name}", guideMode: true, animate: settings.Animate, hideAfterMs: 3000);
                    return best.Name;
                }
                agentOverlay.ShowTarget(best.Box, best.Name, guideMode: false, animate: settings.Animate, hideAfterMs: 1200);
                await agentOverlay.GlideCursorAsync(best.Center, best.Name, guideMode: false, ripple: true, token);
                await window.ClickPointDirectAsync(best.Center, token.ThrowIfCancellationRequested, token);
                await Task.Delay(350, token);
                return best.Name;
            }

            if (attempt == 0)
            {
                Rect scrollRect = ScreenVerify.VisibleRectFor(window);
                if (scrollRect.IsEmpty) scrollRect = window.Bounds;
                var center = new Point(Math.Round(scrollRect.X + scrollRect.Width / 2.0), Math.Round(scrollRect.Y + scrollRect.Height / 2.0));
                await window.PointAsync(center, "down", token, () => { token.ThrowIfCancellationRequested(); return Task.CompletedTask; }, wheelDelta: 600);
            }
        }
        return null;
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
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        string lastMessage = "Done.";
        try
        {
            for (int i = 0; i < steps.Count; i++)
            {
                token.ThrowIfCancellationRequested();
                await UserTakeover.WaitWhilePausedAsync(token);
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
                    target = await NavigateOrOpenUrlAsync(step.Value,token);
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
                            lastMessage = await proposal.RunAsync(_ => { }, token, agentOverlay);
                        }
                        else
                        {
                            DisarmStreamingControls();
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
        await Task.Delay(120, token);
        await window.SendShortcutAsync(KeyShortcut.Parse("Ctrl+F"), token.ThrowIfCancellationRequested, token);
        await Task.Delay(120, token);
        await window.TypeDirectAsync(query, token.ThrowIfCancellationRequested, token);
        await Task.Delay(80, token);
        await window.SendShortcutAsync(KeyShortcut.Parse("Enter"), token.ThrowIfCancellationRequested, token);
        return $"Searched for {query}.";
    }

    private async Task RunBrowserShortcutDirectAsync(
        string shortcutCmd,
        string shortcutLabel,
        object sender,
        RoutedEventArgs e,
        CancellationTokenSource work,
        CancellationToken token,
        bool fromRemoteVoice)
    {
        if (settings.GuideMode.IsChecked == true)
            throw new InvalidOperationException("Guide mode: use the browser shortcut manually.");
        ForgetAnswer();
        int lang = settings.SelectedAppLanguage;
        var sc = Command.Parse(shortcutCmd);
        if (sc.Shortcut == null)
        {
            running = null;
            activeTiming = null;
            return;
        }
        executing = true;
        autonomousRunning = true;
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        try
        {
            FrontWindow? browserWin = target?.Refresh();
            if (browserWin == null || !AppLauncher.IsBrowser(browserWin.ProcessName))
            {
                var found = FrontWindow.FindWindow(null, "browser", target?.Handle.ToInt64());
                if (found != null)
                    browserWin = FrontWindow.ReadAllowMinimized((nint)found.Hwnd);
            }
            if (browserWin == null)
            {
                if (shortcutCmd.Equals("Press Ctrl+T", StringComparison.OrdinalIgnoreCase))
                {
                    ShowActivity(AppUiLocale.T(lang, "Opening browser…", "開啟瀏覽器…", "打开浏览器…"));
                    var (opened, _) = await AppLauncher.LaunchOrSwitchAsync("browser", null, false, TimeSpan.FromSeconds(10), token);
                    target = opened;
                    StartupLog.Write("action", $"shortcut {shortcutLabel} launched {opened.ProcessName}");
                    autonomousRunning = false;
                    executing = false;
                    UserTakeover.End();
                    running = null;
                    LocalTiming.Mark(TimingStage.Completed);
                    activeTiming = null;
                    Fill("");
                    Report(AppUiLocale.T(lang, $"Opened {opened.ProcessName}.", $"已開啟 {opened.ProcessName}。", $"已打开 {opened.ProcessName}。"));
                    if (fromRemoteVoice) await ContinueListeningIfEnabledAsync(sender, e, token);
                    return;
                }
                throw new InvalidOperationException(AppUiLocale.T(
                    lang,
                    "No browser window is open yet.",
                    "目前尚未開啟瀏覽器視窗。",
                    "当前尚未打开浏览器窗口。"));
            }
            ShowActivity($"{shortcutLabel}…");
            if (IsVisible && !barPinnedDuringRun) Hide();
            browserWin = await FrontWindow.ActivateWindowAsync(browserWin.Handle, token);
            target = browserWin;
            await browserWin.SendShortcutAsync(sc.Shortcut, token.ThrowIfCancellationRequested, token);
            StartupLog.Write("action", $"shortcut {shortcutLabel} -> {browserWin.ProcessName}");
            autonomousRunning = false;
            executing = false;
            UserTakeover.End();
            running = null;
            LocalTiming.Mark(TimingStage.Completed);
            activeTiming = null;
            Fill("");
            Report(AppUiLocale.T(lang, $"{shortcutLabel}.", $"已執行：{shortcutLabel}。", $"已执行：{shortcutLabel}。"));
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
                }
            }
        }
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
        UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
        int lang = settings.SelectedAppLanguage;
        ShowActivity(AppUiLocale.T(lang, $"Opening {appQuery}", $"開啟 {appQuery}", $"打开 {appQuery}"));
        if (IsVisible && !barPinnedDuringRun) Hide();
        try
        {
            var (opened, launched) = await AppLauncher.LaunchOrSwitchAsync(
                appQuery, url: null, newWindow: false, TimeSpan.FromSeconds(10), token);
            token.ThrowIfCancellationRequested();
            target = opened;
            sessionContext.RecordLaunchApp(opened.ProcessName);
            autonomousRunning = false;
            executing = false;
            UserTakeover.End();
            running = null;
            LocalTiming.Mark(TimingStage.Completed);
            activeTiming = null;
            Fill("");
            string name = opened.ProcessName;
            StartupLog.Write("action", $"launch app=\"{appQuery}\" result={(launched ? "launched" : "switched")} proc={name}");
            Report(launched
                ? AppUiLocale.T(lang, $"Opened {name}.", $"已開啟 {name}。", $"已打开 {name}。")
                : AppUiLocale.T(lang, $"Switched to {name}.", $"已切換到 {name}。", $"已切换到 {name}。"));
            Native.SetForegroundWindow(opened.Handle);
            if (fromRemoteVoice)
                await ContinueListeningIfEnabledAsync(sender, e, token);
        }
        catch (Exception err)
        {
            StartupLog.Write("action", $"launch_err app=\"{appQuery}\" {err.GetType().Name}: {err.Message}");
            throw;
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
                }
            }
        }
    }

    private async Task ContinueListeningIfEnabledAsync(object sender, RoutedEventArgs e, CancellationToken token)
    {
        if (liveMic != null || !handsFreeLoop || settings.ContinuousVoice.IsChecked != true || token.IsCancellationRequested) return;
        ScheduleNextVoiceTurn(sender, e);
        await Task.CompletedTask;
    }

    internal static bool LooksLikeOpenAppRequest(string rawInput)
    {
        string s = TargetClassifier.StripPolitePrefixes(rawInput);
        return System.Text.RegularExpressions.Regex.IsMatch(
            s,
            @"^(?:(?:open|launch|start|run|switch to|go to|focus)\s+|(?:打开|打開|启动|啟動|切换到|切換到|开启|開啟))",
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
            TargetClassifier.StripPolitePrefixes(rawInput),
            @"^(?:open|launch|start|switch to|打开|打開|启动|啟動|切换到|切換到)\s*(.+?)\s*(?:,?\s+(?:and\s+)?then\s+|，?\s*(?:然后|然後|接着|接著|并|並)\s*)(.+)$",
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
            UserTakeover.Begin(isGuideMode: settings.GuideMode.IsChecked == true);
            await RestoreTargetAsync(proposal.Window, work.Token);
            await RunProposalAsync(proposal, work);
        }
        catch (Exception error) { EndRun(work, error); }
    }

    private void EndRun(CancellationTokenSource work, Exception error)
    {
        if (running != work) return;
        StartupLog.Write("action", $"end_run err={error.GetType().Name}: {error.Message}");
        LocalTiming.Mark(error is OperationCanceledException ? TimingStage.Stopped : TimingStage.Failed);
        if (barge.Held && error is OperationCanceledException)
        {
            running = null;
            executing = false;
            UserTakeover.End();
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
            }, work.Token, agentOverlay);
            await UserTakeover.WaitWhilePausedAsync(work.Token);
            if (running == work)
            {
                bool resumeHandsFree = handsFreeLoop && proposal.ListenForCorrection;
                Fill("");
                // Return through the same teardown as Stop, including the microphone,
                // input hooks and a bar hidden by a full-screen target.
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
                        if (DesktopAgent.TryDecomposeCompoundPlan(transcript) != null)
                        {
                            Report("Check the transcript, then press Enter to preview.");
                            return;
                        }
                        var command = Command.Parse(transcript);
                        if (command.Kind == Operation.Stop)
                        {
                            Fill("");
                            Cancel("Stopped.");
                            return;
                        }
                        bool canLaunchWithoutWindow = command.Kind is Operation.Click or Operation.Find &&
                            LooksLikeOpenAppRequest(transcript) &&
                            (AppLauncher.CanResolveOrRunning(command.Text) || TargetClassifier.IsKnownWebsiteName(command.Text));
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
                    snap, partialTier, settings.SpeechLanguage.SelectedIndex, null, token, isPartial: true);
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
                await UserTakeover.WaitWhilePausedAsync(token);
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
        if (settings.GuideMode.IsChecked == true)
            return "Guide mode: no actions were performed. Find a visible control instead.";
        if (EarlyIntent.IsStop(stepCmd))
            throw new OperationCanceledException();
        conversationMemory.Add("action", $"Started: {stepCmd}");
        // 1. Instant native browser/tab shortcuts (10 ms, zero LLM delay)
        if (EarlyIntent.TryBrowserShortcut(stepCmd, out string scCmd, out string scLabel))
        {
            desktopHud.ClearSubtitle();
            var sc = Command.Parse(scCmd);
            var win = target?.Refresh() ?? FrontWindow.Current() ?? FrontWindow.TopExternal();
            if (win != null && !AppLauncher.IsBrowser(win.ProcessName))
                throw new InvalidOperationException("Browser shortcuts only run in a browser window.");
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

        // 2. Use the same window-aware open resolver for live/streaming clauses.
        if (OpenRouting.Parse(stepCmd) is { } openRequest)
        {
            var window = FrontWindow.Current() ?? target?.Refresh() ?? FrontWindow.TopExternal();
            target = window;
            var labels = new List<string>();
            if ((openRequest.Kind == OpenKind.Visible || (openRequest.Kind == OpenKind.Automatic &&
                TargetClassifier.ResolveSite(openRequest.Target) == null)) && window != null)
            {
                var controls = await window.ReadControlsSnapshotAsync(token);
                labels.AddRange(controls.Where(t => t.Role is "Button" or "Hyperlink" or "MenuItem" or "TabItem" or
                    "ListItem" or "TreeItem" or "SplitButton" or "ComboBox" or "RadioButton" or "CheckBox").Select(t => t.Name));
            }
            var decision = OpenRouting.Resolve(openRequest, window != null && AppLauncher.IsBrowser(window.ProcessName),
                window != null, labels, AppLauncher.CanResolveOrRunning, AppLauncher.ResolveFuzzyName, allowFuzzy: true);
            if (decision.Route == OpenRoute.Clarify) throw new InvalidOperationException(decision.Reason);
            if (decision.Route == OpenRoute.Website && decision.Site is { } site)
            {
                var nav = await NavigateOrOpenUrlAsync(site.HomeUrl, token);
                if (nav != null) target = nav;
                return $"Opened {site.DisplayName}.";
            }
            if (decision.Route == OpenRoute.Application)
            {
                var (opened, launched) = await AppLauncher.LaunchOrSwitchAsync(decision.Target, null, false, TimeSpan.FromSeconds(18), token);
                target = opened;
                return launched ? $"Opened {opened.ProcessName}" : $"Switched to {opened.ProcessName}";
            }
            // Resolve through the same read/preview/revalidate implementation.
            if (ActionReview.Required(decision.Target))
                throw new InvalidOperationException($"“{decision.Target}” requires explicit review. Use the preview command instead.");
            parsed = new Command(Operation.Click, decision.Target);
            stepCmd = "click " + decision.Target;
        }
        if (parsed.Kind == Operation.Open)
        {
            ShowHudActing($"Opening {parsed.Text}…", settings.Animate);
            var navWin = await NavigateOrOpenUrlAsync(parsed.Text, token);
            if (navWin != null) target = navWin;
            await Task.Delay(350, token);
            return $"Opened {parsed.Text}";
        }
        if (parsed.Kind == Operation.Launch)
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
        if (!Command.RequiresAtomicRouting(stepCmd) && DesktopAgent.TrySearchQuery(stepCmd) is { } searchQ)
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
            if (parsed.Kind == Operation.Find)
            {
                var guide = await Review.PrepareAsync(parsed, activeWin, null, token);
                Highlight(guide.Initial, $"Guide · {parsed.Text}", true);
                return $"Located {parsed.Text}.";
            }
            if (parsed.Kind == Operation.Type && !string.IsNullOrWhiteSpace(parsed.Text))
            {
                ShowHudActing("Typing…", settings.Animate);
                await activeWin.TypeDirectAsync(parsed.Text, () => token.ThrowIfCancellationRequested(), token);
                return "Typed text";
            }
            var proposal = await Review.PrepareAsync(parsed, activeWin, model, token);
            ShowHudActing(parsed.Summary, settings.Animate);
            return await proposal.RunAsync(_ => { }, token, agentOverlay);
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
        if (SessionContext.IsNoiseUtterance(spoken))
        {
            StartupLog.Write("voice", $"ignored_noise spoken=\"{spoken}\"");
            if (handsFreeLoop) { ScheduleNextVoiceTurn(sender, e, afterEmpty: true); return; }
            Cancel(AppUiLocale.T(settings.SelectedAppLanguage, "No command detected. Try again.", "未偵測到指令，請再試一次。", "未检测到指令，请再试一次。"));
            return;
        }
        if (EarlyIntent.IsStop(spoken))
        {
            Fill("");
            Cancel("Stopped.");
            return;
        }

        if (Command.RequiresAtomicRouting(spoken) || settings.GuideMode.IsChecked == true)
        {
            CancelInFlightStepOnly();
            dispatchedClauseCores.Clear();
            conversationMemory.PendingQuestion = null;
            Fill(spoken, requireReview: false, dictatedLocally: true);
            StartPreview(sender, e, micTiming, fromRemoteVoice);
            return;
        }

        if (model is LayaModel && DesktopAgent.IsGreetingOrIdentityQuery(spoken))
        {
            conversationMemory.PendingQuestion = null;
            conversationMemory.Add("user", spoken);
            ShowAssistantReply(spoken, BuildLayaGreetingReply(), offlinePrompt: false, fromVoice: true);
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
