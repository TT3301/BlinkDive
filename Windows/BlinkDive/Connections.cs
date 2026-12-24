using System.Net;
using System.Windows.Media.Imaging;
using QRCoder;

namespace BlinkDive;

public sealed record InstaBoxModelRow(string Name, string RoleLabel, string StatusLabel)
{
    public Visibility UseVisibility => CanUse ? Visibility.Visible : Visibility.Collapsed;
    public bool IsLaya => RoleLabel.Equals("Laya", StringComparison.OrdinalIgnoreCase);
    public bool CanUse => !string.IsNullOrWhiteSpace(Name) &&
        StatusLabel.Equals("loaded", StringComparison.OrdinalIgnoreCase) &&
        (IsLaya || RoleLabel.Equals("VLM", StringComparison.OrdinalIgnoreCase));
}

public partial class Bar
{
    private readonly Preferences settings;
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
    private IReadOnlyList<InstaBoxMachine> lastInstaBoxMachines = [];
    private bool instaBoxFleetBusy;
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

    private void SetupPreferences(bool preview)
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
            if (settings.InstaBoxPanel.IsVisible) await RefreshInstaBoxAuthBadgeAsync();
        };
        settings.InstallInstaBoxCli.Click += async (_, _) => await InstallInstaBoxCliAsync();
        settings.TestInstaBoxSpeed.Click += async (_, _) => await TestInstaBoxSpeedAsync();
        settings.ToggleInstaBoxAdvanced.Click += (_, _) =>
        {
            bool show = settings.InstaBoxAdvancedPanel.Visibility != Visibility.Visible;
            settings.InstaBoxAdvancedPanel.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            settings.ToggleInstaBoxAdvanced.Content = show ? "Hide advanced" : "Advanced options";
        };
        settings.InstaBoxModelUseRequested += OnUseInstaBoxModelRequested;
        settings.LoginInstaBox.Click += LoginInstaBoxGuided;
        settings.RefreshInstaBoxMachines.Click += async (_, _) => await RefreshInstaBoxFleetAsync();
        settings.DisconnectInstaBoxMachine.Click += (_, _) =>
        {
            if (activeProviderId == "instabox") Disconnect();
            else StopInstaBoxTunnel();
            settings.SaveString("InstaBoxConnectedID", "");
            settings.InstaBoxStatus.Text = "Disconnected from InstaBox.";
            RenderInstaBoxMachines(lastInstaBoxMachines);
        };
        settings.CreateInstaBoxMachine.Click += async (_, _) => await CreateInstaBoxMachineAsync(deploy: false);
        settings.CreateDeployInstaBox.Click += async (_, _) => await CreateInstaBoxMachineAsync(deploy: true);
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
        settings.UseInstaBoxSpeech.Click += (_, _) =>
        {
            asrCoordinator?.ResetRemoteCircuit();
            RemoteAsr.ResetLanguageCompatibilityCache();
            if (liveMic != null || remoteRecorder != null)
            {
                StopHandsFreeLoop();
                Cancel("Speech provider changed. Start voice again.");
            }
            RefreshDiagnostics();
        };
        settings.ApproveInstaBoxAudit.Click += (_, _) => instaBoxAuditTcs?.TrySetResult(true);
        settings.CancelInstaBoxAudit.Click += (_, _) => instaBoxAuditTcs?.TrySetResult(false);
        SetInstaBoxModelsUnlocked(false);
        settings.CopyInstaBoxInstall.Click += CopyInstaBoxInstallCommand;
        settings.InstaBoxModelPreset.SelectionChanged += (_, _) => UpdateInstaBoxModelEstimate();
        if (settings.InstaBoxModelPreset.SelectedIndex < 0) settings.InstaBoxModelPreset.SelectedIndex = 0;
        if (settings.InstaBoxAddModelBox.Items.Count > 0 && settings.InstaBoxAddModelBox.SelectedIndex < 0)
            settings.InstaBoxAddModelBox.SelectedIndex = 0;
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
            else if (settings.InstaBoxPanel.IsVisible)
            {
                _ = RefreshInstaBoxAuthBadgeAsync();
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
            SecretStore.DeleteExplicitProvider(p);
            settings.ProviderApiKey.Clear();
            settings.ShowProviderDetail(p, settings.ProviderModelBox.Text, settings.ProviderBaseUrl.Text);
            settings.ProviderTestStatus.Text = $"Saved key for {p.Name} cleared.";
        };
        settings.SaveConnectProvider.Click += SaveAndConnectSelectedProvider;
        settings.TestProviderButton.Click += TestSelectedProviderAsync;
        settings.SyncCatalog.Click += SyncProviderCatalogAsync;
        settings.DiagnosticsRequested += RefreshDiagnostics;
        settings.DiagnosticActionClicked += HandleDiagnosticAction;

        if (preview)
        {
            ApplyCustomizationToBarAndHud();
            return;
        }

        settings.GeminiKey.PasswordChanged += (_, _) =>
        {
            if (settings.SuppressKeyPersistence) return;
            SecretStore.Save("GeminiApiKey", settings.GeminiKey.Password);
        };
        settings.InstaBoxKey.PasswordChanged += (_, _) =>
        {
            if (settings.SuppressKeyPersistence) return;
            SecretStore.Save("InstaBoxApiKey", settings.InstaBoxKey.Password);
        };
        settings.InstaBoxServerToken.PasswordChanged += (_, _) =>
        {
            if (settings.SuppressKeyPersistence) return;
            SecretStore.Save("InstaBoxServerToken", settings.InstaBoxServerToken.Password);
        };

        ApplyCustomizationToBarAndHud();
        if (SkipFirstRunSetup || !StartSetup.ShouldShow())
        {
            RestoreDeferredConnections();
        }
    }

    private bool deferredConnectionsRestored;

    internal void RestoreDeferredConnections()
    {
        if (deferredConnectionsRestored) return;
        bool codexConsent = ChatGPTAccount.HasCodexCredentialConsent();
        string active = Preferences.ReadString("ActiveProviderId");
        bool explicitProvider = active.Length > 0 && active == Preferences.ReadString("SetupVerifiedProvider");
        if (!codexConsent && !explicitProvider) return;
        deferredConnectionsRestored = true;
        try
        {
            string savedGeminiKey = SecretStore.Load("GeminiApiKey");
            if (savedGeminiKey.Length > 0) settings.LoadSavedGeminiKey(savedGeminiKey);
            string savedInstaBoxKey = SecretStore.Load("InstaBoxApiKey");
            if (savedInstaBoxKey.Length > 0) settings.LoadSavedInstaBoxKey(savedInstaBoxKey);
            string savedInstaBoxToken = SecretStore.Load("InstaBoxServerToken");
            if (savedInstaBoxToken.Length > 0) settings.LoadSavedInstaBoxServerToken(savedInstaBoxToken);
            if (!(active.Length == 0 && Preferences.ReadString("SetupModelChoice") == "skipped"))
                RestoreLastModel();
            LocalWhisperAsr.WarmLoadInBackground(settings.WhisperModelTier.SelectedIndex);
            RefreshDiagnostics();
        }
        catch (Exception err)
        {
            StartupLog.Write("restore_connections", err);
        }
    }

    private void ApplyCustomizationToBarAndHud()
    {
        int iconColor = settings.SelectedIconColor;
        int topperStyle = settings.SelectedBarTopper;
        int lang = settings.SelectedAppLanguage;

        BarIconBadge.Background = IconColorPalette.GetBrush(iconColor);
        BarGlyph.Fill = IconColorPalette.Get(iconColor).UsesDarkGlyph ? System.Windows.Media.Brushes.Black : System.Windows.Media.Brushes.White;
        var topper = BarTopperFactory.Build(topperStyle, scale: 1.0);
        BarTopperHost.Content = topper;
        BarTopperHost.Visibility = topper != null ? Visibility.Visible : Visibility.Collapsed;

        Live.ApplyCustomization(iconColor, topperStyle, lang);
        desktopHud.Live.ApplyCustomization(iconColor, topperStyle, lang);

        Hint.Text = AppUiLocale.T(lang, "Control computer", "控制電腦", "控制电脑");
        Confirm.Content = AppUiLocale.T(lang, "Confirm", "確認", "确认");
        InlineConfirm.Content = Confirm.Content;
        void SetAction(System.Windows.Controls.Button button, string label, string shortcutText)
        {
            button.ToolTip = $"{label} ({shortcutText})";
            System.Windows.Automation.AutomationProperties.SetName(button, label);
        }
        SetAction(OptionsButton, AppUiLocale.T(lang, "Settings", "設定", "设置"), "Ctrl+,");
        SetAction(CloseButton, AppUiLocale.T(lang, "Hide to tray", "縮小至系統匣", "最小化到托盘"), shortcut);
        SetAction(Voice, AppUiLocale.T(lang, "Dictate", "聽寫", "听写"), "Ctrl+D");
        SetAction(Submit, AppUiLocale.T(lang, "Submit", "送出", "提交"), "Enter");
        SetAction(Halt, AppUiLocale.T(lang, "Stop", "停止", "停止"), "Esc");
        SetAction(Confirm, (string)Confirm.Content, "Ctrl+Enter");
        SetAction(InlineConfirm, (string)Confirm.Content, "Ctrl+Enter");
        UpdateTrayLocalization();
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
            items.Add(Make("Global hotkey", $"{activeShortcut.Format()} and fallback Ctrl+Alt+B are already claimed by another app. Open BlinkDive from the system tray.", "Conflict", "\uE765", amber));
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
            if (settings.LiveVoice.SelectedIndex == 2)
            {
                if (!ChatGPTAccount.HasCodexVoiceConsent())
                {
                    warns++;
                    string detail = settings.T(
                        "ChatGPT Voice is selected, but mic audio consent is OFF. Turn on “Send mic audio to ChatGPT Voice” in Settings → Voice.",
                        "已選擇 ChatGPT 語音，但尚未開啟麥克風音訊授權。請至「設定 → 語音與控制」開啟「將麥克風音訊送至 ChatGPT 語音」。",
                        "已选择 ChatGPT 语音，但尚未开启麦克风音频授权。请到「设置 → 语音与控制」打开“将麦克风音频送至 ChatGPT 语音”。");
                    settings.ActiveSpeechEngineHint.Text = detail;
                    items.Add(Make("Microphone & voice dictation", detail, "Consent off", "\uE720", amber, "Voice settings", "open_voice"));
                }
                else if (!ChatGPTAccount.HasCodexOrSavedSession())
                {
                    warns++;
                    string detail = settings.T(
                        "ChatGPT Voice is selected, but no ChatGPT session is signed in. Sign in in Settings → Models.",
                        "已選擇 ChatGPT 語音，但尚未登入 ChatGPT 帳號。請至「設定 → AI 模型」登入。",
                        "已选择 ChatGPT 语音，但尚未登录 ChatGPT 账号。请到「设置 → AI 模型」登录。");
                    settings.ActiveSpeechEngineHint.Text = detail;
                    items.Add(Make("Microphone & voice dictation", detail, "Sign in needed", "\uE720", amber, "Configure model", "open_models"));
                }
                else
                {
                    string detail = "Codex Live (ChatGPT Voice) ready via signed-in ChatGPT session.";
                    settings.ActiveSpeechEngineHint.Text = settings.T(
                        "Active: ChatGPT Voice (with local Whisper fallback).",
                        "使用中：ChatGPT 語音（失敗時自動退回本機 Whisper）。",
                        "使用中：ChatGPT 语音（失败时自动退回本地 Whisper）。");
                    items.Add(Make("Microphone & voice dictation", detail, "ChatGPT Voice", "\uE720", green, "Mic privacy", "open_mic"));
                }
            }
            else if (neuralAsr != null)
            {
                string detail = $"Neural speech active: {neuralAsr.Label}. Supports English, Chinese & mixed speech.";
                settings.ActiveSpeechEngineHint.Text = settings.T($"Active: {neuralAsr.Label} (English + 中文).", $"使用中：{neuralAsr.Label}（中英文）。", $"使用中：{neuralAsr.Label}（中英文）。");
                items.Add(Make("Microphone & voice dictation", detail, "Neural ASR", "\uE720", green, "Mic privacy", "open_mic"));
            }
            else if (downloadedWhisper != null)
            {
                string detail = $"Built-in offline {downloadedWhisper.DisplayName} ready. Accurate English, 繁體/簡體中文 & mixed speech.";
                settings.ActiveSpeechEngineHint.Text = settings.T($"Active: Local {downloadedWhisper.DisplayName} (offline English + 中文).", $"本機辨識：{downloadedWhisper.DisplayName}（離線中英文）。", $"本地识别：{downloadedWhisper.DisplayName}（离线中英文）。");
                items.Add(Make("Microphone & voice dictation", detail, "Whisper Ready", "\uE720", green, "Mic privacy", "open_mic"));
            }
            else
            {
                string detail = "Built-in Local Whisper (English + 中文) will auto-download on first mic press, or download now in Voice & control.";
                settings.ActiveSpeechEngineHint.Text = settings.T("Download Whisper or connect OpenAI, Groq, or Gemini.", "下載 Whisper 或連接 OpenAI、Groq 或 Gemini。", "下载 Whisper 或连接 OpenAI、Groq 或 Gemini。");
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
        bool allowed = ChatGPTAccount.HasCodexCredentialConsent();
        bool dpapiOk = false;
        if (allowed) try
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

        if (!allowed)
        {
            items.Add(Make("DPAPI vault & Codex CLI", "Local credential access is off. Vault check skipped.", "Off", "\uE72E", amber));
        }
        else if (!dpapiOk)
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

        // 8. Version & Codex MCP Alignment
        try
        {
            var selfVersion = InstanceLauncher.ReadAssemblyVersion();
            string selfExe = Environment.ProcessPath ?? AppContext.BaseDirectory;
            string codexConfig = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex", "config.toml");
            var mcpCheck = InstanceLauncher.InspectCodexMcpPath(codexConfig, selfExe);
            var olderRunning = InstanceLauncher.FindOtherDesktopInstances(Environment.ProcessId);
            if (olderRunning.Count > 0)
            {
                warns++;
                string list = string.Join(", ", olderRunning.Select(o => $"v{o.Version} (PID {o.Pid})"));
                items.Add(Make(
                    "Running BlinkDive version",
                    $"Current v{selfVersion} ({selfExe}). Other desktop instance(s) detected: {list}.",
                    "Multiple", "\uE895", amber));
            }
            else if (mcpCheck.Found && mcpCheck.IsStaleOrDifferent)
            {
                warns++;
                string cfgVer = mcpCheck.ConfiguredVersion != null ? $"v{mcpCheck.ConfiguredVersion}" : "unknown version";
                items.Add(Make(
                    "Version & Codex MCP path",
                    $"Running v{selfVersion}, but Codex MCP points to {cfgVer} ({mcpCheck.ConfiguredPath}).",
                    "Outdated MCP", "\uE895", amber, "Update MCP", "update_codex_mcp"));
            }
            else
            {
                items.Add(Make(
                    "Version & Codex MCP path",
                    $"Running v{selfVersion} ({selfExe})" + (mcpCheck.Found ? " · Codex MCP matches." : "."),
                    "Latest", "\uE895", green));
            }
        }
        catch (Exception err)
        {
            warns++;
            items.Add(Make("Version & Codex MCP path", $"Check warning: {err.Message}", "Warning", "\uE895", amber));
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
            case "update_codex_mcp":
                ToggleCodex(settings.AddCodex, new RoutedEventArgs());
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
        if (savedId == "instabox")
        {
            settings.InstaBoxStatus.Text = "Reconnect your GPU machine to resume using " + savedModel + ".";
            return;
        }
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
                string key = SecretStore.LoadExplicitProvider(provider, string.IsNullOrWhiteSpace(savedUrl) ? provider.Api : savedUrl);
                if (key.Length == 0) key = ProviderCatalog.ResolveApiKey(provider, null);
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

        if (!ChatGPTAccount.HasCodexCredentialConsent()) return;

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
            // Selecting a search result must never sign out or cancel a running task.
            settings.ModelsScroll.ScrollToTop();
            if (model is ChatGPTAccount or Codex)
            {
                if (settings.Models.IsVisible) settings.Models.Focus();
            }
            else if (running == null)
            {
                ToggleChatGptSignIn(settings.Connect, new RoutedEventArgs());
            }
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
        resolvedKey = ProviderCatalog.ResolveApiKey(info, settings.ProviderApiKey.Password, rawBase);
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
            string rawBase = settings.ProviderBaseUrl.Text.Trim();
            if (rawBase.Length == 0) rawBase = info.Api;
            if (keyValue.Length > 0 && settings.ProviderApiKey.Password.Trim().Length > 0)
            {
                if(!SecretStore.SaveExplicitProvider(info,rawBase,keyValue)) { client.Dispose(); throw new InvalidOperationException("Could not save the provider key securely."); }
            }
            settings.SaveString("SetupVerifiedProvider",info.Id);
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
            settings.SyncCatalog.Content = settings.T("Sync catalog", "同步清單", "同步目录");
            settings.SyncCatalog.IsEnabled = true;
        }
    }

    internal void VerifyActivityReturnSmoke()
    {
        ShowActivity("Working");
        Report("");
        UpdateLayout();
        if (!OptionsButton.IsVisible || !Actions.IsVisible || !Voice.IsVisible || !CloseButton.IsVisible)
            throw new InvalidOperationException("Command bar controls did not return after activity.");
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
            // Reproduce the WPF selection events raised by the Laya + ASR machine.
            if (SkipFirstRunSetup)
            {
                const string decision = "convaiinnovations/laya";
                InstaBoxModelRow[] rows =
                [
                    new(decision, "Laya", "loaded"), new("speech", "ASR", "loaded"),
                    new("cached", "Cached", "installed"), new("vision", "VLM", "loaded")
                ];
                try
                {
                    instaBoxTunnelPort = 8000;
                    SetInstaBoxModelsUnlocked(true);
                    settings.InstaBoxModelList.ItemsSource = rows;
                    settings.VisionModel.Text = decision;
                    settings.VisionUrl.Text = "http://127.0.0.1:8000/v1/chat/completions";
                    SetInstaBoxSpeechAvailable(true);
                    settings.UseInstaBoxSpeech.IsChecked = true;
                    if (ResolveAsrUrl() != "http://127.0.0.1:8000/v1/audio/transcriptions")
                        throw new InvalidOperationException("GPU speech did not use the active tunnel.");
                    SetInstaBoxSpeechAvailable(false);
                    if (settings.UseInstaBoxSpeech.IsChecked == true)
                        throw new InvalidOperationException("GPU speech survived a disconnect.");
                    ActivateInstaBoxLaya(8000, decision, "L4", "test", null);
                    UpdateInstaBoxChoices(rows);
                    if (model is not LayaModel || TryResolveActiveVision(out _, out _) ||
                        settings.Models.Items.Count != 2 || settings.VisionModel.Text.Length != 0)
                        throw new InvalidOperationException("Binding changed Laya to a vision planner.");
                    settings.Models.SelectedItem = "vision";
                    if (model is not ChatModel) throw new InvalidOperationException("VLM switch failed.");
                    settings.Models.SelectedItem = decision;
                    OnUseInstaBoxModelRequested("speech");
                    if (model is not LayaModel || TryResolveActiveVision(out _, out _))
                        throw new InvalidOperationException("Laya switch did not preserve System One.");
                }
                finally
                {
                    instaBoxTunnelPort = null;
                    SetInstaBoxModelsUnlocked(false);
                    Disconnect(clearSavedKey: false);
                }
            }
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
        conversationMemory.PendingQuestion = null;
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

        // A choice-only planner must never receive an image, even with saved VLM settings.
        if (model is LayaModel) return false;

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
        if (Uri.TryCreate(url, UriKind.Absolute, out var local) && local.IsLoopback &&
            (mdl.Equals("convaiinnovations/laya", StringComparison.OrdinalIgnoreCase) ||
             (model == null && Preferences.ReadString("VisionProviderId") == "instabox"))) return false;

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

    private string InstaBoxBearer() => settings.InstaBoxServerToken.Password.Trim();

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
            string key = ProviderCatalog.ResolveApiKey(vp, null, visionUrl);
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
        if (settings.UseInstaBoxSpeech.IsChecked == true && instaBoxTunnelPort is { } port && instaBoxVerified)
            return $"http://127.0.0.1:{port}/v1/audio/transcriptions";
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

    private string SelectedInstaBoxTier()
    {
        int idx = settings.InstaBoxDeployTier.SelectedIndex;
        if (idx >= 0 && idx < InstaBoxEvaluator.Presets.Length) return InstaBoxEvaluator.Presets[idx].Tier;
        return "laya";
    }

    private string SelectedInstaBoxGpu()
    {
        if (settings.InstaBoxCreateGpu.SelectedItem is System.Windows.Controls.ComboBoxItem item)
        {
            string id = item.Tag?.ToString()?.Trim() ?? "";
            if (id.Length > 0) return id;
        }
        return "l4";
    }

    private void AppendInstaBoxLog(string line)
    {
        if (string.IsNullOrWhiteSpace(line)) return;
        settings.InstaBoxInstallLog.Visibility = Visibility.Visible;
        settings.InstaBoxInstallLog.AppendText(line.TrimEnd() + Environment.NewLine);
        settings.InstaBoxInstallLog.ScrollToEnd();
        settings.InstaBoxStatus.Text = line.Trim();
    }

    private bool instaBoxGpusLoaded;

    private async Task LoadInstaBoxGpusAsync()
    {
        if (instaBoxGpusLoaded && settings.InstaBoxCreateGpu.Items.Count > 0) return;
        string page = "";
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(12));
            page = await ChatModel.Client.GetStringAsync("https://instabox.sh/docs/account/pricing", cts.Token);
        }
        catch (Exception) { }
        var gpus = InstaBoxFleet.ParseGpuTypes(page);
        settings.InstaBoxCreateGpu.Items.Clear();
        foreach (var gpu in gpus)
        {
            settings.InstaBoxCreateGpu.Items.Add(new System.Windows.Controls.ComboBoxItem
            {
                Content = gpu.Label,
                Tag = gpu.Id
            });
        }
        int pick = 0;
        for (int i = 0; i < gpus.Count; i++)
            if (gpus[i].Id == "l4") pick = i;
        if (settings.InstaBoxCreateGpu.Items.Count > 0)
            settings.InstaBoxCreateGpu.SelectedIndex = pick;
        instaBoxGpusLoaded = settings.InstaBoxCreateGpu.Items.Count > 0;
    }

    private void SetInstaBoxFleetBusy(bool busy)
    {
        instaBoxFleetBusy = busy;
        settings.RefreshInstaBoxMachines.IsEnabled = !busy;
        settings.CreateInstaBoxMachine.IsEnabled = !busy;
        settings.CreateDeployInstaBox.IsEnabled = !busy;
        settings.InstallInstaBoxCli.IsEnabled = !busy;
        settings.LoginInstaBox.IsEnabled = !busy;
        settings.TestInstaBoxSpeed.IsEnabled = !busy;
    }

    private async Task RefreshInstaBoxFleetAsync()
    {
        string key = ResolveInstaBoxApiKey();
        SetInstaBoxFleetBusy(true);
        settings.InstaBoxMachineEmpty.Text = "Loading machines…";
        await LoadInstaBoxGpusAsync();
        try
        {
            var (exit, stdout, stderr) = await RunInstaBoxCliAsync(["ls", "--json"], key, timeoutSeconds: 20);
            if (exit != 0)
                throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? "Could not list InstaBox machines." : stderr.Trim());
            lastInstaBoxMachines = InstaBoxFleet.ParseMachines(stdout)
                .Where(machine => !machine.Template.Equals("macos", StringComparison.OrdinalIgnoreCase)).ToArray();
            settings.InstaBoxMachineEmpty.Text = lastInstaBoxMachines.Count == 0
                ? "Signed in. No compatible machines found."
                : "";
            settings.InstaBoxStatus.Text = lastInstaBoxMachines.Count == 0
                ? "Signed in. No compatible machines found."
                : $"{lastInstaBoxMachines.Count} machine{(lastInstaBoxMachines.Count == 1 ? "" : "s")} loaded.";
            RenderInstaBoxMachines(lastInstaBoxMachines);
        }
        catch (Exception err)
        {
            settings.InstaBoxMachineEmpty.Text = err.Message;
            settings.InstaBoxStatus.Text = err.Message;
        }
        finally
        {
            SetInstaBoxFleetBusy(false);
            RenderInstaBoxMachines(lastInstaBoxMachines);
        }
    }

    private void RenderInstaBoxMachines(IReadOnlyList<InstaBoxMachine> machines)
    {
        settings.InstaBoxMachineRows.Children.Clear();
        settings.InstaBoxMachineEmpty.Visibility = machines.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        string connected = IsInstaBoxTunnelRunning() ? Preferences.ReadString("InstaBoxConnectedID") : "";
        settings.DisconnectInstaBoxMachine.Visibility = string.IsNullOrWhiteSpace(connected) && !IsInstaBoxTunnelRunning()
            ? Visibility.Collapsed : Visibility.Visible;
        foreach (var machine in machines)
        {
            bool isConnected = connected == machine.Id || connected == machine.DisplayName
                || instaBoxTunnelSandbox == machine.DisplayName;
            var row = new System.Windows.Controls.DockPanel { Margin = new Thickness(0, 4, 0, 4) };
            var card = new System.Windows.Controls.Border
            {
                BorderThickness = new Thickness(0, 0, 0, 1),
                Padding = new Thickness(0, 10, 0, 10),
                Child = row
            };
            card.SetResourceReference(System.Windows.Controls.Border.BorderBrushProperty, "Outline");
            var actions = new System.Windows.Controls.StackPanel
            {
                Orientation = System.Windows.Controls.Orientation.Horizontal,
                VerticalAlignment = VerticalAlignment.Center
            };
            if (isConnected)
            {
                actions.Children.Add(new System.Windows.Controls.TextBlock
                {
                    Text = "Connected",
                    Foreground = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(62, 207, 142)),
                    VerticalAlignment = VerticalAlignment.Center,
                    FontSize = 12,
                    FontWeight = FontWeights.Medium
                });
            }
            else if (machine.IsRunning)
            {
                actions.Children.Add(FleetButton("Deploy & connect", "Install the selected model and connect", async () => await DeployInstaBoxMachineAsync(machine)));
                actions.Children.Add(FleetButton("Connect", "Connect", () => ConnectNamedInstaBox(machine)));
            }
            else
            {
                actions.Children.Add(FleetButton("Start", "Start", async () => await StartInstaBoxMachineAsync(machine)));
            }
            System.Windows.Controls.DockPanel.SetDock(actions, System.Windows.Controls.Dock.Right);
            row.Children.Add(actions);
            var identity = new System.Windows.Controls.DockPanel();
            var dot = new System.Windows.Controls.Border
            {
                Width = 7,
                Height = 7,
                CornerRadius = new CornerRadius(4),
                Margin = new Thickness(0, 0, 10, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Background = new System.Windows.Media.SolidColorBrush(machine.IsRunning
                    ? System.Windows.Media.Color.FromRgb(62, 207, 142)
                    : System.Windows.Media.Color.FromRgb(140, 140, 140))
            };
            System.Windows.Controls.DockPanel.SetDock(dot, System.Windows.Controls.Dock.Left);
            identity.Children.Add(dot);
            identity.Children.Add(new System.Windows.Controls.StackPanel
            {
                Children =
                {
                    new System.Windows.Controls.TextBlock { Text = machine.DisplayName, FontSize = 12.5, FontWeight = FontWeights.Medium },
                    new System.Windows.Controls.TextBlock { Text = machine.Detail, FontSize = 11, Opacity = 0.7 }
                }
            });
            row.Children.Add(identity);
            settings.InstaBoxMachineRows.Children.Add(card);
        }
    }

    private System.Windows.Controls.Button FleetButton(string label, string tip, Action action)
    {
        var button = new System.Windows.Controls.Button
        {
            Content = label,
            MinHeight = 30,
            Padding = new Thickness(10, 4, 10, 4),
            Margin = new Thickness(8, 0, 0, 0),
            ToolTip = tip,
            IsEnabled = !instaBoxFleetBusy
        };
        System.Windows.Automation.AutomationProperties.SetName(button, tip);
        button.Click += (_, _) => action();
        return button;
    }

    private async Task StartInstaBoxMachineAsync(InstaBoxMachine machine)
    {
        SetInstaBoxFleetBusy(true);
        settings.InstaBoxStatus.Text = $"Starting {machine.DisplayName}…";
        try
        {
            var (exit, _, stderr) = await RunInstaBoxCliAsync(["start", machine.DisplayName, "--no-wait"], ResolveInstaBoxApiKey(), 60);
            if (exit != 0) throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? "Could not start the machine." : stderr.Trim());
            await RefreshInstaBoxFleetAsync();
        }
        catch (Exception err)
        {
            settings.InstaBoxStatus.Text = err.Message;
            SetInstaBoxFleetBusy(false);
        }
    }

    private async Task CreateInstaBoxMachineAsync(bool deploy)
    {
        string name = settings.InstaBoxCreateName.Text.Trim();
        string template = SelectedInstaBoxGpu();
        SetInstaBoxFleetBusy(true);
        settings.InstaBoxStatus.Text = deploy ? "Creating a GPU machine…" : "Creating InstaBox machine…";
        try
        {
            string[] args = InstaBoxFleet.CreateArguments(name, template);
            var (exit, stdout, stderr) = await RunInstaBoxCliAsync(args, ResolveInstaBoxApiKey(), 180);
            if (exit != 0) throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? stdout.Trim() : stderr.Trim());
            var created = InstaBoxFleet.ParseMachines(stdout).FirstOrDefault();
            if (!deploy)
            {
                settings.InstaBoxStatus.Text = created == null ? "Machine created." : $"Created {created.DisplayName}.";
                await RefreshInstaBoxFleetAsync();
                return;
            }
            if (created == null) throw new InvalidOperationException("InstaBox created the machine but returned no details.");
            await DeployInstaBoxMachineAsync(created);
        }
        catch (Exception err)
        {
            settings.InstaBoxStatus.Text = err.Message;
            SetInstaBoxFleetBusy(false);
        }
    }

    private async Task DeployInstaBoxMachineAsync(InstaBoxMachine machine)
    {
        string? source = GpuServerDirectory();
        if (source == null)
        {
            settings.InstaBoxStatus.Text = "BlinkDive GPU installer files are missing from this build.";
            SetInstaBoxFleetBusy(false);
            return;
        }
        string key = ResolveInstaBoxApiKey();
        string tier = SelectedInstaBoxTier();
        if (!int.TryParse(settings.InstaBoxPort.Text.Trim(), out int port) || port is < 1 or > 65535) port = 8000;
        settings.InstaBoxSandbox.Text = machine.DisplayName;
        settings.InstaBoxInstallLog.Clear();
        AppendInstaBoxLog($"Installing {tier} on {machine.DisplayName}.");
        SetInstaBoxFleetBusy(true);
        try
        {
        if (!machine.IsRunning)
        {
            AppendInstaBoxLog($"Starting {machine.DisplayName} before install…");
            var (startExit, _, startErr) = await RunInstaBoxCliAsync(["start", machine.DisplayName], key, 180);
            if (startExit != 0) throw new InvalidOperationException(string.IsNullOrWhiteSpace(startErr) ? "Could not start the machine." : startErr.Trim());
        }
        var push = await RunInstaBoxCliAsync(
            ["push", machine.DisplayName, source + "/", "/data/blinkdive-ai/src", "-p", "--all"],
            key, 180);
        if (push.ExitCode != 0)
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(push.Stderr) ? "Could not upload the installer." : push.Stderr.Trim());
        string install = $"bash /data/blinkdive-ai/src/install-instabox.sh {tier} {port}";
        await RunInstaBoxLongCommandAsync(machine.DisplayName, install, key);
        var env = await RunInstaBoxCliAsync(
            ["exec", "--timeout", "30", machine.DisplayName, "--", "grep", "^BLINKDIVE_API_KEY=", "/data/blinkdive-ai/.pairing.env"],
            key, 45);
        string bearer = env.Stdout.Split('\n').Select(line => line.Trim())
            .Where(line => line.StartsWith("BLINKDIVE_API_KEY=", StringComparison.Ordinal))
            .Select(line => line["BLINKDIVE_API_KEY=".Length..].Trim())
            .FirstOrDefault() ?? "";
        if (bearer.Length > 0)
        {
            SecretStore.Save("InstaBoxServerToken", bearer);
            settings.LoadSavedInstaBoxServerToken(bearer);
        }
        settings.SaveString("InstaBoxConnectedID", machine.Id);
        SetInstaBoxFleetBusy(false);
        if (!await ConnectInstaBoxMachineAsync(machine))
            throw new InvalidOperationException(settings.InstaBoxStatus.Text);
        }
        catch (Exception err)
        {
            settings.InstaBoxStatus.Text = err.Message;
            SetInstaBoxFleetBusy(false);
        }
    }

    private async Task RunInstaBoxLongCommandAsync(string machine, string command, string key)
    {
        var started = await RunInstaBoxCliAsync(
            ["exec", "--background", "--json", machine, "--", command], key, 60);
        string? job = started.ExitCode == 0 ? InstaBoxFleet.JobId(started.Stdout) : null;
        if (job != null)
        {
            AppendInstaBoxLog("Install started. Waiting for the machine to finish.");
            var deadline = DateTime.UtcNow.AddMinutes(30);
            while (DateTime.UtcNow < deadline)
            {
                var logs = await RunInstaBoxCliAsync(["jobs", "logs", machine, job], key, 30);
                if (!string.IsNullOrWhiteSpace(logs.Stdout))
                {
                    settings.InstaBoxInstallLog.Text = logs.Stdout;
                    settings.InstaBoxInstallLog.ScrollToEnd();
                }
                var wait = await RunInstaBoxCliAsync(["jobs", "wait", machine, job, "--timeout", "2s"], key, 15);
                if (wait.ExitCode == 0)
                {
                    AppendInstaBoxLog("Install finished.");
                    return;
                }
                if (wait.ExitCode != 124)
                    throw new InvalidOperationException(string.IsNullOrWhiteSpace(wait.Stderr)
                        ? "Installation failed. Check the machine log before retrying." : wait.Stderr.Trim());
                await Task.Delay(2000);
            }
            throw new InvalidOperationException("The install is still running after 30 minutes. The log above shows how far it got.");
        }
        if (started.ExitCode == 0)
            throw new InvalidOperationException("InstaBox returned no installation job ID. Check the machine before retrying.");
        var direct = await RunInstaBoxCliAsync(["exec", "--timeout", "600", machine, "--", command], key, 620);
        if (direct.ExitCode != 0)
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(direct.Stderr) ? "The remote install failed." : direct.Stderr.Trim());
    }

    private void ConnectNamedInstaBox(InstaBoxMachine machine)
    {
        settings.InstaBoxSandbox.Text = machine.DisplayName;
        _ = ConnectInstaBoxMachineAsync(machine);
    }

    private static string? GpuServerDirectory()
    {
        string bundled = Path.Combine(AppContext.BaseDirectory, "gpu-server");
        if (File.Exists(Path.Combine(bundled, "install-instabox.sh"))) return bundled;
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        for (int i = 0; dir != null && i < 8; i++, dir = dir.Parent)
        {
            string candidate = Path.Combine(dir.FullName, "scripts", "gpu-server");
            if (File.Exists(Path.Combine(candidate, "install-instabox.sh"))) return candidate;
        }
        return null;
    }

    private async Task<bool> RefreshInstaBoxAuthBadgeAsync()
    {
        if (FindInstaBoxCli() == null)
        {
            settings.InstaBoxAuthBadge.Text = "InstaBox CLI is not installed. Click Install CLI, or paste an API key.";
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
                settings.InstaBoxAuthBadge.Text = label;
                settings.InstaBoxAuthBadge.Foreground = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(62, 207, 142));
                settings.LoginInstaBox.Content = "Sign in again";
                await RefreshInstaBoxFleetAsync();
                return true;
            }
        }
        catch (Exception) { }
        settings.InstaBoxAuthBadge.Text = "Not signed in. Click Sign in, or paste an InstaBox API key.";
        settings.InstaBoxAuthBadge.Foreground = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(245, 158, 11));
        settings.LoginInstaBox.Content = "Sign in";
        return false;
    }

    private async void LoginInstaBoxGuided(object sender, RoutedEventArgs e)
    {
        string? cli = FindInstaBoxCli();
        if (cli == null)
        {
            settings.InstaBoxAuthBadge.Text = "InstaBox CLI is not installed. Click Install CLI, or paste an API key.";
            settings.InstaBoxStatus.Text = "Install the InstaBox CLI first, or paste an API key.";
            return;
        }
        settings.LoginInstaBox.IsEnabled = false;
        try
        {
            if (await RefreshInstaBoxAuthBadgeAsync())
            {
                var reLogin = MessageBox.Show(
                    settings,
                    "This PC is already signed in to InstaBox. Sign in again to switch accounts?",
                    "InstaBox",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Question);
                if (reLogin != MessageBoxResult.Yes)
                {
                    settings.InstaBoxStatus.Text = "Already signed in. Your machines are listed below.";
                    return;
                }
            }

            var psi = new ProcessStartInfo("cmd.exe")
            {
                UseShellExecute = true,
                Arguments = $"/k \"\"{cli}\" login\""
            };
            Process.Start(psi);
            settings.InstaBoxAuthBadge.Text = "Finish sign-in in the browser, then return here.";
            settings.InstaBoxStatus.Text = "Waiting for InstaBox sign-in…";

            // Auto-poll whoami so the UI flips to green the moment sign-in completes.
            for (int i = 0; i < 60; i++)
            {
                await Task.Delay(2000);
                if (!settings.IsVisible) break;
                if (await RefreshInstaBoxAuthBadgeAsync())
                {
                    settings.InstaBoxStatus.Text = "Signed in. Loading your machines.";
                    await RefreshInstaBoxFleetAsync();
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
        string cli = FindInstaBoxCli() ?? throw new InvalidOperationException("InstaBox CLI not found. Click Install CLI.");
        var info = CreateInstaBoxStartInfo(cli, args, apiKey, redirect: true);
        using var proc = Process.Start(info) ?? throw new InvalidOperationException("Could not start InstaBox CLI.");
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(timeoutSeconds));
        try
        {
            var stdoutTask = proc.StandardOutput.ReadToEndAsync(cts.Token);
            var stderrTask = proc.StandardError.ReadToEndAsync(cts.Token);
            await Task.WhenAll(stdoutTask, stderrTask);
            await proc.WaitForExitAsync(cts.Token);
            return (proc.ExitCode, stdoutTask.Result, stderrTask.Result);
        }
        catch (OperationCanceledException)
        {
            try { if (!proc.HasExited) proc.Kill(entireProcessTree: true); } catch (Exception) { }
            throw new InvalidOperationException("The InstaBox command timed out.");
        }
    }

    private static ProcessStartInfo CreateInstaBoxStartInfo(string cli, IEnumerable<string> args, string apiKey, bool redirect)
    {
        bool script = cli.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase) || cli.EndsWith(".bat", StringComparison.OrdinalIgnoreCase);
        var info = new ProcessStartInfo(script ? "cmd.exe" : cli)
        {
            UseShellExecute = false,
            RedirectStandardOutput = redirect,
            RedirectStandardError = redirect,
            CreateNoWindow = true
        };
        if (script)
        {
            info.ArgumentList.Add("/d");
            info.ArgumentList.Add("/c");
            info.ArgumentList.Add(cli);
        }
        foreach (string arg in args) info.ArgumentList.Add(arg);
        if (script)
        {
            // A GUI restarted from an automation session can inherit an old PATH.
            // Only add the conventional installed Node directory if node.exe exists.
            string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            string nodeDir = Path.Combine(programFiles, "nodejs");
            if (File.Exists(Path.Combine(nodeDir, "node.exe")))
            {
                string existingPath = info.EnvironmentVariables["PATH"] ?? "";
                if (!existingPath.Split(';').Any(p => p.Trim('"').Equals(nodeDir, StringComparison.OrdinalIgnoreCase)))
                    info.EnvironmentVariables["PATH"] = nodeDir + ";" + existingPath;
            }
        }
        if (apiKey.Length > 0) info.EnvironmentVariables["INSTABOX_API_KEY"] = apiKey;
        info.EnvironmentVariables["INSTABOX_QUIET"] = "1";
        return info;
    }

    private async Task InstallInstaBoxCliAsync()
    {
        if (FindInstaBoxCli() != null)
        {
            settings.InstaBoxStatus.Text = "InstaBox CLI is already installed.";
            await RefreshInstaBoxAuthBadgeAsync();
            return;
        }
        SetInstaBoxFleetBusy(true);
        settings.InstaBoxStatus.Text = "Installing InstaBox CLI…";
        try
        {
            var info = new ProcessStartInfo("cmd.exe")
            {
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            info.ArgumentList.Add("/d");
            info.ArgumentList.Add("/c");
            info.ArgumentList.Add("npm install -g instabox");
            using var proc = Process.Start(info) ?? throw new InvalidOperationException("Could not start npm.");
            string stderr = await proc.StandardError.ReadToEndAsync();
            await proc.WaitForExitAsync();
            if (proc.ExitCode != 0 || FindInstaBoxCli() == null)
                throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? "Install Node.js, then try Install CLI again." : stderr.Trim());
            settings.InstaBoxStatus.Text = "InstaBox CLI is ready.";
            await RefreshInstaBoxAuthBadgeAsync();
        }
        catch (Exception err)
        {
            settings.InstaBoxStatus.Text = err.Message;
        }
        finally
        {
            SetInstaBoxFleetBusy(false);
        }
    }

    private async Task TestInstaBoxSpeedAsync()
    {
        if (!IsInstaBoxTunnelRunning() || instaBoxTunnelPort is not { } port)
        {
            settings.InstaBoxStatus.Text = "Connect a machine before testing speed.";
            return;
        }
        SetInstaBoxFleetBusy(true);
        settings.InstaBoxStatus.Text = "Testing model speed…";
        try
        {
            string? bearer = InstaBoxBearer();
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(90));
            using var req = new System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Post, $"http://127.0.0.1:{port}/benchmark/throughput");
            if (!string.IsNullOrWhiteSpace(bearer))
                req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", bearer);
            req.Content = System.Net.Http.Json.JsonContent.Create(new { rounds = 8 });
            using var resp = await ChatModel.Client.SendAsync(req, cts.Token);
            string body = await resp.Content.ReadAsStringAsync(cts.Token);
            if (!resp.IsSuccessStatusCode)
                throw new InvalidOperationException("The speed test did not return a result.");
            using var doc = System.Text.Json.JsonDocument.Parse(body);
            var root = doc.RootElement;
            string family = root.TryGetProperty("family", out var fam) ? fam.GetString() ?? "model" : "model";
            double p50 = root.TryGetProperty("p50_ms", out var a) && a.TryGetDouble(out double p50v) ? p50v : 0;
            double p95 = root.TryGetProperty("p95_ms", out var b) && b.TryGetDouble(out double p95v) ? p95v : 0;
            if (root.TryGetProperty("decisions_per_sec", out var dps) && dps.TryGetDouble(out double decisions))
                settings.InstaBoxStatus.Text = $"{family} · {decisions:0.0} decisions/s · p50 {p50:0} ms · p95 {p95:0} ms";
            else
            {
                double tokens = root.TryGetProperty("tokens_per_sec", out var tps) && tps.TryGetDouble(out double tok) ? tok : 0;
                settings.InstaBoxStatus.Text = $"{family} · {tokens:0.0} tok/s · p50 {p50:0} ms · p95 {p95:0} ms";
            }
        }
        catch (Exception err)
        {
            settings.InstaBoxStatus.Text = err.Message;
        }
        finally
        {
            SetInstaBoxFleetBusy(false);
        }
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
        string? bearer)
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

        settings.Models.ItemsSource = new[] { vlmModel };
        settings.Models.SelectedItem = vlmModel;
        settings.Models.Visibility = Visibility.Visible;
        settings.InstaBoxQuickSummary.Text = $"Active · {gpu} ({sandbox}) · {vlmModel}";
    }

    private void OnUseInstaBoxModelRequested(string modelId)
    {
        if (!instaBoxVerified || instaBoxTunnelPort is not { } port || string.IsNullOrWhiteSpace(modelId)) return;
        var models = (settings.InstaBoxModelList.ItemsSource as IEnumerable<InstaBoxModelRow>)?
            .Where(row => row.CanUse).ToArray() ?? [];
        var selected = models.FirstOrDefault(row => row.Name.Equals(modelId, StringComparison.OrdinalIgnoreCase));
        if (selected == null) return;
        string gpu = instaBoxTunnelGpu ?? "GPU";
        string machine = instaBoxTunnelSandbox ?? settings.InstaBoxSandbox.Text.Trim();
        if (selected.IsLaya)
            ActivateInstaBoxLaya(port, selected.Name, gpu, machine, InstaBoxBearer());
        else
            ActivateInstaBoxModel(port, selected.Name, gpu, machine, InstaBoxBearer());
        UpdateInstaBoxChoices(models);
        settings.InstaBoxStatus.Text = $"Active model switched to InstaBox · {modelId}.";
        RefreshDiagnostics();
    }

    private void UpdateInstaBoxChoices(IEnumerable<InstaBoxModelRow> rows)
    {
        if (activeProviderId != "instabox") return;
        string? current = model switch { LayaModel laya => laya.ModelId, ChatModel chat => chat.ModelId, _ => null };
        var choices = rows.Where(row => row.CanUse).Select(row => row.Name)
            .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        settings.Models.ItemsSource = choices;
        settings.Models.SelectedItem = current;
        settings.Models.Visibility = choices.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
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
            SetInstaBoxSpeechAvailable(false);
            settings.InstaBoxModelsCard.SetResourceReference(System.Windows.Controls.Border.BorderBrushProperty, "Outline");
            settings.InstaBoxModelList.ItemsSource = null;
            settings.InstaBoxModelsHint.Text = "Install a model on a machine to see what is already there.";
            settings.InstaBoxPairBanner.Visibility = Visibility.Collapsed;
            settings.InstaBoxAuditCard.Visibility = Visibility.Collapsed;
            instaBoxAuditTcs?.TrySetResult(false);
            instaBoxAuditTcs = null;
        }
    }

    private void SetInstaBoxSpeechAvailable(bool available)
    {
        settings.InstaBoxSpeechRow.Visibility = available ? Visibility.Visible : Visibility.Collapsed;
        if (!available && settings.UseInstaBoxSpeech.IsChecked == true)
        {
            settings.UseInstaBoxSpeech.IsChecked = false;
            if (liveMic != null || remoteRecorder != null) Cancel("InstaBox speech disconnected.");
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
            settings.InstaBoxModelsHint.Text = "Install a model on a machine to see what is already there.";
            return;
        }
        settings.RefreshInstaBoxModels.IsEnabled = false;
        settings.InstaBoxModelsHint.Text = "Checking installed models on InstaBox…";
        try
        {
            string? bearer = !string.IsNullOrWhiteSpace(bearerOverride) ? bearerOverride : InstaBoxBearer();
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
                if (hr.TryGetProperty("laya_model", out var laya) && laya.ValueKind == System.Text.Json.JsonValueKind.String && !string.IsNullOrWhiteSpace(laya.GetString()))
                    rows.Add(new InstaBoxModelRow(laya.GetString()!, "Laya", "loaded"));
                if (hr.TryGetProperty("asr_model", out var asr) && asr.ValueKind == System.Text.Json.JsonValueKind.String && !string.IsNullOrWhiteSpace(asr.GetString()))
                    rows.Add(new InstaBoxModelRow(asr.GetString()!, "ASR", "loaded"));
                settings.InstaBoxModelsHint.Text = $"Verified · {rows.Count} active model(s) (update server.py via install-instabox.sh to inspect cached models & install new ones).";
            }
            if (!instaBoxVerified || instaBoxTunnelPort != port) return;
            settings.InstaBoxModelList.ItemsSource = rows;
            SetInstaBoxSpeechAvailable(rows.Any(row => row.RoleLabel.Equals("ASR", StringComparison.OrdinalIgnoreCase)
                && row.StatusLabel.Equals("loaded", StringComparison.OrdinalIgnoreCase)));
            UpdateInstaBoxChoices(rows);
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
        int idx = Math.Clamp(settings.InstaBoxDeployTier.SelectedIndex, 0, InstaBoxEvaluator.Presets.Length - 1);
        var preset = InstaBoxEvaluator.Presets[idx];
        var confirm = MessageBox.Show(
            settings,
            $"Download and install '{preset.Tier}' on your InstaBox machine?\n\n" +
            $"• Desktop: {(preset.Tier.StartsWith("laya") ? "convaiinnovations/laya" : preset.Vlm.Length > 0 ? preset.Vlm : "(disabled)")}\n" +
            $"• ASR: {(preset.Asr.Length > 0 ? preset.Asr : "(disabled)")}\n" +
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
            string? bearer = InstaBoxBearer();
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
        int? port = instaBoxTunnelPort;
        instaBoxTunnel = null;
        instaBoxTunnelPort = null;
        instaBoxTunnelSandbox = null;
        instaBoxTunnelGpu = null;
        asrCoordinator?.ResetRemoteCircuit();
        RemoteAsr.ResetLanguageCompatibilityCache();
        if (activeProviderId == "instabox") Disconnect(clearSavedKey: false);
        if (port.HasValue && settings.AsrUrl.Text == $"http://127.0.0.1:{port}/v1/audio/transcriptions")
            settings.AsrUrl.Clear();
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
            settings.InstaBoxQuickSummary.Text = "Authorize once. BlinkDive then creates the machine, installs the model, opens the tunnel, and connects.";
        if (settings.ToggleInstaBoxTunnel != null)
            settings.ToggleInstaBoxTunnel.Content = "Connect";
        if (settings.DisconnectInstaBoxMachine != null)
            settings.DisconnectInstaBoxMachine.Visibility = Visibility.Collapsed;
        settings.SaveString("InstaBoxConnectedID", "");
        if (settings.InstaBoxMachineRows != null)
            RenderInstaBoxMachines(lastInstaBoxMachines);
    }

    private async void ToggleInstaBoxTunnelAsync(object sender, RoutedEventArgs e)
    {
        if (IsInstaBoxTunnelRunning())
        {
            StopInstaBoxTunnel();
            settings.InstaBoxStatus.Text = "Disconnected from InstaBox.";
            RefreshDiagnostics();
            return;
        }

        string sandbox = settings.InstaBoxSandbox.Text.Trim();
        var machine = lastInstaBoxMachines.FirstOrDefault(item =>
            item.DisplayName.Equals(sandbox, StringComparison.OrdinalIgnoreCase) ||
            item.Id.Equals(sandbox, StringComparison.OrdinalIgnoreCase));
        if (machine == null)
        {
            settings.InstaBoxStatus.Text = "Pick a machine from the list, or create one.";
            return;
        }
        await ConnectInstaBoxMachineAsync(machine);
    }

    private async Task<bool> ConnectInstaBoxMachineAsync(InstaBoxMachine machine)
    {
        if (IsInstaBoxTunnelRunning() &&
            string.Equals(instaBoxTunnelSandbox, machine.DisplayName, StringComparison.OrdinalIgnoreCase))
            return true;
        if (IsInstaBoxTunnelRunning()) StopInstaBoxTunnel();

        string? cli = FindInstaBoxCli();
        if (cli == null)
        {
            settings.InstaBoxStatus.Text = "InstaBox CLI is not installed. Click Install CLI.";
            return false;
        }
        if (!int.TryParse(settings.InstaBoxPort.Text.Trim(), out int port) || port is < 1 or > 65535)
        {
            settings.InstaBoxStatus.Text = "Enter a valid tunnel port.";
            return false;
        }

        settings.InstaBoxSandbox.Text = machine.DisplayName;
        settings.ToggleInstaBoxTunnel.IsEnabled = false;
        SetInstaBoxFleetBusy(true);
        Process? proc = null;
        try
        {
            string key = ResolveInstaBoxApiKey();
            settings.InstaBoxStatus.Text = $"Connecting to {machine.DisplayName}…";
            var (whoExit, _, whoErr) = await RunInstaBoxCliAsync(["whoami", "--json"], key, timeoutSeconds: 12);
            if (whoExit != 0)
                throw new InvalidOperationException(string.IsNullOrWhiteSpace(whoErr) ? "Sign in to InstaBox first." : whoErr.Trim());

            int remotePort = port;

            string bearer = await ReadRemoteServerKeyAsync(machine.DisplayName, key);
            if (bearer.Length == 0)
                bearer = settings.InstaBoxServerToken.Password.Trim();
            if (bearer.Length == 0)
                bearer = SecretStore.Load("InstaBoxServerToken") ?? "";

            settings.InstaBoxStatus.Text = $"Opening the tunnel to {machine.DisplayName}…";
            port = InstaBoxTunnel.SelectLocalPort(remotePort);
            proc = StartInstaBoxTunnel(cli, machine.DisplayName, port, remotePort, key);
            instaBoxTunnel = proc;
            instaBoxTunnelPort = port;
            instaBoxTunnelSandbox = machine.DisplayName;

            settings.InstaBoxStatus.Text = $"Waiting for the model server on {machine.DisplayName}…";
            var health = await WaitForInstaBoxHealthAsync(proc, port);
            if (health == null || proc.HasExited)
            {
                string detail = proc.HasExited ? "The tunnel closed before the model server answered." : "No BlinkDive model server answered on this machine.";
                throw new InvalidOperationException(detail + " Click Deploy & connect to install the selected model.");
            }

            if (bearer.Length > 0)
            {
                SecretStore.Save("InstaBoxServerToken", bearer);
                settings.LoadSavedInstaBoxServerToken(bearer);
            }

            string gpu = health.Gpu;
            instaBoxTunnelGpu = gpu;
            settings.SaveString("InstaBoxConnectedID", machine.Id);
            bool hasSpeech = !string.IsNullOrWhiteSpace(health.Asr);
            SetInstaBoxSpeechAvailable(hasSpeech);
            // Preserve a previously enabled GPU voice setting without overwriting a custom ASR URL.
            if (settings.AsrUrl.Text == $"http://127.0.0.1:{port}/v1/audio/transcriptions" ||
                settings.AsrUrl.Text == $"http://127.0.0.1:{remotePort}/v1/audio/transcriptions")
            {
                settings.AsrUrl.Clear();
                settings.UseInstaBoxSpeech.IsChecked = hasSpeech;
            }
            settings.DisconnectInstaBoxMachine.Visibility = Visibility.Visible;

            if (!string.IsNullOrWhiteSpace(health.Vlm))
            {
                ActivateInstaBoxModel(port, health.Vlm, gpu, machine.DisplayName, bearer);
            }
            else if (!string.IsNullOrWhiteSpace(health.Laya))
            {
                ActivateInstaBoxLaya(port, health.Laya, gpu, machine.DisplayName, bearer);
            }
            else
            {
                settings.InstaBoxQuickSummary.Text = $"Connected · {gpu} ({machine.DisplayName}) · speech model";
            }

            proc.Exited += (_, _) => Dispatcher.InvokeAsync(() =>
            {
                if (instaBoxTunnel != proc) return;
                StopInstaBoxTunnel();
                settings.InstaBoxStatus.Text = "InstaBox tunnel closed. Reconnect your GPU machine.";
                RefreshDiagnostics();
            });
            proc.EnableRaisingEvents = true;
            settings.InstaBoxStatus.Text = $"Connected · 127.0.0.1:{port} → {machine.DisplayName}:{remotePort}";
            SetInstaBoxModelsUnlocked(true);
            await RefreshInstaBoxModelsAsync(bearer);
            RenderInstaBoxMachines(lastInstaBoxMachines);
            RefreshDiagnostics();
            return true;
        }
        catch (Exception err)
        {
            if (proc != null && instaBoxTunnel == proc) StopInstaBoxTunnel();
            settings.InstaBoxStatus.Text = err.Message;
            RefreshDiagnostics();
            return false;
        }
        finally
        {
            settings.ToggleInstaBoxTunnel.IsEnabled = true;
            SetInstaBoxFleetBusy(false);
        }
    }

    private void ActivateInstaBoxLaya(int port, string layaModel, string gpu, string sandbox, string? bearer)
    {
        // Migrate earlier builds which wrote Laya into the chat-completions fields.
        if (Preferences.ReadString("VisionProviderId") == "instabox" ||
            settings.VisionModel.Text.Equals(layaModel, StringComparison.OrdinalIgnoreCase))
        {
            settings.VisionModel.Clear();
            settings.VisionUrl.Clear();
            settings.SaveString("VisionProviderId", "");
        }
        var client = new LayaModel(
            $"http://127.0.0.1:{port}/v1/systemone",
            layaModel,
            bearer,
            $"InstaBox · {layaModel}");
        Connected(client, "instabox", $"Encrypted SSH tunnel · {gpu} ({sandbox}) · Laya");
        settings.SaveString("ActiveProviderId", "instabox");
        settings.SaveString("ActiveProviderModel", layaModel);
        settings.Models.ItemsSource = new[] { layaModel };
        settings.Models.SelectedItem = layaModel;
        settings.Models.Visibility = Visibility.Visible;
        settings.InstaBoxQuickSummary.Text = $"Active · {gpu} ({sandbox}) · {layaModel}";
    }

    private static Process StartInstaBoxTunnel(string cli, string sandbox, int localPort, int remotePort, string key)
    {
        var info = CreateInstaBoxStartInfo(cli, ["port-forward", sandbox, $"{localPort}:{remotePort}"], key, redirect: true);
        var proc = Process.Start(info) ?? throw new InvalidOperationException("Could not start the InstaBox tunnel.");
        proc.OutputDataReceived += (_, _) => { };
        proc.ErrorDataReceived += (_, _) => { };
        proc.BeginOutputReadLine();
        proc.BeginErrorReadLine();
        return proc;
    }

    private async Task<InstaBoxHealth?> WaitForInstaBoxHealthAsync(Process proc, int port)
    {
        var healthUri = new Uri($"http://127.0.0.1:{port}/health");
        var sw = Stopwatch.StartNew();
        while (sw.Elapsed < TimeSpan.FromSeconds(18))
        {
            if (proc.HasExited) return null;
            try
            {
                using var probeCts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
                // The public health endpoint needs no bearer while the tunnel starts.
                using var req = new System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Get, healthUri);
                using var resp = await ChatModel.Client.SendAsync(req, probeCts.Token);
                if (resp.IsSuccessStatusCode)
                {
                    using var doc = await System.Text.Json.JsonDocument.ParseAsync(await resp.Content.ReadAsStreamAsync(probeCts.Token), cancellationToken: probeCts.Token);
                    var root = doc.RootElement;
                    return new InstaBoxHealth(
                        root.TryGetProperty("gpu", out var g) ? g.GetString() ?? "GPU" : "GPU",
                        root.TryGetProperty("vlm_model", out var v) ? v.GetString() ?? "" : "",
                        root.TryGetProperty("laya_model", out var l) ? l.GetString() ?? "" : "",
                        root.TryGetProperty("asr_model", out var a) ? a.GetString() ?? "" : "");
                }
            }
            catch (Exception) { }
            await Task.Delay(400);
        }
        return null;
    }

    private async Task<string> ReadRemoteServerKeyAsync(string machine, string key)
    {
        try
        {
            var env = await RunInstaBoxCliAsync(
                ["exec", "--timeout", "30", machine, "--", "grep", "^BLINKDIVE_API_KEY=", "/data/blinkdive-ai/.pairing.env"],
                key, 45);
            return env.Stdout.Split('\n').Select(line => line.Trim())
                .Where(line => line.StartsWith("BLINKDIVE_API_KEY=", StringComparison.Ordinal))
                .Select(line => line["BLINKDIVE_API_KEY=".Length..].Trim())
                .FirstOrDefault() ?? "";
        }
        catch (Exception)
        {
            return "";
        }
    }

    private sealed record InstaBoxHealth(string Gpu, string Vlm, string Laya, string Asr);


    private void ApplyInstaBoxLoopbackUrls(object sender, RoutedEventArgs e)
    {
        if (!int.TryParse(settings.InstaBoxPort.Text.Trim(), out int port) || port is < 1 or > 65535)
        {
            settings.InstaBoxStatus.Text = "Enter a valid port (1–65535).";
            return;
        }
        int remotePort = port;
        // A manually forwarded port can already be listening when the user fills these URLs.
        port = instaBoxTunnelPort ?? remotePort;
        settings.VisionUrl.Text = $"http://127.0.0.1:{port}/v1/chat/completions";
        settings.AsrUrl.Text = $"http://127.0.0.1:{port}/v1/audio/transcriptions";
        string sandbox = settings.InstaBoxSandbox.Text.Trim();
        settings.InstaBoxStatus.Text = string.IsNullOrWhiteSpace(sandbox)
            ? $"Filled loopback URLs for port {port}. Start your tunnel, then test in Models."
            : $"Filled loopback URLs for port {port}. Forward with: instabox port-forward {sandbox} {port}:{remotePort}";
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
        conversationMemory.PendingQuestion = null;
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
        if (activeProviderId == "instabox")
        {
            // WPF raises SelectionChanged for programmatic binding as well as user input.
            if (model is LayaModel laya && selected.Equals(laya.ModelId, StringComparison.OrdinalIgnoreCase) ||
                model is ChatModel chat && selected.Equals(chat.ModelId, StringComparison.OrdinalIgnoreCase))
                return;
            OnUseInstaBoxModelRequested(selected);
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
        settings.Pair.Content = settings.T("Disconnect", "中斷連線", "断开连接");
        settings.Interfaces.ItemsSource = addresses;
        settings.Interfaces.SelectedIndex = 0;
    }

    private void StopPhone()
    {
        CloseServer();
        settings.Interfaces.ItemsSource = null;
        settings.Pair.Content = settings.T("Pair iPhone", "配對 iPhone", "配对 iPhone");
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
