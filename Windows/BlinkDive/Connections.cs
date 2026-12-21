using System.Net;
using System.Windows.Media.Imaging;
using QRCoder;

namespace BlinkDive;

public sealed record InstaBoxModelRow(string Name, string RoleLabel, string StatusLabel);

public partial class Bar
{
    private readonly Preferences settings = new();
    private ModelClient? model;
    private string? activeProviderId;
    private int requestCount;
    private int unknownCount;
    private long inputTokens;
    private long outputTokens;
    private long cachedTokens;
    private int missingCache;
    private PhoneBridge? phone;
    private CommandReceipt? phoneReceipt;
    private Process? instaBoxTunnel;
    private int? instaBoxTunnelPort;
    private string? instaBoxTunnelSandbox;
    private string? instaBoxTunnelGpu;
    private bool instaBoxVerified;
    private TaskCompletionSource<bool>? instaBoxAuditTcs;

    private void FinishPhoneCommand(CommandStatus status)
    {
        if (phoneReceipt == null) return;
        phoneReceipt.Status = status;
        phoneReceipt = null;
    }

    private void SetupPreferences()
    {
        settings.Connect.Click += ToggleChatGptSignIn;
        settings.DownloadWhisperButton.Click += DownloadLocalWhisperAsync;
        settings.DisconnectActive.Click += (_, _) =>
        {
            Disconnect();
            Report("Model disconnected.");
        };
        settings.CopyCodexInstall.Click += (_, _) =>
        {
            Clipboard.SetText("npm install -g @openai/codex");
            settings.ShowFeedback("Copied: npm install -g @openai/codex — run in terminal, then click Sign in with ChatGPT.");
        };
        settings.AddCodex.Click += ToggleCodex;
        settings.CopyCodexPrompt.Click += (_, _) =>
        {
            Clipboard.SetText(settings.CodexPrompt.Text);
            settings.CodexPromptStatus.Text = "Copied! Start a new Codex session and paste this prompt.";
            settings.CodexPromptStatus.Visibility = Visibility.Visible;
        };
        settings.Models.SelectionChanged += SelectModel;
        settings.Pair.Click += TogglePhone;
        settings.TestServer.Click += TestVisionVoiceServer;
        settings.SponsorClicked += () => OpenExternalUrl("https://instabox.sh");
        settings.OpenInstaBoxSite.Click += (_, _) => OpenExternalUrl("https://instabox.sh");
        settings.ToggleInstaBox.Click += async (_, _) =>
        {
            bool expand = settings.InstaBoxDetails.Visibility != Visibility.Visible;
            settings.InstaBoxDetails.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
            settings.ToggleInstaBox.Content = expand ? "Hide" : (instaBoxVerified ? "Manage" : "Connect");
            if (expand) await RefreshInstaBoxAuthBadgeAsync();
        };
        settings.ToggleInstaBoxAdvanced.Click += (_, _) =>
        {
            bool show = settings.InstaBoxAdvancedPanel.Visibility != Visibility.Visible;
            settings.InstaBoxAdvancedPanel.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            settings.ToggleInstaBoxAdvanced.Content = show ? "Hide advanced" : "Advanced options";
        };
        settings.InstaBoxModelUseRequested += OnUseInstaBoxModelRequested;
        settings.LoginInstaBox.Click += LoginInstaBoxGuided;
        settings.EvaluateInstaBox.Click += EvaluateInstaBoxAsync;
        settings.ToggleInstaBoxTunnel.Click += ToggleInstaBoxTunnelAsync;
        settings.CopyInstaBoxPairCmd.Click += (_, _) =>
        {
            if (!string.IsNullOrWhiteSpace(settings.InstaBoxPairCommandText.Text))
            {
                Clipboard.SetText(settings.InstaBoxPairCommandText.Text);
                settings.InstaBoxStatus.Text = $"Copied: {settings.InstaBoxPairCommandText.Text} — run it on InstaBox and enter Y twice.";
            }
        };
        settings.RefreshInstaBoxModels.Click += async (_, _) => await RefreshInstaBoxModelsAsync();
        settings.AddInstaBoxModelBtn.Click += AddInstaBoxModelAsync;
        settings.ApproveInstaBoxAudit.Click += (_, _) => instaBoxAuditTcs?.TrySetResult(true);
        settings.CancelInstaBoxAudit.Click += (_, _) => instaBoxAuditTcs?.TrySetResult(false);
        SetInstaBoxModelsUnlocked(false);
        settings.CopyInstaBoxInstall.Click += CopyInstaBoxInstallCommand;
        settings.InstaBoxModelPreset.SelectionChanged += (_, _) => UpdateInstaBoxModelEstimate();
        if (settings.InstaBoxModelPreset.SelectedIndex < 0) settings.InstaBoxModelPreset.SelectedIndex = 0;
        if (settings.InstaBoxAddModelBox.SelectedIndex < 0) settings.InstaBoxAddModelBox.SelectedIndex = 0;
        UpdateInstaBoxModelEstimate();
        settings.VerifyInstaBox.Click += VerifyInstaBoxAsync;
        settings.ApplyInstaBoxLoopback.Click += ApplyInstaBoxLoopbackUrls;
        settings.ClearInstaBoxKey.Click += (_, _) =>
        {
            SecretStore.Delete("InstaBoxApiKey");
            SecretStore.Delete("InstaBoxServerToken");
            settings.ClearInstaBoxKeyFromMemory();
            settings.ClearInstaBoxServerTokenFromMemory();
            settings.InstaBoxStatus.Text = "Saved InstaBox API key & server bearer token cleared.";
        };
        settings.Interfaces.SelectionChanged += ChangeAddress;
        settings.TrayIcon.SelectionChanged += (_, _) => UpdateTrayIcon();
        settings.CustomizationChanged += ApplyCustomizationToBarAndHud;
        settings.IsVisibleChanged += (_, _) =>
        {
            if (!settings.IsVisible)
            {
                if (running != null) Cancel();
                instaBoxAuditTcs?.TrySetResult(false);
            }
        };

        // 300+ OpenCode/models.dev Provider Hub wiring
        settings.ProviderSelected += OnProviderSelected;
        settings.OpenProviderDocs.Click += (_, _) =>
        {
            if (settings.SelectedProvider is { } p && !string.IsNullOrWhiteSpace(p.Doc))
                OpenExternalUrl(p.Doc);
        };
        settings.ClearProviderKey.Click += (_, _) =>
        {
            if (settings.SelectedProvider is not { } p) return;
            SecretStore.Delete(p.SecretKeyName);
            settings.ProviderApiKey.Clear();
            settings.ShowProviderDetail(p, settings.ProviderModelBox.Text, settings.ProviderBaseUrl.Text);
            settings.ProviderTestStatus.Text = $"Saved key for {p.Name} cleared.";
        };
        settings.SaveConnectProvider.Click += SaveAndConnectSelectedProvider;
        settings.TestProviderButton.Click += TestSelectedProviderAsync;
        settings.SyncCatalog.Click += SyncProviderCatalogAsync;
        settings.DiagnosticsRequested += RefreshDiagnostics;
        settings.DiagnosticActionClicked += HandleDiagnosticAction;

        // Restore saved Gemini & InstaBox keys safely without triggering persistence writeback
        string savedGeminiKey = SecretStore.Load("GeminiApiKey");
        if (savedGeminiKey.Length > 0) settings.LoadSavedGeminiKey(savedGeminiKey);
        settings.GeminiKey.PasswordChanged += (_, _) =>
        {
            if (settings.SuppressKeyPersistence) return;
            SecretStore.Save("GeminiApiKey", settings.GeminiKey.Password);
        };
        string savedInstaBoxKey = SecretStore.Load("InstaBoxApiKey");
        if (savedInstaBoxKey.Length > 0) settings.LoadSavedInstaBoxKey(savedInstaBoxKey);
        settings.InstaBoxKey.PasswordChanged += (_, _) =>
        {
            if (settings.SuppressKeyPersistence) return;
            SecretStore.Save("InstaBoxApiKey", settings.InstaBoxKey.Password);
        };
        string savedInstaBoxToken = SecretStore.Load("InstaBoxServerToken");
        if (savedInstaBoxToken.Length > 0) settings.LoadSavedInstaBoxServerToken(savedInstaBoxToken);
        settings.InstaBoxServerToken.PasswordChanged += (_, _) =>
        {
            if (settings.SuppressKeyPersistence) return;
            SecretStore.Save("InstaBoxServerToken", settings.InstaBoxServerToken.Password);
        };

        RestoreLastModel();
        LocalWhisperAsr.WarmLoadInBackground(settings.WhisperModelTier.SelectedIndex);
        RefreshDiagnostics();
        ApplyCustomizationToBarAndHud();
    }

    private void ApplyCustomizationToBarAndHud()
    {
        int iconColor = settings.SelectedIconColor;
        int topperStyle = settings.SelectedBarTopper;
        int lang = settings.SelectedAppLanguage;

        BarIconBadge.Background = IconColorPalette.GetBrush(iconColor);
        var topper = BarTopperFactory.Build(topperStyle, scale: 1.0);
        BarTopperHost.Content = topper;
        BarTopperRow.Visibility = topper != null ? Visibility.Visible : Visibility.Collapsed;

        Live.ApplyCustomization(iconColor, topperStyle);
        desktopHud.Live.ApplyCustomization(iconColor, topperStyle);

        Hint.Text = AppUiLocale.T(lang, "Ask BlinkDive or type a command…", "向 BlinkDive 提問或輸入指令…", "向 BlinkDive 提问或输入指令…");
        Confirm.Content = AppUiLocale.T(lang, "Confirm", "確認", "确认");
        InlineConfirm.Content = Confirm.Content;
        UpdateTrayIcon();
    }

