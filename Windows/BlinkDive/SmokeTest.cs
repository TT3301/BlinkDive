using System.Text.Json;
using System.Windows.Threading;

namespace BlinkDive;

internal static class SmokeTest
{
    private const string SmokeSecretName = "SmokeTestTempKey";

    internal static int Run(string? reportPath)
    {
        var checks = new List<object>();
        bool passed = true;

        void Check(string name, Action action)
        {
            try
            {
                action();
                checks.Add(new { name, ok = true });
            }
            catch (Exception error)
            {
                passed = false;
                StartupLog.Write($"smoke:{name}", error);
                checks.Add(new { name, ok = false, error = $"{error.GetType().Name}: {error.Message}" });
            }
        }

        string?[] loadedModules = [];
        try
        {
            StartupLog.RecordEnvironment("smoke-test");
            using var single = new Mutex(true, $@"Local\BlinkDive.Windows.Smoke.{Environment.ProcessId}", out bool first);
            if (!first) throw new InvalidOperationException("Smoke mutex already held.");

            var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            StartupLog.InstallHandlers(app, interactive: false);

            var bar = new Bar(preview: true) { SkipFirstRunSetup = true };
            app.MainWindow = bar;
            try
            {
                Check("bar_window_and_overlay", () =>
                {
                    bar.Show();
                    bar.UpdateLayout();
                    if (!bar.IsLoaded) throw new InvalidOperationException("Bar did not load.");
                    if (bar.TrayIconHandle == null) throw new InvalidOperationException("Tray icon is null.");
                    if (!bar.TrayVisible) throw new InvalidOperationException("Tray icon is not visible.");
                });

                Check("command_bar_returns_after_activity", bar.VerifyActivityReturnSmoke);
                Check("preferences_window_all_tabs", () =>
                {
                    bar.VerifyPreferencesSmoke();
                    foreach (string key in new[] { "WinBg", "Panel", "GroupFill", "PrimaryBg", "PrimaryFg", "SecondaryBg", "GlassPanel", "GlassBorder", "SubtlePill", "FieldFill", "FieldBorder", "Ink", "Muted", "Outline", "StopColor" })
                    {
                        if (app.Resources[key] == null)
                            throw new InvalidOperationException($"Missing dynamic theme resource: {key}");
                    }
                    var review = new CodexReview();
                    review.Measure(new Size(448, 300));
                    review.Close();
                    var live = new LiveStatus();
                    live.Start("Listening…", microphone: true, animate: true);
                    live.Sample(28);
                    live.ShowActing("Starting…", animate: true);
                    live.Measure(new Size(440, 120));
                    live.ShowSubtitle("example");
                    live.Reset();
                    if (live.SubtitleCard.Visibility != Visibility.Collapsed || live.SubtitleText.Text.Length != 0)
                        throw new InvalidOperationException("Reset left a stale voice subtitle.");
                    if (!EarlyIntent.TryReady("Open Notepad", out _))
                        throw new InvalidOperationException("Early intent missed a complete launch.");
                    if (EarlyIntent.TryReady("Open Notepad then", out _))
                        throw new InvalidOperationException("Early intent started on an unfinished clause.");
                });

                Check("wpf_native_modules_loaded", () =>
                {
                    using var proc = Process.GetCurrentProcess();
                    var modules = proc.Modules.Cast<ProcessModule>()
                        .Where(m => m.ModuleName.Contains("wpfgfx", StringComparison.OrdinalIgnoreCase) ||
                                    m.ModuleName.Contains("PresentationNative", StringComparison.OrdinalIgnoreCase) ||
                                    m.ModuleName.Contains("D3DCompiler", StringComparison.OrdinalIgnoreCase) ||
                                    m.ModuleName.Contains("PenImc", StringComparison.OrdinalIgnoreCase) ||
                                    m.ModuleName.Contains("vcruntime140_cor3", StringComparison.OrdinalIgnoreCase) ||
                                    m.ModuleName.Contains("coreclr", StringComparison.OrdinalIgnoreCase))
                        .Select(m => m.FileName)
                        .OrderBy(p => p, StringComparer.OrdinalIgnoreCase)
                        .ToArray();
                    loadedModules = modules;
                    bool hasWpfGfx = modules.Any(p => Path.GetFileName(p!).Equals("wpfgfx_cor3.dll", StringComparison.OrdinalIgnoreCase));
                    bool hasPres = modules.Any(p => Path.GetFileName(p!).Equals("PresentationNative_cor3.dll", StringComparison.OrdinalIgnoreCase));
                    if (!hasWpfGfx || !hasPres)
                        throw new InvalidOperationException($"Missing required WPF native DLLs. Loaded: {string.Join(", ", modules)}");
                });

                Check("command_grammar_and_chinese", () =>
                {
                    if (Command.Parse("Find Settings").Kind != Operation.Find)
                        throw new InvalidOperationException("Find Settings parse failed.");
                    if (Command.Parse("点击 Save As") != new Command(Operation.Click, "Save As"))
                        throw new InvalidOperationException("Chinese space preservation failed.");
                    if (Command.Parse("打印") != new Command(Operation.Click, "打印"))
                        throw new InvalidOperationException("Chinese print command failed.");
                    if (Command.Parse("输入 先去然后回来") != new Command(Operation.Type, "先去然后回来"))
                        throw new InvalidOperationException("Chinese literal type with 然后 failed.");
                    if (Command.Parse("Click Settings then click Dark then verify Enabled").Steps is not ["Settings", "Dark"])
                        throw new InvalidOperationException("Sequence parse failed.");
                });

                if (ChatGPTAccount.HasCodexCredentialConsent()) Check("dpapi_secret_store_roundtrip", () =>
                {
                    SecretStore.Save(SmokeSecretName, "blinkdive-smoke-value");
                    try
                    {
                        string loaded = SecretStore.Load(SmokeSecretName);
                        if (loaded != "blinkdive-smoke-value")
                            throw new InvalidOperationException("DPAPI round-trip mismatch.");
                    }
                    finally
                    {
                        SecretStore.Delete(SmokeSecretName);
                    }
                    if (SecretStore.Load(SmokeSecretName).Length != 0)
                        throw new InvalidOperationException("DPAPI delete failed.");
                });

                Check("chatgpt_oauth_and_whisper_runtime", () =>
                {
                    string authUrl = ChatGPTAccount.BuildAuthorizeUrl("smoke-challenge", "smoke-state");
                    if (!authUrl.Contains("app_EMoamEEZ73f0CkXaXp7hrann", StringComparison.Ordinal))
                        throw new InvalidOperationException("ChatGPT OAuth authorize URL invalid.");
                    if (LocalWhisperAsr.Models.Length < 3)
                        throw new InvalidOperationException("Local Whisper specs missing.");
                    LocalWhisperAsr.VerifyNativeLoadable();
                });

                Check("mcp_window_enum_and_frame_diff", () =>
                {
                    var windows = FrontWindow.ListWindows();
                    if (windows.Any(w => w.Process.Equals("BlinkDive", StringComparison.OrdinalIgnoreCase)))
                        throw new InvalidOperationException("ListWindows failed to exclude BlinkDive process.");
                    var sampleA = new byte[64 * 36 * 3];
                    var sampleB = (byte[])sampleA.Clone();
                    for (int i = 0; i < 300; i++) sampleB[i] = 220;
                    var diff = ScreenVerify.Compare(
                        new FrameSnapshot(new Rect(0, 0, 800, 600), 800, 600, "Before", "a1", sampleA, 64, 36),
                        new FrameSnapshot(new Rect(0, 0, 800, 600), 800, 600, "After", "b2", sampleB, 64, 36));
                    if (!diff.ScreenChanged || !diff.TitleChanged || diff.PixelDiffPercent <= 0)
                        throw new InvalidOperationException("FrameDiff verification failed.");
                    var press = Command.Parse("Press Ctrl+L");
                    if (press.Kind != Operation.Press || press.Shortcut == null)
                        throw new InvalidOperationException("Press shortcut parsing failed.");
                    var app = AppLauncher.Resolve("chrome");
                    if (app != null && !File.Exists(app.ExecutablePath))
                        throw new InvalidOperationException("Resolved Chrome path does not exist.");
                    var parsedVision = VisionPlanner.ParseAction("{\"action\":\"click_element\",\"id\":2,\"reason\":\"test\"}");
                    if (VisionPlanner.ToCommand(parsedVision).ElementIndex != 2)
                        throw new InvalidOperationException("VisionPlanner mapping failed.");
                    var wav = RemoteAsr.WrapPcm16ToWav(new byte[320], 16000);
                    if (wav.Length != 364)
                        throw new InvalidOperationException("RemoteAsr WAV header failed.");
                });

                Check("skydive_tray_shortcut_and_updater", () =>
                {
                    // Closing the bar must hide to tray instead of exiting.
                    bar.Show();
                    bar.Close();
                    if (bar.IsVisible) throw new InvalidOperationException("Closing Bar did not hide it to tray.");
                    if (!bar.TrayVisible) throw new InvalidOperationException("Closing Bar dismissed the tray icon.");

                    // Updater must strictly use /releases/latest and reject v0.4.2 / prereleases.
                    if (!UpdateChecker.LatestReleaseApiUrl.EndsWith("/releases/latest", StringComparison.Ordinal))
                        throw new InvalidOperationException("UpdateChecker must query /releases/latest, never /tags.");
                    if (UpdateChecker.ParseLatestReleaseJson("""{"tag_name":"v0.4.2","draft":false,"prerelease":false,"name":"v0.4.2 · First public preview","assets":[]}""") != null)
                        throw new InvalidOperationException("UpdateChecker failed to block legacy preview v0.4.2.");
                    if (!ShortcutConfig.TryParse("Ctrl+Shift+Space", "skydive", out var sc) || sc == null || !sc.IsValid)
                        throw new InvalidOperationException("ShortcutConfig failed to parse Skydive default.");
                });

                // Pump dispatcher briefly to catch deferred Loaded/animation/theme errors.
                Check("dispatcher_pump", () =>
                {
                    var frame = new DispatcherFrame();
                    var timer = new DispatcherTimer(DispatcherPriority.ApplicationIdle) { Interval = TimeSpan.FromMilliseconds(250) };
                    timer.Tick += (_, _) => { timer.Stop(); frame.Continue = false; };
                    timer.Start();
                    Dispatcher.PushFrame(frame);
                });
            }
            finally
            {
                bar.ForceClose();
                app.Shutdown();
            }
        }
        catch (Exception error)
        {
            passed = false;
            StartupLog.Write("smoke:fatal", error);
            checks.Add(new { name = "fatal", ok = false, error = $"{error.GetType().Name}: {error.Message}" });
        }

        string json = JsonSerializer.Serialize(new
        {
            passed,
            version = typeof(SmokeTest).Assembly.GetName().Version?.ToString(),
            processPath = Environment.ProcessPath,
            logPath = StartupLog.LogPath,
            loadedModules,
            checks
        }, new JsonSerializerOptions { WriteIndented = true });

        if (!string.IsNullOrWhiteSpace(reportPath))
        {
            string? dir = Path.GetDirectoryName(reportPath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            File.WriteAllText(reportPath, json);
        }
        StartupLog.Write("smoke-result", passed ? "PASS" : "FAIL");
        return passed ? 0 : 1;
    }
}
