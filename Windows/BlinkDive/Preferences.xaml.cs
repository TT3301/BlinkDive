using Microsoft.Win32;
using System.Runtime.InteropServices;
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
    internal ProviderInfo? SelectedProvider { get; private set; }
    internal bool SuppressKeyPersistence { get; private set; }

    internal event Action<ProviderInfo>? ProviderSelected;
    internal event Action? SponsorClicked;
    internal event Action? DiagnosticsRequested;
    internal event Action<string>? DiagnosticActionClicked;
    internal event Action<string>? InstaBoxModelUseRequested;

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

    public Preferences()
    {
        InitializeComponent();
        Theme.SelectedIndex = Math.Clamp(Read("Theme", 0), 0, 2);
        ChristmasSnow.IsChecked = Read("ChristmasSnow", 0) == 1;
        Snow.IsEnabledSnow = ChristmasSnow.IsChecked == true;
        TrayIcon.SelectedIndex = Math.Clamp(Read("TrayIcon", 0), 0, 1);
        Motion.IsChecked = Read("Motion", 1) == 1;
        Speak.IsChecked = Read("Speak", 0) == 1;
        ConfirmBeforeRunning.IsChecked = Read("RunDirectCommands", 0) != 1;
        GuideMode.IsChecked = Read("GuideMode", 0) == 1;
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
        InstaBoxAddModelBox.SelectedIndex = 0;
        RefreshWhisperStatus();
        ShowLiveChoice();
        UpdateDirectHint();

        ConfirmBeforeRunning.Click += (_, _) =>
        {
            Save("RunDirectCommands", ConfirmBeforeRunning.IsChecked == false ? 1 : 0);
            UpdateDirectHint();
        };
        GuideMode.Click += (_, _) => Save("GuideMode", GuideMode.IsChecked == true ? 1 : 0);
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
            ShowLiveChoice();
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
            RefreshProviderList();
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
                RefreshProviderList();
            };
        }
        BackToProviders.Click += (_, _) => ShowProviderDirectory();
        ToggleVisionServer.Click += (_, _) =>
        {
            bool expand = VisionServerDetails.Visibility != Visibility.Visible;
            VisionServerDetails.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
            ToggleVisionServer.Content = expand ? "Hide" : "Configure";
        };
        RunDiagnosticsButton.Click += (_, _) => DiagnosticsRequested?.Invoke();
        Sections.SelectionChanged += (_, e) =>
        {
            if (e.Source == Sections && Sections.SelectedIndex == 4)
                DiagnosticsRequested?.Invoke();
        };
        Done.Click += (_, _) => Close();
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
        // Gentle, predictable scrolling (~50px per notch instead of erratic jumps).
        double step = -e.Delta * 0.42;
        sv.ScrollToVerticalOffset(Math.Clamp(sv.VerticalOffset + step, 0, sv.ScrollableHeight));
        e.Handled = true;
    }

    private void OnProviderListWheel(object sender, MouseWheelEventArgs e)
    {
        if (sender is not ListBox lb) return;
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
            DiagSummaryTitle.Text = "All systems ready";
            DiagSummarySub.Text = $"Checked at {DateTime.Now:HH:mm:ss} · Permissions, OCR, app discovery, and AI model are healthy.";
        }
    }

    private void OnProviderRowClick(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string id && ProviderCatalog.Find(id) is { } info)
            ProviderSelected?.Invoke(info);
    }

    private void OnProviderRowMouseUp(object sender, MouseButtonEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string id && ProviderCatalog.Find(id) is { } info)
        {
            e.Handled = true;
            ProviderSelected?.Invoke(info);
        }
    }

    internal void RefreshProviderList()
    {
        var items = ProviderCatalog.Filter(ProviderSearch.Text, selectedCategory);
        ProviderCountBadge.Text = ProviderSearch.Text.Trim().Length > 0
            ? $"{items.Count} of {ProviderCatalog.All.Count}"
            : $"{ProviderCatalog.All.Count}";
        CatAll.Content = $"All ({ProviderCatalog.All.Count})";

        ProviderList.ItemsSource = items.Select(p =>
        {
            bool connected = activeProviderId != null && p.Id.Equals(activeProviderId, StringComparison.OrdinalIgnoreCase);
            bool saved = !connected && ProviderCatalog.HasSavedKey(p);
            string badge = connected ? "Active" : saved ? "Saved" : "";
            return new ProviderListItem(
                p.Id,
                p.Name,
                p.Subtitle,
                MakeInitials(p.Name),
                badge,
                connected ? Visibility.Visible : Visibility.Collapsed);
        }).ToArray();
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

        SaveConnectProvider.Content = info.IsJev ? "Use TypeSafe Jev" : "Connect & save";
        TestProviderButton.Visibility = info.IsJev ? Visibility.Collapsed : Visibility.Visible;

        ProviderDirectoryView.Visibility = Visibility.Collapsed;
        ProviderDetailView.Visibility = Visibility.Visible;
    }

    internal void UpdateActiveModel(ModelClient? client, string? providerId = null, string? subtitle = null)
    {
        activeProviderId = client == null ? null : (providerId ?? (client is Codex ? "chatgpt" : client is JevModel ? "typesafe-jev" : "custom"));
        if (client == null)
        {
            ActiveStatusDot.Fill = (Brush)Application.Current.Resources["TextTertiary"];
            ActiveModelTitle.Text = "No model connected";
            ActiveModelSub.Text = "Choose ChatGPT, InstaBox GPU, or a provider below.";
            DisconnectActive.Visibility = Visibility.Collapsed;
            Connect.Content = "Sign in";
            Provider.Text = "Direct OAuth browser sign-in with your ChatGPT account — no Codex CLI or API key needed.";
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
                Connect.Content = "Sign out";
                Provider.Text = !string.IsNullOrWhiteSpace(gptAcct.Email)
                    ? $"Signed in as {gptAcct.Email}. Switch ChatGPT models above anytime."
                    : $"Signed in ({gptAcct.Model}). Switch ChatGPT models above anytime.";
            }
            else if (client is Codex codexClient)
            {
                Connect.Content = "Disconnect ChatGPT";
                Provider.Text = $"Signed in ({codexClient.Model}). Switch models above anytime.";
            }
            else
            {
                Connect.Content = "Sign in";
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
            ? $"{spec.DisplayName} is downloaded and ready offline (English + 中文)."
            : $"{spec.DisplayName} — not downloaded yet (auto-downloads on first mic press, or download now).";
        DownloadWhisperButton.Content = downloaded ? "Ready" : "Download";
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

    private void ShowLiveChoice()
    {
        bool gemini = LiveVoice.SelectedIndex == 1;
        bool codex = LiveVoice.SelectedIndex == 2;
        GeminiKeyPanel.Visibility = gemini ? Visibility.Visible : Visibility.Collapsed;
        BlinkDiveLiveHint.Visibility = gemini ? Visibility.Collapsed : Visibility.Visible;
        if (codex)
        {
            bool hasSession = ChatGPTAccount.HasCodexOrSavedSession();
            bool hasCli = IsCodexCliInstalled();
            CodexInstallPanel.Visibility = hasCli ? Visibility.Collapsed : Visibility.Visible;
            if (hasSession)
            {
                BlinkDiveLiveHint.Text = "Codex Live active — uses our full-duplex mic + ChatGPT voice endpoint for fast, accurate transcription.";
            }
            else if (hasCli)
            {
                BlinkDiveLiveHint.Text = "Codex CLI detected. Sign in with ChatGPT (or run codex login) to activate Codex Live.";
            }
            else
            {
                BlinkDiveLiveHint.Text = "Codex CLI is not installed yet. Click Install Codex below to set it up in one click.";
            }
        }
        else
        {
            CodexInstallPanel.Visibility = Visibility.Collapsed;
            if (!gemini)
                BlinkDiveLiveHint.Text = "Local dictation stays on this PC. Press Esc to stop.";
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
        try { Registry.SetValue(RegistryKeyPath, name, value); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            ShowFeedback("Windows could not save this preference.");
        }
    }

    internal void Save(string name, int value)
    {
        try { Registry.SetValue(RegistryKeyPath, name, value); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            ShowFeedback("Windows could not save this preference.");
        }
    }

    private void OpenSetupGuideClicked(object sender, RoutedEventArgs e)
    {
        var setup = new StartSetup(previewOnly: false) { Owner = this };
        setup.ShowDialog();
        ContinuousVoice.IsChecked = Read("ContinuousVoice", 1) == 1;
        LiveVoice.SelectedIndex = Math.Clamp(Read("LiveVoice", 0), 0, 2);
        ChristmasSnow.IsChecked = Read("ChristmasSnow", 0) == 1;
        Snow.IsEnabledSnow = ChristmasSnow.IsChecked == true;
        ShowLiveChoice();
    }

    public void ShowFeedback(string message)
    {
        Feedback.Text = message;
        FeedbackBar.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    internal void ApplyThemeNowForTest() => ApplyTheme();

    private void ApplyTheme()
    {
        if (applyingTheme) return;
        applyingTheme = true;
        try
        {
            const string systemKey = @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
            bool light = Theme.SelectedIndex == 1 || (Theme.SelectedIndex == 0 &&
                Registry.GetValue(systemKey, "AppsUseLightTheme", 1) as int? != 0);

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

            // Pure black (#000000) Dark Mode + crisp pure white Light Mode (Linear / Raycast / macOS tokens)
            Set("WinBg", "#F5F5F7", "#000000", SystemColors.WindowBrush);
            Set("Panel", "#FFFFFF", "#000000", SystemColors.WindowBrush);
            Set("GroupFill", "#FAFAFC", "#0A0A0C", SystemColors.WindowBrush);
            Set("PopupBg", "#FFFFFF", "#0E0E11", SystemColors.WindowBrush);
            Set("CardHover", "#F1F1F4", "#121216", SystemColors.ControlBrush);
            Set("SecondaryBg", "#FFFFFF", "#111114", SystemColors.ControlBrush);
            Set("PrimaryBg", "#111113", "#FFFFFF", SystemColors.HighlightBrush);
            Set("PrimaryFg", "#FFFFFF", "#000000", SystemColors.HighlightTextBrush);
            Set("NavHover", "#0A000000", "#0DFFFFFF", SystemColors.ControlBrush);
            Set("NavSelected", "#11000000", "#16FFFFFF", SystemColors.HighlightBrush);
            Set("GlassPanel", "#F5FFFFFF", "#F2050507", SystemColors.WindowBrush);
            Set("GlassBorder", "#1F000000", "#22FFFFFF", SystemColors.ActiveBorderBrush);
            Set("SubtlePill", "#EFEFF2", "#141418", SystemColors.ControlBrush);
            Set("FieldFill", "#FFFFFF", "#060608", SystemColors.WindowBrush);
            Set("FieldBorder", "#D8D8DE", "#222228", SystemColors.ActiveBorderBrush);
            Set("BorderStrong", "#B8B8C2", "#34343D", SystemColors.ActiveBorderBrush);
            Set("FocusStroke", "#111113", "#FFFFFF", SystemColors.HighlightBrush);
            Set("ScrollThumb", "#C7C7CC", "#26262C", SystemColors.ControlDarkBrush);
            Set("ToggleStrokeOff", "#8E8E93", "#52525B", SystemColors.ControlDarkBrush);
            Set("ToggleThumbOff", "#FFFFFF", "#A1A1AA", SystemColors.WindowTextBrush);
            Set("ToggleTrackOff", "#D1D1D6", "#222227", SystemColors.ControlBrush);
            Set("Ink", "#111113", "#F5F5F7", SystemColors.WindowTextBrush);
            Set("Muted", "#636366", "#8E8E93", SystemColors.WindowTextBrush);
            Set("TextTertiary", "#8E8E93", "#5C5C63", SystemColors.GrayTextBrush);
            Set("Outline", "#E5E5EA", "#1A1A1F", SystemColors.ActiveBorderBrush);
            Set("Mint", "#111113", "#3ECF8E", SystemColors.HighlightBrush);
            Set("OnMint", "#FFFFFF", "#000000", SystemColors.HighlightTextBrush);
            Set("StopColor", "#D94848", "#E05252", SystemColors.HighlightBrush);

            var handle = new WindowInteropHelper(this).Handle;
            int dark = light ? 0 : 1;
            int roundCorners = 2; // DWMWCP_ROUND
            int captionColor = light ? 0x00F7F5F5 : 0x00000000; // True pure black #000000 title bar in dark mode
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

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (e.Key is not (Key.F11 or Key.Escape)) return;
        e.Handled = true;
        if (e.IsRepeat) return;
        if (beforeFullScreen != null) ExitFullScreen();
        else if (e.Key == Key.Escape)
        {
            if (ProviderDetailView.Visibility == Visibility.Visible) ShowProviderDirectory();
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
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(nint hwnd, int attribute, ref int value, int size);
}