    internal void RefreshDiagnostics()
    {
        var green = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(62, 207, 142));
        var amber = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(245, 158, 11));
        var red = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(239, 68, 68));
        var items = new List<DiagnosticItem>();
        int fails = 0, warns = 0;

        DiagnosticItem Make(string title, string detail, string status, string glyph, System.Windows.Media.Brush dot, string actionLabel = "", string actionId = "")
            => new(title, detail, status, glyph, dot, actionLabel, actionId,
                string.IsNullOrEmpty(actionId) ? Visibility.Collapsed : Visibility.Visible);

        // 1. Desktop Control & UI Automation
        try
        {
            var windows = FrontWindow.ListWindows();
            bool elevated = false;
            try
            {
                using var id = System.Security.Principal.WindowsIdentity.GetCurrent();
                elevated = new System.Security.Principal.WindowsPrincipal(id).IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
            }
            catch (Exception) { }
            items.Add(Make(
                "Desktop control & UI Automation",
                elevated
                    ? $"Running elevated · {windows.Count} external windows visible (can control admin windows too)."
                    : $"Active · {windows.Count} external windows visible. Note: Windows UIPI blocks clicking Administrator-elevated windows.",
                "Ready", "\uE7F4", green));
        }
        catch (Exception err)
        {
            fails++;
            items.Add(Make("Desktop control & UI Automation", $"Window enumeration failed: {err.Message}", "Error", "\uE7F4", red));
        }

        // 2. Local OCR Engine
        try
        {
            var langs = Windows.Media.Ocr.OcrEngine.AvailableRecognizerLanguages;
            if (langs.Count > 0)
            {
                string tags = string.Join(", ", langs.Take(4).Select(l => l.LanguageTag));
                items.Add(Make("Local OCR engine", $"Installed Windows OCR packs: {tags}.", "Ready", "\uE8C1", green));
            }
            else
            {
                fails++;
                items.Add(Make("Local OCR engine", "No Windows OCR language packs detected. Install English or Chinese in Windows Language settings.", "Missing", "\uE8C1", red, "Language settings", "open_language"));
            }
        }
        catch (Exception err)
        {
            fails++;
            items.Add(Make("Local OCR engine", $"Windows OCR unavailable: {err.Message}", "Unavailable", "\uE8C1", red, "Language settings", "open_language"));
        }

        // 3. App Discovery & Launcher
        try
        {
            var apps = AppLauncher.GetAvailableAppNames();
            items.Add(Make("App discovery & OS launcher", $"Discovered {apps.Length} Start Menu & system apps (including Windows Settings URIs). Works from empty desktop.", "Ready", "\uE71D", green));
        }
        catch (Exception err)
        {
            warns++;
            items.Add(Make("App discovery & OS launcher", $"Partial discovery: {err.Message}", "Warning", "\uE71D", amber));
        }

        // 4. Global Hotkey
        if (shortcut == "Tray icon")
        {
            warns++;
            items.Add(Make("Global hotkey", "Ctrl+Alt+Space and Ctrl+Alt+B are already claimed by another app. Open BlinkDive from the system tray.", "Conflict", "\uE765", amber));
        }
        else
        {
            items.Add(Make("Global hotkey", $"Registered {shortcut} to summon BlinkDive from anywhere.", "Ready", "\uE765", green));
        }

        // 5. Microphone & Speech Recognition
        try
        {
            var neuralAsr = RemoteAsr.ResolveBestNeuralAsr(ResolveAsrUrl(), activeProviderId);
            int whisperTier = Math.Clamp(settings.WhisperModelTier.SelectedIndex, 0, LocalWhisperAsr.Models.Length - 1);
            var downloadedWhisper = LocalWhisperAsr.IsModelDownloaded(whisperTier)
                ? LocalWhisperAsr.GetSpec(whisperTier)
                : LocalWhisperAsr.FindAnyDownloadedModel();
            if (neuralAsr != null)
            {
                string detail = $"Neural speech active: {neuralAsr.Label}. Supports English, Chinese & mixed speech.";
                settings.ActiveSpeechEngineHint.Text = $"Active: {neuralAsr.Label} (English + 中文).";
                items.Add(Make("Microphone & voice dictation", detail, "Neural ASR", "\uE720", green, "Mic privacy", "open_mic"));
            }
            else if (downloadedWhisper != null)
            {
                string detail = $"Built-in offline {downloadedWhisper.DisplayName} ready. Accurate English, 繁體/簡體中文 & mixed speech.";
                settings.ActiveSpeechEngineHint.Text = $"Active: Local {downloadedWhisper.DisplayName} (offline English + 中文).";
                items.Add(Make("Microphone & voice dictation", detail, "Whisper Ready", "\uE720", green, "Mic privacy", "open_mic"));
            }
            else
            {
                string detail = "Built-in Local Whisper (English + 中文) will auto-download on first mic press, or download now in Voice & control.";
                settings.ActiveSpeechEngineHint.Text = "Built-in Local Whisper ready to download (or connect OpenAI / Groq / Gemini for cloud Whisper).";
                items.Add(Make("Microphone & voice dictation", detail, "Auto-Whisper", "\uE720", green, "Voice settings", "open_voice"));
            }
        }
        catch (Exception err)
        {
            warns++;
            items.Add(Make("Microphone & voice dictation", $"Speech check warning: {err.Message}", "Warning", "\uE720", amber, "Mic privacy", "open_mic"));
        }

        // 6. AI Model (Autonomous Multi-Step Agent)
        bool hasVision = TryResolveActiveVision(out _, out string activeVisModel);
        string tunnelTag = IsInstaBoxTunnelRunning() ? $" · Encrypted SSH tunnel (127.0.0.1:{instaBoxTunnelPort} → {instaBoxTunnelSandbox})" : "";
        if (model != null || hasVision)
        {
            string desc = model != null
                ? $"Active: {model.Name}" + (hasVision && activeProviderId != "instabox" ? $" + Vision ({activeVisModel})" : "") + tunnelTag
                : $"Vision agent connected: {activeVisModel}{tunnelTag}";
            items.Add(Make("AI model & autonomous agent", desc, "Connected", "\uE99A", green));
        }
        else
        {
            warns++;
            items.Add(Make("AI model & autonomous agent", "No AI model connected yet. Local app/URL commands work; connect ChatGPT or any of 316 providers for full autonomous control.", "Not connected", "\uE99A", amber, "Configure model", "open_models"));
        }

        // 7. DPAPI Vault & Codex CLI
        bool dpapiOk = false;
        try
        {
            const string probeKey = "DiagTempProbe";
            SecretStore.Save(probeKey, "ok");
            dpapiOk = SecretStore.Load(probeKey) == "ok";
            SecretStore.Delete(probeKey);
        }
        catch (Exception) { dpapiOk = false; }

        bool codexFound = false;
        try { _ = Codex.Locate(); codexFound = true; }
        catch (Exception) { codexFound = false; }

        if (!dpapiOk)
        {
            fails++;
            items.Add(Make("DPAPI vault & Codex CLI", "Windows DPAPI secret encryption probe failed.", "Error", "\uE72E", red));
        }
        else if (!codexFound)
        {
            warns++;
            items.Add(Make("DPAPI vault & Codex CLI", "Windows DPAPI vault is healthy. OpenAI Codex CLI not found on PATH (optional — direct ChatGPT sign-in works without it; CLI is only needed for Codex MCP).", "Optional", "\uE72E", amber, "Copy install", "copy_codex"));
        }
        else
        {
            items.Add(Make("DPAPI vault & Codex CLI", "Windows DPAPI vault healthy · Codex CLI detected on PATH.", "Ready", "\uE72E", green));
        }

        settings.SetDiagnostics(items, fails, warns);
    }

    private void HandleDiagnosticAction(string actionId)
    {
        switch (actionId)
        {
            case "open_models":
                settings.Sections.SelectedIndex = 2;
                break;
            case "open_voice":
                settings.Sections.SelectedIndex = 1;
                break;
            case "open_mic":
                OpenWindowsUri("ms-settings:privacy-microphone");
                break;
            case "open_speech":
                OpenWindowsUri("ms-settings:speech");
                break;
            case "open_language":
                OpenWindowsUri("ms-settings:regionlanguage");
                break;
            case "copy_codex":
                Clipboard.SetText("npm install -g @openai/codex");
                settings.ShowFeedback("Copied: npm install -g @openai/codex");
                break;
        }
    }

    private static void OpenWindowsUri(string uri)
    {
        try { Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true }); }
        catch (Exception) { }
    }

    private void RestoreLastModel()
    {
        // 1. Restore saved provider from Registry + DPAPI
        string savedId = Preferences.ReadString("ActiveProviderId");
        string savedModel = Preferences.ReadString("ActiveProviderModel");
        string savedUrl = Preferences.ReadString("ActiveProviderUrl");
        if (savedId == "chatgpt")
        {
            if (ChatGPTAccount.TryRestoreSaved(savedModel) is { } restoredGpt)
            {
                ConnectChatGptClient(restoredGpt, persist: false);
                return;
            }
        }
        else if (string.IsNullOrWhiteSpace(savedId))
        {
            if (ChatGPTAccount.TryRestoreSaved(savedModel) is { } restoredGpt)
            {
                ConnectChatGptClient(restoredGpt, persist: false);
                return;
            }
        }
        if (!string.IsNullOrWhiteSpace(savedId) && ProviderCatalog.Find(savedId) is { } provider)
        {
            if (provider.IsJev)
            {
                string key = ProviderCatalog.ResolveApiKey(provider, null);
                if (JevModel.ValidKey(key))
                {
                    try { Connected(new JevModel(key), provider.Id, $"{provider.Name} · single-control selector"); return; }
                    catch (InvalidOperationException) { }
                }
            }
            else if (!provider.IsChatGpt)
            {
                var proto = provider.IsAnthropic ? ProviderProtocol.Anthropic : ProviderProtocol.OpenAI;
                string endpoint = ProviderCatalog.NormalizeEndpoint(
                    string.IsNullOrWhiteSpace(savedUrl) ? provider.Api : savedUrl, proto);
                string key = ProviderCatalog.ResolveApiKey(provider, null);
                if (!string.IsNullOrWhiteSpace(endpoint) && !string.IsNullOrWhiteSpace(savedModel) &&
                    (!provider.RequiresKey || key.Length > 0))
                {
                    try
                    {
                        var client = new ChatModel(endpoint, savedModel, settings.SingleButton.IsChecked == true,
                            key.Length > 0 ? key : null, proto, $"{provider.Name} · {savedModel}");
                        Connected(client, provider.Id, $"{provider.Name} · {provider.ProtocolTag}");
                        return;
                    }
                    catch (InvalidOperationException) { }
                }
            }
        }

        // 2. Fallback: legacy saved Jev key
        string savedJevKey = SecretStore.Load("JevApiKey");
        if (JevModel.ValidKey(savedJevKey) && model == null)
        {
            try { Connected(new JevModel(savedJevKey), "typesafe-jev", "TypeSafe Jev · single-control selector"); return; }
            catch (InvalidOperationException) { SecretStore.Delete("JevApiKey"); }
        }

        // 3. Fallback: environment BLINKDIVE_CHAT_URL + BLINKDIVE_MODEL
        var envUrl = Environment.GetEnvironmentVariable("BLINKDIVE_CHAT_URL");
        var envModel = Environment.GetEnvironmentVariable("BLINKDIVE_MODEL");
        if (Uri.TryCreate(envUrl, UriKind.Absolute, out _) && !string.IsNullOrWhiteSpace(envModel) && model == null)
        {
            try
            {
                var client = new ChatModel(envUrl!, envModel!, settings.SingleButton.IsChecked == true);
                Connected(client, "custom", "Environment API");
            }
            catch (InvalidOperationException) { }
        }
    }

    private void OnProviderSelected(ProviderInfo info)
    {
        if (info.IsChatGpt)
        {
            // Direct 1-click standalone ChatGPT browser OAuth sign-in flow!
            ToggleChatGptSignIn(settings.Connect, new RoutedEventArgs());
            return;
        }
        string savedModel = Preferences.ReadString($"ProviderModel:{info.Id}");
        string savedUrl = Preferences.ReadString($"ProviderUrl:{info.Id}");
        settings.ShowProviderDetail(info, savedModel, savedUrl);
    }

    private ChatModel BuildProviderClient(ProviderInfo info, out string resolvedKey, out string normalizedEndpoint, out string modelId)
    {
        var proto = info.IsAnthropic ? ProviderProtocol.Anthropic : ProviderProtocol.OpenAI;
        string rawBase = settings.ProviderBaseUrl.Text.Trim();
        if (rawBase.Length == 0) rawBase = info.Api;
        normalizedEndpoint = ProviderCatalog.NormalizeEndpoint(rawBase, proto);
        modelId = settings.ProviderModelBox.Text.Trim();
        resolvedKey = ProviderCatalog.ResolveApiKey(info, settings.ProviderApiKey.Password);
        if (info.RequiresKey && resolvedKey.Length == 0)
            throw new InvalidOperationException($"Enter an API key for {info.Name}.");
        if (modelId.Length == 0)
            throw new InvalidOperationException("Select or enter a model ID.");
        return new ChatModel(
            normalizedEndpoint,
            modelId,
            settings.SingleButton.IsChecked == true,
            resolvedKey.Length > 0 ? resolvedKey : null,
            proto,
            $"{info.Name} · {modelId}");
    }

    private void SaveAndConnectSelectedProvider(object sender, RoutedEventArgs e)
    {
        if (settings.SelectedProvider is not { } info) return;
        try
        {
            if (info.IsJev)
            {
                string key = ProviderCatalog.ResolveApiKey(info, settings.ProviderApiKey.Password);
                if (!JevModel.ValidKey(key))
                    throw new InvalidOperationException("Enter a TypeSafe API key without spaces.");
                Cancel();
                Connected(new JevModel(key), info.Id, "TypeSafe Jev · single-control selector");
                SecretStore.Save(info.SecretKeyName, key);
                settings.SaveString("ActiveProviderId", info.Id);
                settings.SaveString("ActiveProviderModel", "jev-1.14.0");
                settings.ProviderApiKey.Clear();
                settings.ProviderTestStatus.Text = "Connected · TypeSafe Jev ready for single-control tasks.";
                Report("TypeSafe Jev connected.");
                return;
            }

            var client = BuildProviderClient(info, out string keyValue, out string endpoint, out string modelId);
            Cancel();
            if (keyValue.Length > 0 && settings.ProviderApiKey.Password.Trim().Length > 0)
                SecretStore.Save(info.SecretKeyName, keyValue);

            string rawBase = settings.ProviderBaseUrl.Text.Trim();
            settings.SaveString($"ProviderModel:{info.Id}", modelId);
            settings.SaveString($"ProviderUrl:{info.Id}", rawBase);
            settings.SaveString("ActiveProviderId", info.Id);
            settings.SaveString("ActiveProviderModel", modelId);
            settings.SaveString("ActiveProviderUrl", rawBase);

            if (settings.UseProviderForVision.IsChecked == true && !info.IsAnthropic)
            {
                settings.VisionUrl.Text = endpoint;
                settings.VisionModel.Text = modelId;
                settings.SaveString("VisionProviderId", info.Id);
            }

            Connected(client, info.Id, $"{info.Name} · {info.ProtocolTag}");
            settings.ProviderApiKey.Clear();
            settings.ShowProviderDetail(info, modelId, rawBase);
            settings.ProviderTestStatus.Text = $"Connected · {info.Name} ({modelId}) saved with DPAPI.";
            Report($"{info.Name} ({modelId}) connected.");
        }
        catch (InvalidOperationException error)
        {
            settings.ProviderTestStatus.Text = error.Message;
            Report(error.Message);
        }
    }

    private async void TestSelectedProviderAsync(object sender, RoutedEventArgs e)
    {
        if (settings.SelectedProvider is not { } info || info.IsJev) return;
        settings.TestProviderButton.IsEnabled = false;
        settings.ProviderTestStatus.Text = $"Testing {info.Name}…";
        try
        {
            using var client = BuildProviderClient(info, out _, out _, out string modelId);
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            var sw = Stopwatch.StartNew();
            string reply = await client.TestConnectionAsync(cts.Token);
            sw.Stop();
            string preview = reply.Length > 48 ? reply[..48] + "…" : reply;
            settings.ProviderTestStatus.Text = $"Verified ({sw.ElapsedMilliseconds} ms) · {modelId} replied: \"{preview}\"";
        }
        catch (OperationCanceledException)
        {
            settings.ProviderTestStatus.Text = "Connection test timed out.";
        }
        catch (Exception error)
        {
            settings.ProviderTestStatus.Text = error.Message;
        }
        finally
        {
            settings.TestProviderButton.IsEnabled = true;
        }
    }

    private async void SyncProviderCatalogAsync(object sender, RoutedEventArgs e)
    {
        settings.SyncCatalog.IsEnabled = false;
        settings.SyncCatalog.Content = "Syncing…";
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            int count = await ProviderCatalog.SyncFromModelsDevAsync(cts.Token);
            settings.RefreshProviderList();
            settings.ShowFeedback($"Synced {count} providers from models.dev.");
        }
        catch (Exception error)
        {
            settings.ShowFeedback($"Could not refresh models.dev catalog: {error.Message}");
        }
        finally
        {
            settings.SyncCatalog.Content = "Sync models.dev";
            settings.SyncCatalog.IsEnabled = true;
        }
    }

    internal void VerifyPreferencesSmoke()
    {
        settings.Show();
        try
        {
            for (int tab = 0; tab < settings.Sections.Items.Count; tab++)
            {
                settings.Sections.SelectedIndex = tab;
                settings.UpdateLayout();
            }
            settings.Sections.SelectedIndex = 0;
            settings.UpdateLayout();
            if (settings.Sections.Items.Count != 5)
                throw new InvalidOperationException($"Expected 5 settings categories, got {settings.Sections.Items.Count}.");
            if (ProviderCatalog.All.Count < 100)
                throw new InvalidOperationException($"Expected 100+ providers in catalog, got {ProviderCatalog.All.Count}.");
            if (settings.GuideMode == null || settings.ConfirmBeforeRunning == null || settings.LiveVoice == null ||
                settings.ProviderList == null || settings.ProviderSearch == null || settings.Connect == null ||
                settings.DiagnosticList == null || settings.RunDiagnosticsButton == null ||
                settings.VisionUrl == null || settings.VisionModel == null || settings.AsrUrl == null || settings.ContinuousVoice == null ||
                settings.InstaBoxKey == null || settings.InstaBoxServerToken == null || settings.InstaBoxSandbox == null || settings.InstaBoxPort == null ||
                settings.InstaBoxPairCode == null || settings.InstaBoxModelPreset == null || settings.CopyInstaBoxInstall == null ||
                settings.LoginInstaBox == null || settings.EvaluateInstaBox == null ||
                settings.InstaBoxPairBanner == null || settings.CopyInstaBoxPairCmd == null ||
                settings.InstaBoxAuditCard == null || settings.ApproveInstaBoxAudit == null || settings.CancelInstaBoxAudit == null ||
                settings.RefreshInstaBoxModels == null || settings.AddInstaBoxModelBtn == null || settings.InstaBoxAddModelBox == null ||
                settings.ToggleInstaBoxTunnel == null || settings.VerifyInstaBox == null || settings.ApplyInstaBoxLoopback == null)
                throw new InvalidOperationException("Required settings controls are missing.");
            if (settings.AddInstaBoxModelBtn.IsEnabled)
                throw new InvalidOperationException("Add model button must remain locked until InstaBox server is verified.");
            if (settings.GuideMode.IsChecked == null)
                throw new InvalidOperationException("GuideMode toggle state is invalid.");
            // Verify rapid Light -> Dark -> original theme switch never hangs or throws.
            int origTheme = settings.Theme.SelectedIndex;
            settings.Theme.SelectedIndex = 1;
            settings.ApplyThemeNowForTest();
            settings.Theme.SelectedIndex = 2;
            settings.ApplyThemeNowForTest();
            settings.Theme.SelectedIndex = origTheme;
            settings.ApplyThemeNowForTest();
        }
        finally
        {
            settings.Close();
        }
    }

    private void Connected(ModelClient client, string? providerId = null, string? subtitle = null)
    {
        ForgetAnswer();
        var previousModel = model;
        model = client;
        if (previousModel != null && previousModel != client)
            previousModel.Dispose();
        activeProviderId = providerId;
        if (client is not Codex && client is not ChatGPTAccount)
        {
            settings.Models.ItemsSource = null;
            settings.Models.Visibility = Visibility.Collapsed;
        }
        settings.UpdateActiveModel(client, providerId, subtitle);
        requestCount = unknownCount = missingCache = 0;
        inputTokens = cachedTokens = outputTokens = 0;
        client.RequestFinished += usage => Dispatcher.InvokeAsync(() =>
        {
            if (model != client) return;
            requestCount++;
            if (usage == null) unknownCount++;
            else
            {
                inputTokens += usage.Input;
                outputTokens += usage.Output;
                cachedTokens += usage.Cached ?? 0;
                if (usage.Cached == null) missingCache++;
            }
            string cached = missingCache == 0 ? $"{cachedTokens:N0} cached" : "cache data incomplete";
            settings.Usage.Visibility = Visibility.Visible;
            settings.Usage.Text = $"{requestCount} requests · {inputTokens:N0} in ({cached}) · {outputTokens:N0} out" +
                (unknownCount == 0 ? "" : $" · {unknownCount} without usage");
        });
    }

    private bool TryResolveActiveVision(out string visionUrl, out string visionModel)
    {
        visionUrl = "";
        visionModel = "";

        // 1. Explicit environment override
        string? envUrl = Environment.GetEnvironmentVariable("BLINKDIVE_VISION_URL")
            ?? Environment.GetEnvironmentVariable("BLINKDIVE_CHAT_URL");
        string? envModel = Environment.GetEnvironmentVariable("BLINKDIVE_VISION_MODEL")
            ?? Environment.GetEnvironmentVariable("BLINKDIVE_MODEL");
        if (!string.IsNullOrWhiteSpace(envUrl) && !string.IsNullOrWhiteSpace(envModel))
        {
            visionUrl = envUrl.Trim();
            visionModel = envModel.Trim();
            return true;
        }

        string? url = string.IsNullOrWhiteSpace(settings.VisionUrl.Text) ? null : settings.VisionUrl.Text.Trim();
        string? mdl = string.IsNullOrWhiteSpace(settings.VisionModel.Text) ? null : settings.VisionModel.Text.Trim();
        if (string.IsNullOrWhiteSpace(url) || string.IsNullOrWhiteSpace(mdl)) return false;

        // 2. Active model IS InstaBox GPU
        if (activeProviderId == "instabox")
        {
            visionUrl = url;
            visionModel = mdl;
            return true;
        }

        // 3. Active model explicitly enabled "Also use for Vision grounding"
        string visionProviderId = Preferences.ReadString("VisionProviderId");
        if (!string.IsNullOrWhiteSpace(activeProviderId) &&
            string.Equals(visionProviderId, activeProviderId, StringComparison.OrdinalIgnoreCase))
        {
            visionUrl = url;
            visionModel = mdl;
            return true;
        }

        // 4. Standalone Vision endpoint when no other chat provider is active
        if (model == null)
        {
            visionUrl = url;
            visionModel = mdl;
            return true;
        }

        return false;
    }

    private string? ResolveVisionUrl()
    {
        string? env = Environment.GetEnvironmentVariable("BLINKDIVE_VISION_URL")
            ?? Environment.GetEnvironmentVariable("BLINKDIVE_CHAT_URL");
        if (!string.IsNullOrWhiteSpace(env)) return env.Trim();
        return string.IsNullOrWhiteSpace(settings.VisionUrl.Text) ? null : settings.VisionUrl.Text.Trim();
    }

    private string? ResolveVisionModel()
    {
        string? env = Environment.GetEnvironmentVariable("BLINKDIVE_VISION_MODEL")
            ?? Environment.GetEnvironmentVariable("BLINKDIVE_MODEL");
        if (!string.IsNullOrWhiteSpace(env)) return env.Trim();
        return string.IsNullOrWhiteSpace(settings.VisionModel.Text) ? null : settings.VisionModel.Text.Trim();
    }

    private string? ResolveVisionApiKey()
    {
        string? env = Environment.GetEnvironmentVariable("BLINKDIVE_API_KEY");
        if (!string.IsNullOrWhiteSpace(env)) return env.Trim();
        string? visionUrl = ResolveVisionUrl();
        bool hasVisionUri = Uri.TryCreate(visionUrl, UriKind.Absolute, out var vUri);
        // Loopback endpoints (e.g. InstaBox SSH tunnel on 127.0.0.1) MUST always prefer InstaBoxServerToken
        // over any previously selected cloud VisionProviderId so we never send a foreign key into the tunnel.
        if (hasVisionUri && vUri!.IsLoopback)
        {
            string serverToken = SecretStore.Load("InstaBoxServerToken");
            if (!string.IsNullOrWhiteSpace(serverToken)) return serverToken.Trim();
            return null;
        }
        string visionProviderId = Preferences.ReadString("VisionProviderId");
        if (!string.IsNullOrWhiteSpace(visionProviderId) && ProviderCatalog.Find(visionProviderId) is { } vp)
        {
            string key = ProviderCatalog.ResolveApiKey(vp, null);
            if (key.Length > 0) return key;
        }
        if (hasVisionUri)
        {
            // Only fall back to activeProviderId when the Vision URL actually targets the same host.
            if (!string.IsNullOrWhiteSpace(activeProviderId) &&
                ProviderCatalog.Find(activeProviderId) is { } p &&
                Uri.TryCreate(p.Api, UriKind.Absolute, out var pUri) &&
                string.Equals(vUri!.Host, pUri.Host, StringComparison.OrdinalIgnoreCase))
            {
                string key = ProviderCatalog.ResolveApiKey(p, null);
                if (key.Length > 0) return key;
            }
        }
        return null;
    }

    private string? ResolveAsrUrl()
    {
        string? env = Environment.GetEnvironmentVariable("BLINKDIVE_ASR_URL");
        if (!string.IsNullOrWhiteSpace(env)) return env.Trim();
        return string.IsNullOrWhiteSpace(settings.AsrUrl.Text) ? null : settings.AsrUrl.Text.Trim();
    }

    private async void TestVisionVoiceServer(object sender, RoutedEventArgs e)
    {
        string? raw = ResolveVisionUrl() ?? ResolveAsrUrl();
        if (!Uri.TryCreate(raw, UriKind.Absolute, out var uri) ||
            (uri.Scheme != "https" && !(uri.Scheme == "http" && uri.IsLoopback)))
        {
            settings.ServerStatus.Text = "Enter an HTTPS or local loopback Vision/ASR endpoint URL first.";
            return;
        }
        settings.TestServer.IsEnabled = false;
        settings.ServerStatus.Text = "Checking server…";
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            var healthUri = new Uri(uri.GetLeftPart(UriPartial.Authority) + "/health");
            using var req = new System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Get, healthUri);
            string? bearer = uri.IsLoopback ? ResolveVisionApiKey() : null;
            if (!string.IsNullOrWhiteSpace(bearer))
                req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", bearer);
            using var resp = await ChatModel.Client.SendAsync(req, cts.Token);
            resp.EnsureSuccessStatusCode();
            using var doc = await System.Text.Json.JsonDocument.ParseAsync(await resp.Content.ReadAsStreamAsync(cts.Token), cancellationToken: cts.Token);
            var root = doc.RootElement;
            string gpu = root.TryGetProperty("gpu", out var g) ? g.GetString() ?? "GPU" : "Server";
            string vlm = root.TryGetProperty("vlm_model", out var v) ? v.GetString() ?? "" : "";
            string asr = root.TryGetProperty("asr_model", out var a) ? a.GetString() ?? "" : "";
            settings.ServerStatus.Text = $"Connected: {gpu} · {vlm} · {asr}";
        }
        catch (Exception error)
        {
            settings.ServerStatus.Text = $"Unavailable: {error.Message}";
        }
        finally
        {
            settings.TestServer.IsEnabled = true;
        }
    }

    private static void OpenExternalUrl(string url)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.Scheme != "https") return;
        try { Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true }); }
        catch (Exception) { }
    }

    private static string? FindInstaBoxCli()
    {
        string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
        foreach (string dir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            foreach (string name in new[] { "instabox.cmd", "instabox.exe", "instabox" })
            {
                string candidate = Path.Combine(dir.Trim(), name);
                if (File.Exists(candidate)) return candidate;
            }
        }
        string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        string npmCandidate = Path.Combine(appData, "npm", "instabox.cmd");
        return File.Exists(npmCandidate) ? npmCandidate : null;
    }

    private InstaBoxModelPreset SelectedInstaBoxPreset()
    {
        int idx = Math.Clamp(settings.InstaBoxModelPreset.SelectedIndex, 0, InstaBoxEvaluator.Presets.Length - 1);
        return InstaBoxEvaluator.Presets[idx];
    }

    private void UpdateInstaBoxModelEstimate()
    {
        var p = SelectedInstaBoxPreset();
        settings.InstaBoxModelEstimate.Text =
            $"Est. VRAM: {p.VramLabel} · Download: ~{p.DiskGb:0.#} GB · Speed: {p.LatencyOn5090} on RTX 5090 · Min GPU VRAM: {p.RequiredVramGb:0} GB";
    }

    private string ResolveInstaBoxApiKey()
    {
        string key = settings.InstaBoxKey.Password.Trim();
        if (key.Length == 0) key = SecretStore.Load("InstaBoxApiKey");
        if (key.Length == 0) key = Environment.GetEnvironmentVariable("INSTABOX_API_KEY")?.Trim() ?? "";
        return key;
    }

    private async Task<bool> RefreshInstaBoxAuthBadgeAsync()
    {
        if (FindInstaBoxCli() == null)
        {
            settings.InstaBoxAuthBadge.Text = "InstaBox CLI not found. Run: npm install -g instabox";
            settings.InstaBoxAuthBadge.Foreground = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(245, 158, 11));
            return false;
        }
        try
        {
            string key = ResolveInstaBoxApiKey();
            var (exit, stdout, _) = await RunInstaBoxCliAsync(["whoami", "--json"], key, timeoutSeconds: 10);
            if (exit == 0)
            {
                string label = key.Length > 0 ? "DPAPI API Key" : "Signed in";
                try
                {
                    using var doc = System.Text.Json.JsonDocument.Parse(stdout);
                    if (doc.RootElement.TryGetProperty("email", out var em) && em.ValueKind == System.Text.Json.JsonValueKind.String)
                        label = $"{label} · {em.GetString()}";
                    else if (doc.RootElement.TryGetProperty("name", out var nm) && nm.ValueKind == System.Text.Json.JsonValueKind.String)
                        label = $"{label} · {nm.GetString()}";
                }
                catch (Exception) { }
                settings.InstaBoxAuthBadge.Text = $"✓ {label} — click Pair & connect below to get your pairing code.";
                settings.InstaBoxAuthBadge.Foreground = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(62, 207, 142));
                settings.LoginInstaBox.Content = "Re-login";
                return true;
            }
        }
        catch (Exception) { }
        settings.InstaBoxAuthBadge.Text = "Not signed in yet · Click Sign in to InstaBox (or paste an ibk_ API key).";
        settings.InstaBoxAuthBadge.Foreground = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(245, 158, 11));
        settings.LoginInstaBox.Content = "Sign in to InstaBox";
        return false;
    }

    private async void LoginInstaBoxGuided(object sender, RoutedEventArgs e)
    {
        string? cli = FindInstaBoxCli();
        if (cli == null)
        {
            settings.InstaBoxAuthBadge.Text = "InstaBox CLI not found. Run: npm install -g instabox";
            settings.InstaBoxStatus.Text = "Install InstaBox CLI first (npm install -g instabox), or paste an ibk_ API key above.";
            return;
        }
        settings.LoginInstaBox.IsEnabled = false;
        try
        {
            // Check first so already-signed-in users aren't confused by an extra login terminal.
            if (await RefreshInstaBoxAuthBadgeAsync())
            {
                var reLogin = MessageBox.Show(
                    settings,
                    "Your PC is already signed in to InstaBox.\n\n" +
                    "To get your device pairing code (blinkdive pair - XXXX-XXXX), just click 'Pair & connect' below!\n\n" +
                    "Do you want to open the official `instabox login` terminal to sign in again / switch accounts?",
                    "InstaBox Already Signed In",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Information);
                if (reLogin != MessageBoxResult.Yes)
                {
                    settings.InstaBoxStatus.Text = "Already signed in! Click 'Pair & connect' below to generate `blinkdive pair - XXXX-XXXX`.";
                    return;
                }
            }

            // Launches a visible terminal running the official device-code browser sign-in flow.
            var psi = new ProcessStartInfo("cmd.exe")
            {
                UseShellExecute = true,
                Arguments = $"/k \"\"{cli}\" login\""
            };
            Process.Start(psi);
            settings.InstaBoxAuthBadge.Text = "Complete browser sign-in in the terminal window — checking automatically…";
            settings.InstaBoxStatus.Text = "Started official `instabox login`. After approving in your browser, this badge updates automatically.";

            // Auto-poll whoami so the UI flips to green the moment sign-in completes.
            for (int i = 0; i < 60; i++)
            {
                await Task.Delay(2000);
                if (!settings.IsVisible) break;
                if (await RefreshInstaBoxAuthBadgeAsync())
                {
                    settings.InstaBoxStatus.Text = "Signed in! Click 'Pair & connect' below to generate `blinkdive pair - XXXX-XXXX`.";
                    break;
                }
            }
        }
        catch (Exception err)
        {
            settings.InstaBoxStatus.Text = $"Could not launch login terminal: {err.Message}";
        }
        finally
        {
            settings.LoginInstaBox.IsEnabled = true;
        }
    }

    private async Task<(int ExitCode, string Stdout, string Stderr)> RunInstaBoxCliAsync(string[] args, string apiKey, int timeoutSeconds = 15)
    {
        string cli = FindInstaBoxCli() ?? throw new InvalidOperationException("InstaBox CLI not found. Install with: npm install -g instabox");
        var info = new ProcessStartInfo(cli)
        {
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true
        };
        foreach (string a in args) info.ArgumentList.Add(a);
        if (apiKey.Length > 0) info.EnvironmentVariables["INSTABOX_API_KEY"] = apiKey;

        using var proc = Process.Start(info) ?? throw new InvalidOperationException("Could not start InstaBox CLI.");
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(timeoutSeconds));
        var stdoutTask = proc.StandardOutput.ReadToEndAsync(cts.Token);
        var stderrTask = proc.StandardError.ReadToEndAsync(cts.Token);
        await Task.WhenAll(stdoutTask, stderrTask);
        await proc.WaitForExitAsync(cts.Token);
        return (proc.ExitCode, stdoutTask.Result, stderrTask.Result);
    }

    private void ApplyEvaluationUi(MachineEvaluation eval)
    {
        var emerald = System.Windows.Media.Color.FromRgb(62, 207, 142);
        var amber = System.Windows.Media.Color.FromRgb(245, 158, 11);
        var rose = System.Windows.Media.Color.FromRgb(248, 113, 113);
        var accent = eval.CanRunAnyModel ? (eval.RecommendedTier == "asr-only" ? amber : emerald) : rose;

        settings.InstaBoxEvalTitle.Text = eval.Headline;
        settings.InstaBoxEvalTitle.Foreground = new System.Windows.Media.SolidColorBrush(accent);
        settings.InstaBoxEvalBox.BorderBrush = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromArgb(120, accent.R, accent.G, accent.B));
        settings.InstaBoxModelEstimate.Text = eval.Detail;

        if (eval.CanRunAnyModel)
        {
            int recIdx = Array.FindIndex(InstaBoxEvaluator.Presets, p => p.Tier == eval.RecommendedTier);
            if (recIdx >= 0) settings.InstaBoxModelPreset.SelectedIndex = recIdx;
        }
    }

    private async void EvaluateInstaBoxAsync(object sender, RoutedEventArgs e)
    {
        string sandbox = settings.InstaBoxSandbox.Text.Trim();
        if (string.IsNullOrWhiteSpace(sandbox) ||
            !System.Text.RegularExpressions.Regex.IsMatch(sandbox, @"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"))
        {
            settings.InstaBoxStatus.Text = "Enter a valid sandbox name (e.g. my-gpu-sandbox) before evaluating.";
            return;
        }
        string key = ResolveInstaBoxApiKey();
        settings.EvaluateInstaBox.IsEnabled = false;
        settings.InstaBoxStatus.Text = $"Evaluating hardware specs for {sandbox}…";
        try
        {
            var (exit, stdout, _) = await RunInstaBoxCliAsync(["get", sandbox, "--json"], key);
            if (exit == 3)
            {
                settings.InstaBoxAuthBadge.Text = "Not signed in · Click Sign in to InstaBox or paste an ibk_ API key.";
                settings.InstaBoxStatus.Text = "Authentication required (exit 3). Sign in or enter your InstaBox API key first.";
                return;
            }
            if (exit != 0)
            {
                settings.InstaBoxStatus.Text = $"Could not read sandbox '{sandbox}' (exit {exit}).";
                return;
            }
            var specs = InstaBoxEvaluator.ParseMachineJson(stdout)
                ?? throw new InvalidOperationException("Unexpected JSON response from instabox get.");
            var eval = InstaBoxEvaluator.Evaluate(specs);
            ApplyEvaluationUi(eval);
            settings.InstaBoxStatus.Text = eval.CanRunAnyModel
                ? $"Evaluation complete · '{sandbox}' is {specs.State}. Ready to install/pair {eval.RecommendedTier}."
                : $"Machine unavailable · '{sandbox}' does not meet minimum GPU/VRAM requirements.";
        }
        catch (Exception err)
        {
            settings.InstaBoxStatus.Text = $"Evaluation failed: {err.Message}";
        }
        finally
        {
            settings.EvaluateInstaBox.IsEnabled = true;
        }
    }

    private void CopyInstaBoxInstallCommand(object sender, RoutedEventArgs e)
    {
        var p = SelectedInstaBoxPreset();
        string sandbox = settings.InstaBoxSandbox.Text.Trim();
        if (sandbox.Length == 0) sandbox = "<sandbox-name>";
        int port = int.TryParse(settings.InstaBoxPort.Text.Trim(), out int parsedPort) && parsedPort is >= 1 and <= 65535
            ? parsedPort : 8000;
        string cmd =
            $"instabox push {sandbox} ./scripts/gpu-server /data/blinkdive-ai/src && " +
            $"instabox exec {sandbox} -- 'bash /data/blinkdive-ai/src/install-instabox.sh {p.Tier} {port}'";
        Clipboard.SetText(cmd);
        settings.InstaBoxStatus.Text = $"Copied install command for {p.Tier} (see docs/INSTABOX_REMOTE_SETUP.md for full guide).";
    }

    private bool IsInstaBoxTunnelRunning()
    {
        try { return instaBoxTunnel is { HasExited: false }; }
        catch (Exception) { return false; }
    }

    private void ActivateInstaBoxModel(
        int port,
        string vlmModel,
        string gpu,
        string sandbox,
        string? bearer,
        IReadOnlyList<string>? availableModels = null)
    {
        if (string.IsNullOrWhiteSpace(vlmModel)) return;
        string endpoint = $"http://127.0.0.1:{port}/v1/chat/completions";
        var client = new ChatModel(
            endpoint,
            vlmModel,
            singleButton: false,
            apiKey: string.IsNullOrWhiteSpace(bearer) ? null : bearer.Trim(),
            protocol: ProviderProtocol.OpenAI,
            displayName: $"InstaBox · {vlmModel}");

        Connected(client, "instabox", $"Encrypted SSH tunnel · {gpu} ({sandbox}) · Vision + ASR");
        settings.SaveString("ActiveProviderId", "instabox");
        settings.SaveString("ActiveProviderModel", vlmModel);
        settings.SaveString("VisionProviderId", "instabox");
        settings.VisionUrl.Text = endpoint;
        settings.VisionModel.Text = vlmModel;

        var list = (availableModels ?? [vlmModel])
            .Where(m => !string.IsNullOrWhiteSpace(m))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        if (!list.Contains(vlmModel, StringComparer.OrdinalIgnoreCase))
            list.Insert(0, vlmModel);

        settings.Models.ItemsSource = list;
        settings.Models.SelectedItem = vlmModel;
        settings.Models.Visibility = Visibility.Visible;
        settings.InstaBoxQuickSummary.Text = $"Active · {gpu} ({sandbox}) · {vlmModel}";
        settings.ToggleInstaBox.Content = settings.InstaBoxDetails.Visibility == Visibility.Visible ? "Hide" : "Manage";
    }

    private void OnUseInstaBoxModelRequested(string modelId)
    {
        if (!instaBoxVerified || instaBoxTunnelPort is not { } port || string.IsNullOrWhiteSpace(modelId)) return;
        var existing = (settings.InstaBoxModelList.ItemsSource as IEnumerable<InstaBoxModelRow>)?
            .Where(r => !r.RoleLabel.Equals("ASR", StringComparison.OrdinalIgnoreCase) && !r.RoleLabel.StartsWith("Install", StringComparison.OrdinalIgnoreCase))
            .Select(r => r.Name)
            .ToList();
        ActivateInstaBoxModel(
            port,
            modelId,
            instaBoxTunnelGpu ?? "GPU",
            instaBoxTunnelSandbox ?? settings.InstaBoxSandbox.Text.Trim(),
            ResolveVisionApiKey(),
            existing);
        settings.InstaBoxStatus.Text = $"Active model switched to InstaBox · {modelId}.";
        RefreshDiagnostics();
    }

    private void SetInstaBoxModelsUnlocked(bool unlocked)
    {
        instaBoxVerified = unlocked;
        settings.RefreshInstaBoxModels.IsEnabled = unlocked;
        settings.AddInstaBoxModelBtn.IsEnabled = unlocked;
        settings.InstaBoxAddModelBox.IsEnabled = unlocked;
        if (unlocked)
        {
            settings.InstaBoxModelsCard.BorderBrush = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromArgb(110, 62, 207, 142));
        }
        else
        {
            settings.InstaBoxModelsCard.SetResourceReference(System.Windows.Controls.Border.BorderBrushProperty, "Outline");
            settings.InstaBoxModelList.ItemsSource = null;
            settings.InstaBoxModelsHint.Text = "Locked — connect & verify your InstaBox server first to inspect or add models.";
            settings.InstaBoxPairBanner.Visibility = Visibility.Collapsed;
            settings.InstaBoxAuditCard.Visibility = Visibility.Collapsed;
            instaBoxAuditTcs?.TrySetResult(false);
            instaBoxAuditTcs = null;
        }
    }

    internal static string GeneratePairingCode()
    {
        const string alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
        Span<char> chars = stackalloc char[9];
        for (int i = 0; i < 4; i++)
            chars[i] = alphabet[System.Security.Cryptography.RandomNumberGenerator.GetInt32(alphabet.Length)];
        chars[4] = '-';
        for (int i = 5; i < 9; i++)
            chars[i] = alphabet[System.Security.Cryptography.RandomNumberGenerator.GetInt32(alphabet.Length)];
        return new string(chars);
    }

    private async Task RefreshInstaBoxModelsAsync(string? bearerOverride = null)
    {
        if (!instaBoxVerified || instaBoxTunnelPort is not { } port)
        {
            settings.InstaBoxModelsHint.Text = "Locked — connect & verify your InstaBox server first.";
            return;
        }
        settings.RefreshInstaBoxModels.IsEnabled = false;
        settings.InstaBoxModelsHint.Text = "Checking installed models on InstaBox…";
        try
        {
            string? bearer = !string.IsNullOrWhiteSpace(bearerOverride) ? bearerOverride : ResolveVisionApiKey();
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            using var req = new System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Get, $"http://127.0.0.1:{port}/models/list");
            if (!string.IsNullOrWhiteSpace(bearer))
                req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", bearer);
            using var resp = await ChatModel.Client.SendAsync(req, cts.Token);
            var rows = new List<InstaBoxModelRow>();
            if (resp.IsSuccessStatusCode)
            {
                using var doc = await System.Text.Json.JsonDocument.ParseAsync(await resp.Content.ReadAsStreamAsync(cts.Token), cancellationToken: cts.Token);
                var root = doc.RootElement;
                double freeDisk = root.TryGetProperty("disk_free_gb", out var df) && df.TryGetDouble(out double dfd) ? dfd : 0;
                double vramAlloc = root.TryGetProperty("vram_allocated_gb", out var va) && va.TryGetDouble(out double vad) ? vad : 0;
                double vramTotal = root.TryGetProperty("vram_total_gb", out var vt) && vt.TryGetDouble(out double vtd) ? vtd : 0;
                if (root.TryGetProperty("models", out var modelsArr) && modelsArr.ValueKind == System.Text.Json.JsonValueKind.Array)
                {
                    foreach (var m in modelsArr.EnumerateArray())
                    {
                        string id = m.TryGetProperty("id", out var idp) ? idp.GetString() ?? "" : "";
                        string role = m.TryGetProperty("role", out var rp) ? rp.GetString() ?? "Model" : "Model";
                        string st = m.TryGetProperty("status", out var sp) ? sp.GetString() ?? "installed" : "installed";
                        if (id.Length > 0) rows.Add(new InstaBoxModelRow(id, role, st));
                    }
                }
                if (root.TryGetProperty("install_jobs", out var jobsObj) && jobsObj.ValueKind == System.Text.Json.JsonValueKind.Object)
                {
                    foreach (var jobProp in jobsObj.EnumerateObject())
                    {
                        string jStatus = jobProp.Value.TryGetProperty("status", out var js) ? js.GetString() ?? "queued" : "queued";
                        string jRepo = jobProp.Value.TryGetProperty("repo", out var jr) ? jr.GetString() ?? jobProp.Name : jobProp.Name;
                        if (jStatus is "queued" or "downloading" or "failed")
                            rows.Add(new InstaBoxModelRow(jRepo, $"Install ({jobProp.Name})", jStatus));
                    }
                }
                settings.InstaBoxModelsHint.Text = $"Verified · {rows.Count} model(s) · VRAM {vramAlloc:0.0}/{vramTotal:0.0} GB · Free /data: {freeDisk:0.0} GB";
            }
            else
            {
                // Graceful fallback for older server.py without /models/list
                using var hReq = new System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Get, $"http://127.0.0.1:{port}/health");
                if (!string.IsNullOrWhiteSpace(bearer))
                    hReq.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", bearer);
                using var hResp = await ChatModel.Client.SendAsync(hReq, cts.Token);
                hResp.EnsureSuccessStatusCode();
                using var hDoc = await System.Text.Json.JsonDocument.ParseAsync(await hResp.Content.ReadAsStreamAsync(cts.Token), cancellationToken: cts.Token);
                var hr = hDoc.RootElement;
                if (hr.TryGetProperty("vlm_model", out var vlm) && vlm.ValueKind == System.Text.Json.JsonValueKind.String && !string.IsNullOrWhiteSpace(vlm.GetString()))
                    rows.Add(new InstaBoxModelRow(vlm.GetString()!, "VLM", "loaded"));
                if (hr.TryGetProperty("asr_model", out var asr) && asr.ValueKind == System.Text.Json.JsonValueKind.String && !string.IsNullOrWhiteSpace(asr.GetString()))
                    rows.Add(new InstaBoxModelRow(asr.GetString()!, "ASR", "loaded"));
                settings.InstaBoxModelsHint.Text = $"Verified · {rows.Count} active model(s) (update server.py via install-instabox.sh to inspect cached models & install new ones).";
            }
            settings.InstaBoxModelList.ItemsSource = rows;
            if (activeProviderId == "instabox" && rows.Count > 0)
            {
                var vlmChoices = rows
                    .Where(r => !r.RoleLabel.Equals("ASR", StringComparison.OrdinalIgnoreCase) && !r.RoleLabel.StartsWith("Install", StringComparison.OrdinalIgnoreCase))
                    .Select(r => r.Name)
                    .Distinct(StringComparer.OrdinalIgnoreCase)
                    .ToList();
                if (vlmChoices.Count > 0)
                {
                    string current = settings.VisionModel.Text.Trim();
                    if (!vlmChoices.Contains(current, StringComparer.OrdinalIgnoreCase) && current.Length > 0)
                        vlmChoices.Insert(0, current);
                    settings.Models.ItemsSource = vlmChoices;
                    settings.Models.SelectedItem = current.Length > 0 ? current : vlmChoices[0];
                    settings.Models.Visibility = Visibility.Visible;
                }
            }
        }
        catch (Exception err)
        {
            settings.InstaBoxModelsHint.Text = $"Could not fetch models: {err.Message}";
        }
        finally
        {
            settings.RefreshInstaBoxModels.IsEnabled = instaBoxVerified;
        }
    }

    private async void AddInstaBoxModelAsync(object sender, RoutedEventArgs e)
    {
        if (!instaBoxVerified || instaBoxTunnelPort is not { } port)
        {
            settings.InstaBoxStatus.Text = "Connect & verify your InstaBox server before adding models.";
            return;
        }
        int idx = Math.Clamp(settings.InstaBoxAddModelBox.SelectedIndex, 0, InstaBoxEvaluator.Presets.Length - 1);
        var preset = InstaBoxEvaluator.Presets[idx];
        var confirm = MessageBox.Show(
            settings,
            $"Download and install '{preset.Tier}' on your InstaBox machine?\n\n" +
            $"• VLM: {(preset.Vlm.Length > 0 ? preset.Vlm : "(disabled)")}\n" +
            $"• ASR: {preset.Asr}\n" +
            $"• Est. VRAM: {preset.VramLabel}\n" +
            $"• Download: ~{preset.DiskGb:0.#} GB (saved under /data/blinkdive-ai)",
            "BlinkDive · Add Model to InstaBox",
            MessageBoxButton.YesNo,
            MessageBoxImage.Question);
        if (confirm != MessageBoxResult.Yes) return;

        settings.AddInstaBoxModelBtn.IsEnabled = false;
        settings.InstaBoxStatus.Text = $"Requesting install of {preset.Tier} on InstaBox…";
        try
        {
            string? bearer = ResolveVisionApiKey();
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            using var req = new System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Post, $"http://127.0.0.1:{port}/models/install")
            {
                Content = System.Net.Http.Json.JsonContent.Create(new { tier = preset.Tier })
            };
            if (!string.IsNullOrWhiteSpace(bearer))
                req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", bearer);
            using var resp = await ChatModel.Client.SendAsync(req, cts.Token);
            if (resp.StatusCode == HttpStatusCode.NotFound)
            {
                settings.InstaBoxStatus.Text = "Update server.py via install-instabox.sh first to enable one-click Add model.";
                return;
            }
            if (!resp.IsSuccessStatusCode)
                throw new InvalidOperationException($"Model install request failed (HTTP {(int)resp.StatusCode}).");
            settings.InstaBoxStatus.Text = $"Download queued for {preset.Tier} under /data/blinkdive-ai. Click Check models to refresh status.";
            await RefreshInstaBoxModelsAsync();
        }
        catch (Exception err)
        {
            settings.InstaBoxStatus.Text = $"Could not add model: {err.Message}";
        }
        finally
        {
            settings.AddInstaBoxModelBtn.IsEnabled = instaBoxVerified;
        }
    }

    internal void StopInstaBoxTunnel()
    {
        var proc = instaBoxTunnel;
        instaBoxTunnel = null;
        instaBoxTunnelPort = null;
        instaBoxTunnelSandbox = null;
        instaBoxTunnelGpu = null;
        if (proc != null)
        {
            try
            {
                if (!proc.HasExited)
                    proc.Kill(entireProcessTree: true);
            }
            catch (Exception) { }
            finally
            {
                proc.Dispose();
            }
        }
        SetInstaBoxModelsUnlocked(false);
        if (settings.InstaBoxQuickSummary != null)
            settings.InstaBoxQuickSummary.Text = "Encrypted SSH tunnel to your cloud GPU (RTX 5090 / Vision + ASR).";
        if (settings.ToggleInstaBox != null && settings.InstaBoxDetails.Visibility != Visibility.Visible)
            settings.ToggleInstaBox.Content = "Connect";
        if (settings.ToggleInstaBoxTunnel != null)
            settings.ToggleInstaBoxTunnel.Content = "Pair & connect";
    }

    private async void ToggleInstaBoxTunnelAsync(object sender, RoutedEventArgs e)
    {
        if (IsInstaBoxTunnelRunning())
        {
            StopInstaBoxTunnel();
            settings.InstaBoxStatus.Text = "Encrypted SSH tunnel closed.";
            RefreshDiagnostics();
            return;
        }

        string? cli = FindInstaBoxCli();
        if (cli == null)
        {
            settings.InstaBoxStatus.Text = "InstaBox CLI not found. Install with: npm install -g instabox";
            return;
        }
        string sandbox = settings.InstaBoxSandbox.Text.Trim();
        if (string.IsNullOrWhiteSpace(sandbox) ||
            !System.Text.RegularExpressions.Regex.IsMatch(sandbox, @"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"))
        {
            settings.InstaBoxStatus.Text = "Enter a valid sandbox name (e.g. my-gpu-sandbox; letters, digits, '.', '_' or '-').";
            return;
        }
        if (!int.TryParse(settings.InstaBoxPort.Text.Trim(), out int port) || port is < 1 or > 65535)
        {
            settings.InstaBoxStatus.Text = "Enter a valid port (1–65535).";
            return;
        }

        string key = ResolveInstaBoxApiKey();

        settings.ToggleInstaBoxTunnel.IsEnabled = false;
        Process? proc = null;
        try
        {
            // Gate 1/5: Mandatory InstaBox Account Login OR DPAPI API Key verification
            settings.InstaBoxStatus.Text = "Audit 1/5 · Verifying InstaBox account / API key authentication…";
            var (whoExit, whoOut, _) = await RunInstaBoxCliAsync(["whoami", "--json"], key, timeoutSeconds: 12);
            if (whoExit != 0)
            {
                settings.InstaBoxAuthBadge.Text = "Not signed in · Click 'Sign in to InstaBox' or paste an ibk_ API key first.";
                throw new InvalidOperationException("Step 1 required: Please sign in with 'Sign in to InstaBox' (or enter your ibk_ API key) before pairing.");
            }
            string authSummary = key.Length > 0 ? "DPAPI API Key" : "Signed-in Account";
            try
            {
                using var whoDoc = System.Text.Json.JsonDocument.Parse(whoOut);
                if (whoDoc.RootElement.TryGetProperty("email", out var em) && em.ValueKind == System.Text.Json.JsonValueKind.String)
                    authSummary = $"{authSummary} ({em.GetString()})";
                else if (whoDoc.RootElement.TryGetProperty("plan", out var pl) && pl.ValueKind == System.Text.Json.JsonValueKind.String)
                    authSummary = $"{authSummary} · {pl.GetString()}";
            }
            catch (Exception) { }
            settings.InstaBoxAuthBadge.Text = $"✓ Authenticated via {authSummary}";

            // Gate 2/5: Sandbox spec inspection & built-in GPU performance evaluation
            settings.InstaBoxStatus.Text = $"Audit 2/5 · Evaluating hardware capability of {sandbox}…";
            var (getExit, getOut, _) = await RunInstaBoxCliAsync(["get", sandbox, "--json"], key, timeoutSeconds: 12);
            if (getExit != 0)
                throw new InvalidOperationException($"Sandbox '{sandbox}' could not be read (exit {getExit}). Verify the sandbox name and permissions.");
            MachineSpecs? specs = InstaBoxEvaluator.ParseMachineJson(getOut);
            if (specs != null)
            {
                var eval = InstaBoxEvaluator.Evaluate(specs);
                ApplyEvaluationUi(eval);
                if (!eval.CanRunAnyModel)
                    throw new InvalidOperationException($"This machine cannot run BlinkDive GPU models: {eval.Detail}");
            }

            // Gate 3/5: Encrypted SSH tunnel bound strictly to 127.0.0.1
            settings.InstaBoxStatus.Text = $"Audit 3/5 · Opening encrypted SSH tunnel to {sandbox}:{port} (127.0.0.1 only)…";
            var info = new ProcessStartInfo(cli)
            {
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            info.ArgumentList.Add("port-forward");
            info.ArgumentList.Add(sandbox);
            info.ArgumentList.Add($"{port}:{port}");
            if (key.Length > 0) info.EnvironmentVariables["INSTABOX_API_KEY"] = key;

            proc = Process.Start(info) ?? throw new InvalidOperationException("Could not start instabox port-forward.");
            var stderrBuffer = new System.Text.StringBuilder();
            proc.ErrorDataReceived += (_, ev) =>
            {
                if (!string.IsNullOrWhiteSpace(ev.Data) && stderrBuffer.Length < 400)
                    stderrBuffer.AppendLine(ev.Data);
            };
            proc.BeginOutputReadLine();
            proc.BeginErrorReadLine();

            instaBoxTunnel = proc;
            instaBoxTunnelPort = port;
            instaBoxTunnelSandbox = sandbox;

            string? bearer = settings.InstaBoxServerToken.Password.Trim();
            if (string.IsNullOrWhiteSpace(bearer)) bearer = SecretStore.Load("InstaBoxServerToken");
            if (string.IsNullOrWhiteSpace(bearer)) bearer = Environment.GetEnvironmentVariable("BLINKDIVE_API_KEY")?.Trim();

            var healthUri = new Uri($"http://127.0.0.1:{port}/health");
            var pairInfoUri = new Uri($"http://127.0.0.1:{port}/pair/info");
            var pairVerifyUri = new Uri($"http://127.0.0.1:{port}/pair/verify");
            string gpu = "GPU";
            double vramTotal = 0;
            string vlm = "";
            string asr = "";
            string fingerprint = "(legacy server — rerun install-instabox.sh for SHA-256 fingerprint)";
            bool requiresAuth = false;
            bool pairingActive = false;
            bool healthy = false;
            var sw = Stopwatch.StartNew();
            while (sw.Elapsed < TimeSpan.FromSeconds(16))
            {
                if (proc.HasExited)
                {
                    string errText = stderrBuffer.ToString().Trim();
                    throw new InvalidOperationException(errText.Length > 0
                        ? $"Tunnel exited early: {errText}"
                        : $"Tunnel exited (code {proc.ExitCode}). Check sandbox state & sign-in.");
                }
                try
                {
                    using var probeCts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
                    using var req = new System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Get, healthUri);
                    if (!string.IsNullOrWhiteSpace(bearer))
                        req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", bearer);
                    using var resp = await ChatModel.Client.SendAsync(req, probeCts.Token);
                    if (resp.IsSuccessStatusCode)
                    {
                        using var doc = await System.Text.Json.JsonDocument.ParseAsync(await resp.Content.ReadAsStreamAsync(probeCts.Token), cancellationToken: probeCts.Token);
                        var root = doc.RootElement;
                        gpu = root.TryGetProperty("gpu", out var g) ? g.GetString() ?? "GPU" : "GPU";
                        vramTotal = root.TryGetProperty("vram_total_gb", out var vt) && vt.TryGetDouble(out double vtd) ? vtd : 0;
                        vlm = root.TryGetProperty("vlm_model", out var v) ? v.GetString() ?? "" : "";
                        asr = root.TryGetProperty("asr_model", out var a) ? a.GetString() ?? "" : "";
                        healthy = true;
                        break;
                    }
                }
                catch (Exception) { }
                await Task.Delay(450);
            }

            if (!healthy)
                throw new InvalidOperationException("Tunnel opened, but /health did not respond on 127.0.0.1:" + port + ". Verify the model server is running inside the sandbox.");

            // Gate 4/5: Fetch server pairing metadata & SHA-256 fingerprint (when running updated server.py)
            settings.InstaBoxStatus.Text = "Audit 4/5 · Verifying server fingerprint, bearer token & pairing code…";
            try
            {
                using var infoCts = new CancellationTokenSource(TimeSpan.FromSeconds(4));
                using var infoResp = await ChatModel.Client.GetAsync(pairInfoUri, infoCts.Token);
                if (infoResp.IsSuccessStatusCode)
                {
                    using var infoDoc = await System.Text.Json.JsonDocument.ParseAsync(await infoResp.Content.ReadAsStreamAsync(infoCts.Token), cancellationToken: infoCts.Token);
                    var ir = infoDoc.RootElement;
                    if (ir.TryGetProperty("fingerprint_sha256", out var fp) && fp.ValueKind == System.Text.Json.JsonValueKind.String)
                        fingerprint = fp.GetString() ?? fingerprint;
                    requiresAuth = ir.TryGetProperty("requires_auth", out var ra) && ra.ValueKind == System.Text.Json.JsonValueKind.True;
                    pairingActive = ir.TryGetProperty("pairing_active", out var pa) && pa.ValueKind == System.Text.Json.JsonValueKind.True;
                }
            }
            catch (Exception) { }

            string pairCode = settings.InstaBoxPairCode.Text.Trim();
            string? issuedToken = null;
            if (requiresAuth && string.IsNullOrWhiteSpace(bearer))
            {
                // Prefer reverse device-code flow (`blinkdive pair - XXXX-XXXX` confirmed with double Y on InstaBox)
                if (pairCode.Length == 0)
                {
                    string generatedCode = GeneratePairingCode();
                    var pairReqUri = new Uri($"http://127.0.0.1:{port}/pair/request");
                    using var prCts = new CancellationTokenSource(TimeSpan.FromSeconds(8));
                    using var prResp = await ChatModel.Client.PostAsync(
                        pairReqUri,
                        System.Net.Http.Json.JsonContent.Create(new { client_name = Environment.MachineName, code = generatedCode }),
                        prCts.Token);
                    if (!prResp.IsSuccessStatusCode)
                        throw new InvalidOperationException("Server requires pairing authorization. Run install-instabox.sh on InstaBox or enter a 6-digit pairing code.");
                    using var prDoc = await System.Text.Json.JsonDocument.ParseAsync(await prResp.Content.ReadAsStreamAsync(prCts.Token), cancellationToken: prCts.Token);
                    string sessionId = prDoc.RootElement.GetProperty("session_id").GetString() ?? "";
                    string displayCmd = prDoc.RootElement.TryGetProperty("command", out var cmdP)
                        ? cmdP.GetString() ?? $"blinkdive pair - {generatedCode}"
                        : $"blinkdive pair - {generatedCode}";

                    settings.InstaBoxPairCommandText.Text = displayCmd;
                    settings.InstaBoxPairBanner.Visibility = Visibility.Visible;
                    settings.InstaBoxPairBanner.BringIntoView();
                    settings.InstaBoxStatus.Text = $"Waiting for approval on InstaBox: run `{displayCmd}` and enter Y twice (auto-cancels on any other input).";

                    var pollSw = Stopwatch.StartNew();
                    var statusUri = new Uri($"http://127.0.0.1:{port}/pair/status/{Uri.EscapeDataString(sessionId)}");
                    while (pollSw.Elapsed < TimeSpan.FromMinutes(3))
                    {
                        await Task.Delay(1200);
                        if (proc.HasExited)
                            throw new InvalidOperationException("SSH tunnel closed while waiting for InstaBox approval.");
                        using var stCts = new CancellationTokenSource(TimeSpan.FromSeconds(4));
                        using var stResp = await ChatModel.Client.GetAsync(statusUri, stCts.Token);
                        if (!stResp.IsSuccessStatusCode) continue;
                        using var stDoc = await System.Text.Json.JsonDocument.ParseAsync(await stResp.Content.ReadAsStreamAsync(stCts.Token), cancellationToken: stCts.Token);
                        var sr = stDoc.RootElement;
                        string status = sr.TryGetProperty("status", out var stProp) ? stProp.GetString() ?? "pending" : "pending";
                        if (status == "approved")
                        {
                            issuedToken = sr.TryGetProperty("session_token", out var tokProp) ? tokProp.GetString() : null;
                            if (sr.TryGetProperty("server_fingerprint", out var sfpProp) && sfpProp.ValueKind == System.Text.Json.JsonValueKind.String)
                                fingerprint = sfpProp.GetString() ?? fingerprint;
                            break;
                        }
                        if (status is "cancelled" or "expired")
                        {
                            settings.InstaBoxPairBanner.Visibility = Visibility.Collapsed;
                            throw new InvalidOperationException($"Pairing {status} on InstaBox.");
                        }
                    }
                    settings.InstaBoxPairBanner.Visibility = Visibility.Collapsed;
                    if (string.IsNullOrWhiteSpace(issuedToken))
                        throw new InvalidOperationException("Pairing timed out waiting for `blinkdive pair` confirmation on InstaBox.");
                }
                else
                {
                    if (!pairingActive)
                        throw new InvalidOperationException("Server requires pairing token auth, but no active 6-digit code is available. Clear the code box to use `blinkdive pair - XXXX-XXXX`.");
                    if (pairCode.Length != 6 || !pairCode.All(char.IsDigit))
                        throw new InvalidOperationException("Enter the 6-digit one-time pairing code, or leave it blank to use `blinkdive pair - XXXX-XXXX`.");

                    using var verifyCts = new CancellationTokenSource(TimeSpan.FromSeconds(6));
                    var verifyContent = System.Net.Http.Json.JsonContent.Create(new { code = pairCode, client_name = Environment.MachineName });
                    using var verifyResp = await ChatModel.Client.PostAsync(pairVerifyUri, verifyContent, verifyCts.Token);
                    if (!verifyResp.IsSuccessStatusCode)
                        throw new InvalidOperationException($"Pairing code verification failed (HTTP {(int)verifyResp.StatusCode}). Check the 6-digit code printed on InstaBox.");
                    using var vDoc = await System.Text.Json.JsonDocument.ParseAsync(await verifyResp.Content.ReadAsStreamAsync(verifyCts.Token), cancellationToken: verifyCts.Token);
                    var vr = vDoc.RootElement;
                    issuedToken = vr.TryGetProperty("session_token", out var st) ? st.GetString() : null;
                    if (vr.TryGetProperty("server_fingerprint", out var sfp) && sfp.ValueKind == System.Text.Json.JsonValueKind.String)
                        fingerprint = sfp.GetString() ?? fingerprint;
                }
            }

            // Gate 5/5: Inline obsidian audit card (never hidden behind windows, matches dark theme)
            var preset = SelectedInstaBoxPreset();
            string vramLine = vramTotal > 0
                ? $"{vramTotal:0.0} GB VRAM ({(vramTotal >= preset.RequiredVramGb ? "✓ fits " + preset.Tier : "⚠ tight for " + preset.Tier)})"
                : "VRAM unknown";
            string authLine = (requiresAuth || issuedToken != null)
                ? "✓ SSH encrypted + 256-bit Bearer token verified (DPAPI)"
                : "SSH encrypted loopback only (run install-instabox.sh for 256-bit auth)";
            settings.InstaBoxAuditDetails.Text =
                $"• Account Auth: {authSummary}\n" +
                $"• Sandbox: {sandbox} (127.0.0.1:{port} · NO public port)\n" +
                $"• GPU: {gpu} · {vramLine}\n" +
                $"• Est. Speed: {preset.LatencyOn5090}\n" +
                $"• VLM: {(vlm.Length > 0 ? vlm : "(disabled)")}\n" +
                $"• ASR: {(asr.Length > 0 ? asr : "(disabled)")}\n" +
                $"• SHA-256 Fingerprint: {fingerprint}\n" +
                $"• Security: {authLine}";
            settings.InstaBoxStatus.Text = "Audit 5/5 · Review the verified hardware & fingerprint card below, then click Approve & unlock models.";
            settings.InstaBoxAuditCard.Visibility = Visibility.Visible;
            settings.Activate();
            settings.InstaBoxAuditCard.BringIntoView();

            var auditTcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            instaBoxAuditTcs = auditTcs;
            bool approved = await auditTcs.Task;
            if (instaBoxAuditTcs == auditTcs) instaBoxAuditTcs = null;
            settings.InstaBoxAuditCard.Visibility = Visibility.Collapsed;
            if (!approved)
                throw new InvalidOperationException("Pairing cancelled by user during security audit.");

            if (!string.IsNullOrWhiteSpace(issuedToken))
            {
                SecretStore.Save("InstaBoxServerToken", issuedToken);
                settings.LoadSavedInstaBoxServerToken(issuedToken);
                settings.InstaBoxPairCode.Clear();
            }

            settings.SaveString("VisionProviderId", "instabox");
            settings.VisionUrl.Text = $"http://127.0.0.1:{port}/v1/chat/completions";
            if (!string.IsNullOrWhiteSpace(vlm)) settings.VisionModel.Text = vlm;
            settings.AsrUrl.Text = $"http://127.0.0.1:{port}/v1/audio/transcriptions";
            instaBoxTunnelGpu = gpu;
            settings.ToggleInstaBoxTunnel.Content = "Disconnect tunnel";
            settings.InstaBoxStatus.Text = $"Paired & active (127.0.0.1:{port} → {sandbox}) · {gpu}" +
                (vlm.Length > 0 ? $" · VLM: {vlm}" : "") +
                (asr.Length > 0 ? $" · ASR: {asr}" : "") +
                $" · FP: {fingerprint[..Math.Min(8, fingerprint.Length)]}";
            if (!string.IsNullOrWhiteSpace(vlm))
                ActivateInstaBoxModel(port, vlm, gpu, sandbox, issuedToken ?? bearer);
            SetInstaBoxModelsUnlocked(true);
            await RefreshInstaBoxModelsAsync(issuedToken ?? bearer);
            settings.InstaBoxModelsCard.BringIntoView();
            RefreshDiagnostics();
        }
        catch (Exception err)
        {
            if (proc != null && instaBoxTunnel == proc) StopInstaBoxTunnel();
            settings.InstaBoxStatus.Text = err.Message;
            RefreshDiagnostics();
        }
        finally
        {
            settings.ToggleInstaBoxTunnel.IsEnabled = true;
        }
    }

    private void ApplyInstaBoxLoopbackUrls(object sender, RoutedEventArgs e)
    {
        if (!int.TryParse(settings.InstaBoxPort.Text.Trim(), out int port) || port is < 1 or > 65535)
        {
            settings.InstaBoxStatus.Text = "Enter a valid port (1–65535).";
            return;
        }
        settings.VisionUrl.Text = $"http://127.0.0.1:{port}/v1/chat/completions";
        settings.AsrUrl.Text = $"http://127.0.0.1:{port}/v1/audio/transcriptions";
        string sandbox = settings.InstaBoxSandbox.Text.Trim();
        settings.InstaBoxStatus.Text = string.IsNullOrWhiteSpace(sandbox)
            ? $"Filled loopback URLs for port {port}. Start your tunnel, then test in Models."
            : $"Filled loopback URLs for port {port}. Forward with: instabox port-forward {sandbox} {port}:{port}";
    }

    private async void VerifyInstaBoxAsync(object sender, RoutedEventArgs e)
    {
        string? cli = FindInstaBoxCli();
        if (cli == null)
        {
            settings.InstaBoxStatus.Text = "InstaBox CLI not found. Install with: npm install -g instabox";
            return;
        }
        string sandbox = settings.InstaBoxSandbox.Text.Trim();
        if (sandbox.Length > 0 && !System.Text.RegularExpressions.Regex.IsMatch(sandbox, @"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"))
        {
            settings.InstaBoxStatus.Text = "Sandbox name may only contain letters, digits, '.', '_' or '-'.";
            return;
        }
        string key = settings.InstaBoxKey.Password.Trim();
        if (key.Length == 0) key = SecretStore.Load("InstaBoxApiKey");
        if (key.Length == 0) key = Environment.GetEnvironmentVariable("INSTABOX_API_KEY")?.Trim() ?? "";

        settings.VerifyInstaBox.IsEnabled = false;
        settings.InstaBoxStatus.Text = sandbox.Length > 0 ? $"Checking sandbox {sandbox}…" : "Checking InstaBox account…";
        try
        {
            var info = new ProcessStartInfo(cli)
            {
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            if (sandbox.Length > 0)
            {
                info.ArgumentList.Add("get");
                info.ArgumentList.Add(sandbox);
                info.ArgumentList.Add("--json");
            }
            else
            {
                info.ArgumentList.Add("whoami");
                info.ArgumentList.Add("--json");
            }
            if (key.Length > 0) info.EnvironmentVariables["INSTABOX_API_KEY"] = key;

            using var proc = Process.Start(info) ?? throw new InvalidOperationException("Could not start InstaBox CLI.");
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            var stdoutTask = proc.StandardOutput.ReadToEndAsync(cts.Token);
            var stderrTask = proc.StandardError.ReadToEndAsync(cts.Token);
            await Task.WhenAll(stdoutTask, stderrTask);
            string stdout = stdoutTask.Result;
            await proc.WaitForExitAsync(cts.Token);

            if (proc.ExitCode == 3)
            {
                settings.InstaBoxStatus.Text = "Not authorized. Enter an InstaBox API key or run instabox login.";
                return;
            }
            if (proc.ExitCode != 0)
            {
                settings.InstaBoxStatus.Text = sandbox.Length > 0
                    ? $"Could not read sandbox '{sandbox}' (exit {proc.ExitCode})."
                    : $"InstaBox check failed (exit {proc.ExitCode}).";
                return;
            }
            using var doc = System.Text.Json.JsonDocument.Parse(stdout);
            var root = doc.RootElement;
            if (sandbox.Length > 0)
            {
                string state = root.TryGetProperty("state", out var st) ? st.GetString() ?? "unknown" : "unknown";
                string vcpus = root.TryGetProperty("vcpus", out var vc) ? vc.ToString() : "?";
                settings.InstaBoxStatus.Text = $"Connected · sandbox '{sandbox}' is {state} ({vcpus} vCPU).";
            }
            else
            {
                string plan = root.TryGetProperty("plan", out var p) ? p.GetString() ?? "active" : "active";
                settings.InstaBoxStatus.Text = $"Connected · InstaBox account authenticated ({plan}).";
            }
        }
        catch (OperationCanceledException)
        {
            settings.InstaBoxStatus.Text = "InstaBox check timed out.";
        }
        catch (Exception error)
        {
            settings.InstaBoxStatus.Text = $"InstaBox check failed: {error.Message}";
        }
        finally
        {
            settings.VerifyInstaBox.IsEnabled = true;
        }
    }

    private void Options(object sender, RoutedEventArgs e) => OpenSettings();

    private void OpenSettings(int? tabIndex = null)
    {
        ForgetAnswer();
        Cancel();
        Hide();
        if (tabIndex.HasValue && tabIndex.Value >= 0 && tabIndex.Value < settings.Sections.Items.Count)
            settings.Sections.SelectedIndex = tabIndex.Value;
        RefreshDiagnostics();
        if (settings.WindowState == WindowState.Minimized) settings.WindowState = WindowState.Normal;
        settings.Show();
        settings.Activate();
        settings.Reveal(settings);
    }

    private void CloseSettings()
    {
        if (settings.IsVisible) settings.Close();
    }

    private void UpdateTrayIcon()
    {
        var old = tray.Icon;
        System.Drawing.Icon? next = null;
        if (settings.TrayIcon.SelectedIndex == 1)
        {
            using var resource = Application.GetResourceStream(new Uri("/BlinkDive;component/Focus.ico", UriKind.Relative)).Stream;
            using var icon = new System.Drawing.Icon(resource, 32, 32);
            next = (System.Drawing.Icon)icon.Clone();
        }
        else
        {
            next = IconColorPalette.TryCreateTintedTrayIcon(settings.SelectedIconColor);
            if (next == null)
            {
                try
                {
                    string? exe = Environment.ProcessPath;
                    if (!string.IsNullOrEmpty(exe) && File.Exists(exe))
                        next = System.Drawing.Icon.ExtractAssociatedIcon(exe);
                }
                catch (Exception) { }
            }
            if (next == null)
            {
                using var resource = Application.GetResourceStream(new Uri("/BlinkDive;component/BlinkDive.ico", UriKind.Relative)).Stream;
                using var icon = new System.Drawing.Icon(resource, 32, 32);
                next = (System.Drawing.Icon)icon.Clone();
            }
        }
        tray.Icon = next;
        old?.Dispose();
    }

    private void ConnectChatGptClient(ChatGPTAccount account, bool persist, string[]? liveModels = null)
    {
        var list = (liveModels is { Length: > 0 } ? liveModels : ChatGPTAccount.DefaultModels).ToList();
        if (liveModels is { Length: > 0 } && !list.Contains(account.Model, StringComparer.OrdinalIgnoreCase))
        {
            // Upgrade obsolete/unavailable saved model automatically to the newest live model!
            account.Model = list[0];
        }
        else if (!list.Contains(account.Model, StringComparer.OrdinalIgnoreCase))
        {
            list.Insert(0, account.Model);
        }

        string subtitle = !string.IsNullOrWhiteSpace(account.Email)
            ? $"Signed in as {account.Email} (Direct OAuth)"
            : "Signed in via ChatGPT OAuth";
        Connected(account, "chatgpt", subtitle);
        settings.Models.ItemsSource = list;
        settings.Models.SelectedItem = account.Model;
        settings.Models.Visibility = Visibility.Visible;
        if (persist)
        {
            settings.SaveString("ActiveProviderId", "chatgpt");
            settings.SaveString("ActiveProviderModel", account.Model);
        }

        // If restored from disk without live fetch yet, refresh live models asynchronously in the background!
        if (liveModels == null)
        {
            _ = RefreshChatGptModelsInBackgroundAsync(account);
        }
    }

    private async Task RefreshChatGptModelsInBackgroundAsync(ChatGPTAccount account)
    {
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            string[] live = await account.FetchAvailableModelsAsync(cts.Token);
            if (live.Length == 0) return;
            await Dispatcher.InvokeAsync(() =>
            {
                if (!ReferenceEquals(model, account)) return;
                var list = live.ToList();
                if (!list.Contains(account.Model, StringComparer.OrdinalIgnoreCase))
                {
                    account.Model = list[0];
                    settings.SaveString("ActiveProviderModel", account.Model);
                }
                settings.Models.ItemsSource = list;
                settings.Models.SelectedItem = account.Model;
                settings.UpdateActiveModel(account, "chatgpt");
            });
        }
        catch (Exception) { }
    }

    private async void ToggleChatGptSignIn(object sender, RoutedEventArgs e)
    {
        if (running != null)
        {
            Cancel("Cancelled.");
            return;
        }
        if (model is ChatGPTAccount || model is Codex)
        {
            ChatGPTAccount.ClearSavedSession();
            Disconnect();
            Report("Signed out of ChatGPT.");
            RefreshDiagnostics();
            return;
        }
        settings.Connect.IsEnabled = true;
        var original = settings.Connect.Content;
        settings.Connect.Content = "Cancel";
        settings.CodexInstallHint.Visibility = Visibility.Collapsed;
        Report("ChatGPT tokens stay on this PC and are never uploaded to BlinkDive. Opening sign-in…");
        using var work = new CancellationTokenSource();
        running = work;
        ChatGPTAccount? account = null;
        try
        {
            account = await ChatGPTAccount.SignInWithBrowserAsync(
                () => Dispatcher.InvokeAsync(() => Report("Complete ChatGPT sign-in in your browser…")),
                work.Token);
            work.Token.ThrowIfCancellationRequested();
            Report("Loading latest ChatGPT models…");
            string[] liveModels = await account.FetchAvailableModelsAsync(work.Token);
            work.Token.ThrowIfCancellationRequested();
            ConnectChatGptClient(account, persist: true, liveModels: liveModels);
            settings.ShowProviderDirectory();
            RefreshDiagnostics();
            Report(!string.IsNullOrWhiteSpace(account.Email)
                ? $"Signed in to ChatGPT ({account.Email}) · {account.Model}."
                : $"Signed in to ChatGPT · {account.Model}.");
        }
        catch (OperationCanceledException) when (work.IsCancellationRequested)
        {
            Report("ChatGPT sign-in cancelled.");
        }
        catch (Exception error)
        {
            if (running == work) Report(Describe(error));
        }
        finally
        {
            if (account != model) account?.Dispose();
            if (running == work) running = null;
            if (settings.Connect.Content as string == "Cancel") settings.Connect.Content = original;
            settings.Connect.IsEnabled = true;
        }
    }

    private async void DownloadLocalWhisperAsync(object sender, RoutedEventArgs e)
    {
        int tier = Math.Clamp(settings.WhisperModelTier.SelectedIndex, 0, LocalWhisperAsr.Models.Length - 1);
        var spec = LocalWhisperAsr.GetSpec(tier);
        settings.DownloadWhisperButton.IsEnabled = false;
        settings.WhisperModelTier.IsEnabled = false;
        settings.DownloadWhisperButton.Content = "0%";
        settings.RefreshWhisperStatus($"Downloading {spec.DisplayName}…");
        try
        {
            await LocalWhisperAsr.EnsureModelDownloadedAsync(
                tier,
                pct => Dispatcher.InvokeAsync(() =>
                {
                    settings.DownloadWhisperButton.Content = $"{pct}%";
                    settings.RefreshWhisperStatus($"Downloading {spec.DisplayName} ({pct}%)…");
                }),
                CancellationToken.None);
            settings.RefreshWhisperStatus();
            RefreshDiagnostics();
            settings.ShowFeedback($"Downloaded {spec.DisplayName}. Offline neural speech is ready.");
        }
        catch (Exception error)
        {
            settings.RefreshWhisperStatus($"Download failed: {error.Message}");
            settings.DownloadWhisperButton.Content = "Retry";
            settings.DownloadWhisperButton.IsEnabled = true;
        }
        finally
        {
            settings.WhisperModelTier.IsEnabled = true;
        }
    }

    private async void ToggleCodex(object sender, RoutedEventArgs e)
    {
        bool register = sender == settings.AddCodex;
        if (running != null)
        {
            Cancel("Cancelled.");
            return;
        }
        if (!register && model is Codex)
        {
            Disconnect();
            Report("ChatGPT disconnected.");
            return;
        }
        settings.Connect.IsEnabled = !register;
        settings.AddCodex.IsEnabled = register;
        var button = register ? settings.AddCodex : settings.Connect;
        var original = button.Content;
        button.Content = "Cancel";
        settings.CodexInstallHint.Visibility = Visibility.Collapsed;
        Report(register ? "Adding BlinkDive to Codex…" : "Opening ChatGPT sign-in in browser…");
        using var work = new CancellationTokenSource();
        running = work;
        Codex? client = null;
        try
        {
            string exe;
            try { exe = Codex.Locate(); }
            catch (InvalidOperationException)
            {
                settings.CodexInstallHint.Visibility = Visibility.Visible;
                throw new InvalidOperationException("Install OpenAI Codex CLI (npm install -g @openai/codex) to enable ChatGPT browser sign-in.");
            }
            client = new Codex(exe);
            if (register)
            {
                await client.RegisterAsync(Environment.ProcessPath!, work.Token);
                work.Token.ThrowIfCancellationRequested();
                Clipboard.SetText(settings.CodexPrompt.Text);
                settings.CodexPromptStatus.Text = "Added to Codex & prompt copied! Open a new Codex session and paste it.";
                settings.CodexPromptStatus.Visibility = Visibility.Visible;
                Report("Added to Codex and copied the starter prompt. Paste it into a new Codex session.");
                return;
            }
            var catalog = await client.ConnectAsync(work.Token, () => Report("Complete ChatGPT sign-in in your browser…"));
            work.Token.ThrowIfCancellationRequested();
            Connected(client, "chatgpt", "Signed in with ChatGPT account");
            settings.Models.ItemsSource = catalog;
            settings.Models.SelectedIndex = 0;
            settings.Models.Visibility = Visibility.Visible;
            settings.ShowProviderDirectory();
            Report("Signed in with ChatGPT.");
        }
        catch (Exception error) { if (running == work) Report(Describe(error)); }
        finally
        {
            if (client != model) client?.Dispose();
            if (running == work) running = null;
            if (button.Content as string == "Cancel") button.Content = original;
            settings.Connect.IsEnabled = settings.AddCodex.IsEnabled = true;
        }
    }

    private void Disconnect(bool clearSavedKey = true)
    {
        ForgetAnswer();
        bool wasInstaBox = activeProviderId == "instabox";
        if (clearSavedKey)
        {
            if (model is JevModel) SecretStore.Delete("JevApiKey");
            if (model is ChatGPTAccount) ChatGPTAccount.ClearSavedSession();
            if (wasInstaBox) settings.SaveString("VisionProviderId", "");
            settings.SaveString("ActiveProviderId", "");
            settings.SaveString("ActiveProviderModel", "");
        }
        model?.Dispose();
        model = null;
        activeProviderId = null;
        if (wasInstaBox && IsInstaBoxTunnelRunning())
            StopInstaBoxTunnel();
        settings.UpdateActiveModel(null);
        settings.Usage.Visibility = Visibility.Collapsed;
        settings.Usage.Text = "";
        settings.Models.ItemsSource = null;
        settings.Models.Visibility = Visibility.Collapsed;
    }

    private void SelectModel(object sender, System.Windows.Controls.SelectionChangedEventArgs e)
    {
        if (settings.Models.SelectedItem is not string selected) return;
        if (activeProviderId == "instabox" && instaBoxTunnelPort is { } port)
        {
            if (model is ChatModel cm && string.Equals(cm.ModelId, selected, StringComparison.OrdinalIgnoreCase))
                return;
            ForgetAnswer();
            var list = (settings.Models.ItemsSource as IEnumerable<string>)?.ToList();
            ActivateInstaBoxModel(port, selected, instaBoxTunnelGpu ?? "GPU", instaBoxTunnelSandbox ?? settings.InstaBoxSandbox.Text.Trim(), ResolveVisionApiKey(), list);
            return;
        }
        if (model is ChatGPTAccount gpt)
        {
            ForgetAnswer();
            gpt.Model = selected;
            settings.SaveString("ActiveProviderModel", selected);
            settings.UpdateActiveModel(gpt, "chatgpt");
            return;
        }
        if (model is not Codex codex) return;
        ForgetAnswer();
        codex.Model = selected;
        settings.UpdateActiveModel(codex, "chatgpt", "Signed in via Codex CLI");
    }

    private void TogglePhone(object sender, RoutedEventArgs e)
    {
        if (settings.Pairing.Visibility == Visibility.Visible)
        {
            StopPhone();
            Report("iPhone disconnected.");
            return;
        }
        var addresses = PhoneBridge.Addresses();
        if (addresses.Length == 0) { Report("Connect to a Wi-Fi or local network first."); return; }
        settings.Pairing.Visibility = Visibility.Visible;
        settings.Pair.Content = "Disconnect";
        settings.Interfaces.ItemsSource = addresses;
        settings.Interfaces.SelectedIndex = 0;
    }

    private void StopPhone()
    {
        CloseServer();
        settings.Interfaces.ItemsSource = null;
        settings.Pair.Content = "Pair iPhone";
        settings.Pairing.Visibility = Visibility.Collapsed;
    }

    private void CloseServer()
    {
        settings.Code.Source = null;
        if (phone == null) return;
        if (phoneReceipt != null) Cancel("Phone disconnected. Preview cancelled.");
        _ = phone.DisposeAsync();
        phone = null;
    }

    private async void ChangeAddress(object sender, System.Windows.Controls.SelectionChangedEventArgs e)
    {
        CloseServer();
        if (settings.Interfaces.SelectedItem is not IPAddress address) return;
        PhoneBridge? server = null;
        try
        {
            server = new PhoneBridge(address, AskFromPhone, OfferCommand, CaptureScreenForPhoneAsync, HandleTouchFromPhoneAsync);
            phone = server;
            await server.StartAsync();
            if (server != phone) return;
            using var stream = new MemoryStream(PngByteQRCodeHelper.GetQRCode(server.PairingCode, QRCodeGenerator.ECCLevel.M, 6));
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.StreamSource = stream;
            image.EndInit();
            settings.Code.Source = image;
            Report("Pairing available for 24 hours on this network (1 iPhone at a time).");
        }
        catch (Exception)
        {
            if (server != phone) return;
            StopPhone();
            Report("Could not start pairing. Check the network and try again.");
        }
    }

    private async Task<string?> AskFromPhone(string question, Exchange? prior, CancellationToken token)
    {
        var client = await Dispatcher.InvokeAsync(() => model);
        token.ThrowIfCancellationRequested();
        if (client == null) return null;
        return await client.AskAsync(question, prior, token);
    }

    private async Task<bool> OfferCommand(string command, CommandReceipt receipt, CancellationToken token) =>
        await Dispatcher.InvokeAsync(() =>
        {
            token.ThrowIfCancellationRequested();
            if (phoneReceipt != null || running != null || review != null || listener != null ||
                speaker != null || gemini != null || previous != null ||
                (IsVisible && Input.Text.Length != 0)) return false;
            bool confirmRequired = settings.ConfirmBeforeRunning.IsChecked != false;
            if (settings.IsVisible && confirmRequired) return false;
            if (settings.IsVisible && !confirmRequired) CloseSettings();
            Present();
            Fill(command, requireReview: confirmRequired);
            phoneReceipt = receipt;
            if (!confirmRequired)
            {
                receipt.Status = CommandStatus.Running;
                StartPreview(this, new RoutedEventArgs(), null, fromRemoteVoice: true);
                return true;
            }
            Report("From iPhone   ·   Review the command, then press Enter to preview.");
            return true;
        });

    private static Task<ScreenFramePayload?> CaptureScreenForPhoneAsync(CancellationToken token) =>
        Task.Run<ScreenFramePayload?>(() =>
        {
            token.ThrowIfCancellationRequested();
            var screen = System.Windows.Forms.Screen.PrimaryScreen?.Bounds
                ?? System.Windows.Forms.SystemInformation.VirtualScreen;
            if (screen.Width <= 0 || screen.Height <= 0) return null;

            using var raw = new System.Drawing.Bitmap(screen.Width, screen.Height, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
            using (var g = System.Drawing.Graphics.FromImage(raw))
                g.CopyFromScreen(screen.X, screen.Y, 0, 0, raw.Size);
            token.ThrowIfCancellationRequested();

            const int maxWidth = 1280;
            int outWidth = raw.Width;
            int outHeight = raw.Height;
            System.Drawing.Bitmap? scaled = null;
            try
            {
                System.Drawing.Bitmap source = raw;
                if (raw.Width > maxWidth)
                {
                    double scale = (double)maxWidth / raw.Width;
                    outWidth = maxWidth;
                    outHeight = Math.Max(1, (int)Math.Round(raw.Height * scale));
                    scaled = new System.Drawing.Bitmap(outWidth, outHeight, System.Drawing.Imaging.PixelFormat.Format24bppRgb);
                    using var sg = System.Drawing.Graphics.FromImage(scaled);
                    sg.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBilinear;
                    sg.DrawImage(raw, 0, 0, outWidth, outHeight);
                    source = scaled;
                }

                var jpegCodec = System.Drawing.Imaging.ImageCodecInfo.GetImageEncoders()
                    .FirstOrDefault(c => c.MimeType == "image/jpeg");
                using var ms = new MemoryStream();
                if (jpegCodec != null)
                {
                    using var ep = new System.Drawing.Imaging.EncoderParameters(1);
                    ep.Param[0] = new System.Drawing.Imaging.EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 68L);
                    source.Save(ms, jpegCodec, ep);
                }
                else
                {
                    source.Save(ms, System.Drawing.Imaging.ImageFormat.Jpeg);
                }

                string title = FrontWindow.TopExternal()?.Title ?? "Desktop";
                if (string.IsNullOrWhiteSpace(title)) title = "Desktop";
                return new ScreenFramePayload(
                    Convert.ToBase64String(ms.ToArray()),
                    outWidth,
                    outHeight,
                    title,
                    Environment.MachineName);
            }
            finally
            {
                scaled?.Dispose();
            }
        }, token);

    private static async Task<string> HandleTouchFromPhoneAsync(RemoteTouchCommand touch, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        var screen = System.Windows.Forms.Screen.PrimaryScreen?.Bounds
            ?? System.Windows.Forms.SystemInformation.VirtualScreen;
        if (screen.Width <= 0 || screen.Height <= 0)
            throw new InvalidOperationException("No active desktop display.");

        int px = screen.X + (int)Math.Round(Math.Clamp(touch.Nx, 0.0, 1.0) * Math.Max(1, screen.Width - 1));
        int py = screen.Y + (int)Math.Round(Math.Clamp(touch.Ny, 0.0, 1.0) * Math.Max(1, screen.Height - 1));
        if (!Native.SetCursorPos(px, py))
            throw new InvalidOperationException("Could not position pointer.");
        await Task.Delay(14, token);

        switch (touch.Action)
        {
            case "click":
                Native.Send(Native.Input.Mouse(0x0002));
                try { await Task.Delay(14, token); }
                finally { Native.Send(Native.Input.Mouse(0x0004)); }
                return "Clicked";
            case "doubleClick":
                for (int i = 0; i < 2; i++)
                {
                    Native.Send(Native.Input.Mouse(0x0002));
                    try { await Task.Delay(12, token); }
                    finally { Native.Send(Native.Input.Mouse(0x0004)); }
                    if (i == 0) await Task.Delay(55, token);
                }
                return "Double-clicked";
            case "rightClick":
                Native.Send(Native.Input.Mouse(0x0008));
                try { await Task.Delay(14, token); }
                finally { Native.Send(Native.Input.Mouse(0x0010)); }
                return "Right-clicked";
            case "scroll":
                int delta = touch.DeltaY != 0 ? touch.DeltaY : -360;
                Native.Send(Native.Input.Mouse(0x0800, delta));
                return delta > 0 ? "Scrolled up" : "Scrolled down";
            default:
                throw new InvalidOperationException("Unsupported touch action.");
        }
    }
}
