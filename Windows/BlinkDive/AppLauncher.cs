using Microsoft.Win32;

namespace BlinkDive;

internal sealed record AppResolution(
    string ProcessName,
    string ExecutablePath,
    string[] WindowHints,
    bool UseShellExecute = false,
    string? DisplayName = null);

internal static class AppLauncher
{
    private static readonly object CacheGate = new();
    private static Dictionary<string, string>? startMenuCache;
    private static DateTimeOffset startMenuCachedAt;

    private static readonly Dictionary<string, (string Process, string[] Hints, Func<string?> Target, bool Shell, string Display)> Builtins =
        new(StringComparer.OrdinalIgnoreCase)
        {
            // Windows System Settings (singular, plural, EN/ZH-CN/ZH-TW)
            ["setting"] = ("SystemSettings", ["Settings", "设置", "設定", "ApplicationFrameHost"], () => "ms-settings:", true, "Settings"),
            ["settings"] = ("SystemSettings", ["Settings", "设置", "設定", "ApplicationFrameHost"], () => "ms-settings:", true, "Settings"),
            ["system settings"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),
            ["windows settings"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),
            ["pc settings"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),
            ["preferences"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),
            ["设置"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),
            ["設定"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),
            ["系统设置"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),
            ["系統設定"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),
            ["电脑设置"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),
            ["電腦設定"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:", true, "Settings"),

            // Direct Windows Settings deep links
            ["display settings"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:display", true, "Display Settings"),
            ["显示设置"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:display", true, "Display Settings"),
            ["bluetooth"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:bluetooth", true, "Bluetooth Settings"),
            ["bluetooth settings"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:bluetooth", true, "Bluetooth Settings"),
            ["蓝牙"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:bluetooth", true, "Bluetooth Settings"),
            ["藍牙"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:bluetooth", true, "Bluetooth Settings"),
            ["wifi"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:network-wifi", true, "Wi-Fi Settings"),
            ["wi-fi"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:network-wifi", true, "Wi-Fi Settings"),
            ["wifi settings"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:network-wifi", true, "Wi-Fi Settings"),
            ["网络设置"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:network-wifi", true, "Network Settings"),
            ["sound settings"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:sound", true, "Sound Settings"),
            ["声音设置"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:sound", true, "Sound Settings"),
            ["personalization"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:personalization", true, "Personalization"),
            ["个性化"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:personalization", true, "Personalization"),
            ["windows update"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:windowsupdate", true, "Windows Update"),
            ["系统更新"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:windowsupdate", true, "Windows Update"),
            ["apps settings"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:appsfeatures", true, "Installed Apps"),
            ["privacy settings"] = ("SystemSettings", ["Settings", "设置", "設定"], () => "ms-settings:privacy", true, "Privacy Settings"),
            ["store"] = ("WinStore.App", ["Microsoft Store", "Store"], () => "ms-windows-store:", true, "Microsoft Store"),
            ["microsoft store"] = ("WinStore.App", ["Microsoft Store", "Store"], () => "ms-windows-store:", true, "Microsoft Store"),
            ["应用商店"] = ("WinStore.App", ["Microsoft Store", "Store"], () => "ms-windows-store:", true, "Microsoft Store"),
            ["商店"] = ("WinStore.App", ["Microsoft Store", "Store"], () => "ms-windows-store:", true, "Microsoft Store"),

            // Browsers
            ["chrome"] = ("chrome", ["Google Chrome", "chrome"], () => FirstExisting(ChromePaths()), false, "Google Chrome"),
            ["google chrome"] = ("chrome", ["Google Chrome", "chrome"], () => FirstExisting(ChromePaths()), false, "Google Chrome"),
            ["谷歌浏览器"] = ("chrome", ["Google Chrome", "chrome"], () => FirstExisting(ChromePaths()), false, "Google Chrome"),
            ["谷歌瀏覽器"] = ("chrome", ["Google Chrome", "chrome"], () => FirstExisting(ChromePaths()), false, "Google Chrome"),
            ["browser"] = ("chrome", ["Google Chrome", "Microsoft Edge", "chrome", "msedge"], () => FirstExisting(ChromePaths()) ?? FirstExisting(EdgePaths()), false, "Browser"),
            ["edge"] = ("msedge", ["Microsoft Edge", "msedge"], () => FirstExisting(EdgePaths()), false, "Microsoft Edge"),
            ["microsoft edge"] = ("msedge", ["Microsoft Edge", "msedge"], () => FirstExisting(EdgePaths()), false, "Microsoft Edge"),
            ["msedge"] = ("msedge", ["Microsoft Edge", "msedge"], () => FirstExisting(EdgePaths()), false, "Microsoft Edge"),
            ["firefox"] = ("firefox", ["Firefox", "firefox"], () => FirstExisting(FirefoxPaths()), false, "Firefox"),
            ["火狐"] = ("firefox", ["Firefox", "firefox"], () => FirstExisting(FirefoxPaths()), false, "Firefox"),

            // Core Windows Tools
            ["notepad"] = ("notepad", ["Notepad", "记事本", "記事本", "notepad"], () => Path.Combine(Environment.SystemDirectory, "notepad.exe"), false, "Notepad"),
            ["记事本"] = ("notepad", ["Notepad", "记事本", "記事本", "notepad"], () => Path.Combine(Environment.SystemDirectory, "notepad.exe"), false, "Notepad"),
            ["記事本"] = ("notepad", ["Notepad", "记事本", "記事本", "notepad"], () => Path.Combine(Environment.SystemDirectory, "notepad.exe"), false, "Notepad"),
            ["explorer"] = ("explorer", ["File Explorer", "文件资源管理器", "檔案總管", "explorer"], () => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"), false, "File Explorer"),
            ["file explorer"] = ("explorer", ["File Explorer", "文件资源管理器", "檔案總管", "explorer"], () => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"), false, "File Explorer"),
            ["files"] = ("explorer", ["File Explorer", "文件资源管理器", "檔案總管", "explorer"], () => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"), false, "File Explorer"),
            ["文件资源管理器"] = ("explorer", ["File Explorer", "文件资源管理器", "檔案總管", "explorer"], () => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"), false, "File Explorer"),
            ["檔案總管"] = ("explorer", ["File Explorer", "文件资源管理器", "檔案總管", "explorer"], () => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"), false, "File Explorer"),
            ["calc"] = ("CalculatorApp", ["Calculator", "计算器", "計算機"], () => Path.Combine(Environment.SystemDirectory, "calc.exe"), false, "Calculator"),
            ["calculator"] = ("CalculatorApp", ["Calculator", "计算器", "計算機"], () => Path.Combine(Environment.SystemDirectory, "calc.exe"), false, "Calculator"),
            ["计算器"] = ("CalculatorApp", ["Calculator", "计算器", "計算機"], () => Path.Combine(Environment.SystemDirectory, "calc.exe"), false, "Calculator"),
            ["計算機"] = ("CalculatorApp", ["Calculator", "计算器", "計算機"], () => Path.Combine(Environment.SystemDirectory, "calc.exe"), false, "Calculator"),
            ["terminal"] = ("WindowsTerminal", ["Windows Terminal", "PowerShell", "Terminal", "Command Prompt"], () => FirstExisting(TerminalPaths()) ?? Path.Combine(Environment.SystemDirectory, "cmd.exe"), false, "Terminal"),
            ["windows terminal"] = ("WindowsTerminal", ["Windows Terminal", "PowerShell", "Terminal"], () => FirstExisting(TerminalPaths()) ?? Path.Combine(Environment.SystemDirectory, "cmd.exe"), false, "Windows Terminal"),
            ["wt"] = ("WindowsTerminal", ["Windows Terminal", "PowerShell"], () => FirstExisting(TerminalPaths()), false, "Windows Terminal"),
            ["终端"] = ("WindowsTerminal", ["Windows Terminal", "PowerShell", "Terminal"], () => FirstExisting(TerminalPaths()) ?? Path.Combine(Environment.SystemDirectory, "cmd.exe"), false, "Terminal"),
            ["終端機"] = ("WindowsTerminal", ["Windows Terminal", "PowerShell", "Terminal"], () => FirstExisting(TerminalPaths()) ?? Path.Combine(Environment.SystemDirectory, "cmd.exe"), false, "Terminal"),
            ["powershell"] = ("pwsh", ["PowerShell", "Windows PowerShell"], () => FindOnPath("pwsh.exe") ?? Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe"), false, "PowerShell"),
            ["cmd"] = ("cmd", ["Command Prompt", "cmd"], () => Path.Combine(Environment.SystemDirectory, "cmd.exe"), false, "Command Prompt"),
            ["command prompt"] = ("cmd", ["Command Prompt", "cmd"], () => Path.Combine(Environment.SystemDirectory, "cmd.exe"), false, "Command Prompt"),
            ["命令提示符"] = ("cmd", ["Command Prompt", "cmd"], () => Path.Combine(Environment.SystemDirectory, "cmd.exe"), false, "Command Prompt"),
            ["task manager"] = ("Taskmgr", ["Task Manager", "任务管理器", "工作管理員"], () => Path.Combine(Environment.SystemDirectory, "taskmgr.exe"), true, "Task Manager"),
            ["任务管理器"] = ("Taskmgr", ["Task Manager", "任务管理器", "工作管理員"], () => Path.Combine(Environment.SystemDirectory, "taskmgr.exe"), true, "Task Manager"),
            ["工作管理員"] = ("Taskmgr", ["Task Manager", "任务管理器", "工作管理員"], () => Path.Combine(Environment.SystemDirectory, "taskmgr.exe"), true, "Task Manager"),
            ["paint"] = ("mspaint", ["Paint", "画图", "小畫家"], () => Path.Combine(Environment.SystemDirectory, "mspaint.exe"), false, "Paint"),
            ["画图"] = ("mspaint", ["Paint", "画图", "小畫家"], () => Path.Combine(Environment.SystemDirectory, "mspaint.exe"), false, "Paint"),
            ["小畫家"] = ("mspaint", ["Paint", "画图", "小畫家"], () => Path.Combine(Environment.SystemDirectory, "mspaint.exe"), false, "Paint"),
            ["control panel"] = ("explorer", ["Control Panel", "控制面板", "控制台"], () => Path.Combine(Environment.SystemDirectory, "control.exe"), true, "Control Panel"),
            ["控制面板"] = ("explorer", ["Control Panel", "控制面板", "控制台"], () => Path.Combine(Environment.SystemDirectory, "control.exe"), true, "Control Panel"),
            ["控制台"] = ("explorer", ["Control Panel", "控制面板", "控制台"], () => Path.Combine(Environment.SystemDirectory, "control.exe"), true, "Control Panel"),

            // Popular desktop apps (resolved dynamically if installed)
            ["vscode"] = ("Code", ["Visual Studio Code", "Code"], () => FirstExisting(VsCodePaths()) ?? FindStartMenu("Visual Studio Code"), true, "Visual Studio Code"),
            ["vs code"] = ("Code", ["Visual Studio Code", "Code"], () => FirstExisting(VsCodePaths()) ?? FindStartMenu("Visual Studio Code"), true, "Visual Studio Code"),
            ["visual studio code"] = ("Code", ["Visual Studio Code", "Code"], () => FirstExisting(VsCodePaths()) ?? FindStartMenu("Visual Studio Code"), true, "Visual Studio Code"),
            ["code"] = ("Code", ["Visual Studio Code", "Code"], () => FirstExisting(VsCodePaths()) ?? FindStartMenu("Visual Studio Code"), true, "Visual Studio Code"),
            ["wechat"] = ("WeChat", ["WeChat", "微信"], () => FindStartMenu("WeChat") ?? FindStartMenu("微信") ?? FindAppPath("WeChat.exe"), true, "WeChat"),
            ["微信"] = ("WeChat", ["WeChat", "微信"], () => FindStartMenu("微信") ?? FindStartMenu("WeChat") ?? FindAppPath("WeChat.exe"), true, "WeChat"),
            ["qq"] = ("QQ", ["QQ"], () => FindStartMenu("QQ") ?? FindAppPath("QQ.exe"), true, "QQ"),
            ["spotify"] = ("Spotify", ["Spotify"], () => FindStartMenu("Spotify") ?? FindAppPath("Spotify.exe"), true, "Spotify"),
            ["discord"] = ("Discord", ["Discord"], () => FindStartMenu("Discord") ?? FindAppPath("Discord.exe"), true, "Discord"),
            ["slack"] = ("slack", ["Slack"], () => FindStartMenu("Slack") ?? FindAppPath("slack.exe"), true, "Slack"),
            ["telegram"] = ("Telegram", ["Telegram"], () => FindStartMenu("Telegram") ?? FindAppPath("Telegram.exe"), true, "Telegram"),
            ["steam"] = ("steam", ["Steam"], () => FindStartMenu("Steam") ?? FindAppPath("steam.exe"), true, "Steam"),
            ["notion"] = ("Notion", ["Notion"], () => FindStartMenu("Notion") ?? FindAppPath("Notion.exe"), true, "Notion"),
            ["obsidian"] = ("Obsidian", ["Obsidian"], () => FindStartMenu("Obsidian") ?? FindAppPath("Obsidian.exe"), true, "Obsidian"),
            ["feishu"] = ("Feishu", ["Feishu", "Lark", "飞书"], () => FindStartMenu("Feishu") ?? FindStartMenu("飞书") ?? FindStartMenu("Lark"), true, "Feishu"),
            ["飞书"] = ("Feishu", ["Feishu", "Lark", "飞书"], () => FindStartMenu("飞书") ?? FindStartMenu("Feishu") ?? FindStartMenu("Lark"), true, "Feishu"),
            ["dingtalk"] = ("DingTalk", ["DingTalk", "钉钉"], () => FindStartMenu("DingTalk") ?? FindStartMenu("钉钉"), true, "DingTalk"),
            ["钉钉"] = ("DingTalk", ["DingTalk", "钉钉"], () => FindStartMenu("钉钉") ?? FindStartMenu("DingTalk"), true, "DingTalk"),
            ["word"] = ("WINWORD", ["Word", "Microsoft Word"], () => FindAppPath("winword.exe") ?? FindStartMenu("Word"), true, "Microsoft Word"),
            ["excel"] = ("EXCEL", ["Excel", "Microsoft Excel"], () => FindAppPath("excel.exe") ?? FindStartMenu("Excel"), true, "Microsoft Excel"),
            ["powerpoint"] = ("POWERPNT", ["PowerPoint", "Microsoft PowerPoint"], () => FindAppPath("powerpnt.exe") ?? FindStartMenu("PowerPoint"), true, "Microsoft PowerPoint"),
            ["outlook"] = ("OUTLOOK", ["Outlook", "Microsoft Outlook"], () => FindAppPath("outlook.exe") ?? FindStartMenu("Outlook"), true, "Outlook"),
            ["zoom"] = ("Zoom", ["Zoom"], () => FindStartMenu("Zoom") ?? FindAppPath("Zoom.exe"), true, "Zoom"),
            ["teams"] = ("ms-teams", ["Microsoft Teams", "Teams"], () => FindStartMenu("Microsoft Teams") ?? FindStartMenu("Teams"), true, "Microsoft Teams"),
            ["cursor"] = ("Cursor", ["Cursor"], () => FindStartMenu("Cursor") ?? FindAppPath("Cursor.exe"), true, "Cursor"),
        };

    private static string? FirstExisting(IEnumerable<string> paths) => paths.FirstOrDefault(File.Exists);

    private static string[] ChromePaths() =>
    [
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Google", "Chrome", "Application", "chrome.exe"),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "Google", "Chrome", "Application", "chrome.exe"),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Google", "Chrome", "Application", "chrome.exe"),
    ];

    private static string[] EdgePaths() =>
    [
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "Microsoft", "Edge", "Application", "msedge.exe"),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Microsoft", "Edge", "Application", "msedge.exe"),
    ];

    private static string[] FirefoxPaths() =>
    [
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Mozilla Firefox", "firefox.exe"),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "Mozilla Firefox", "firefox.exe"),
    ];

    private static string[] TerminalPaths() =>
    [
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "WindowsApps", "wt.exe"),
    ];

    private static string[] VsCodePaths() =>
    [
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Microsoft VS Code", "Code.exe"),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Microsoft VS Code", "Code.exe"),
    ];

    private static string? FindOnPath(string exeName)
    {
        string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
        foreach (string dir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            try
            {
                string candidate = Path.Combine(dir.Trim(), exeName);
                if (File.Exists(candidate)) return candidate;
            }
            catch (Exception) { }
        }
        return null;
    }

    private static string? FindAppPath(string exeName)
    {
        if (!exeName.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) exeName += ".exe";
        foreach (string root in new[]
        {
            $@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\App Paths\{exeName}",
            $@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\{exeName}"
        })
        {
            try
            {
                if (Registry.GetValue(root, "", null) is string raw)
                {
                    string cleaned = raw.Trim().Trim('"');
                    if (File.Exists(cleaned)) return cleaned;
                }
            }
            catch (Exception) { }
        }
        return null;
    }

    private static Dictionary<string, string> GetStartMenuIndex()
    {
        lock (CacheGate)
        {
            if (startMenuCache != null && DateTimeOffset.UtcNow - startMenuCachedAt < TimeSpan.FromSeconds(30))
                return startMenuCache;
            var index = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            string[] roots =
            [
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu), "Programs"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.StartMenu), "Programs"),
                Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
            ];
            foreach (string root in roots)
            {
                if (!Directory.Exists(root)) continue;
                try
                {
                    foreach (string file in Directory.EnumerateFiles(root, "*.lnk", SearchOption.AllDirectories))
                    {
                        string name = Path.GetFileNameWithoutExtension(file);
                        if (string.IsNullOrWhiteSpace(name)) continue;
                        if (name.Contains("uninstall", StringComparison.OrdinalIgnoreCase) ||
                            name.Contains("blinkdive", StringComparison.OrdinalIgnoreCase))
                            continue;
                        index.TryAdd(name, file);
                    }
                }
                catch (Exception) { }
            }
            startMenuCache = index;
            startMenuCachedAt = DateTimeOffset.UtcNow;
            return index;
        }
    }

    private static string? FindStartMenu(string query)
    {
        string key = NormalizeAppName(query);
        if (key.Length == 0) return null;
        var index = GetStartMenuIndex();
        if (index.TryGetValue(key, out string? exact)) return exact;
        var exactNorm = index.FirstOrDefault(kv => NormalizeAppName(kv.Key).Equals(key, StringComparison.OrdinalIgnoreCase));
        if (!string.IsNullOrEmpty(exactNorm.Value)) return exactNorm.Value;
        // An installed-app lookup is exact. Partial/fuzzy matches may only
        // be surfaced as suggestions by the intent router.
        return null;
    }

    private static string NormalizeAppName(string raw) =>
        TargetClassifier.CleanAppTarget(raw);

    internal static bool TryBrowserRequest(string query, out string? process)
    {
        string name = NormalizeAppName(query);
        process = null;
        if (name.Equals("browser", StringComparison.OrdinalIgnoreCase)) return true;
        if (!Builtins.TryGetValue(name, out var app) || !IsBrowser(app.Process)) return false;
        process = app.Process;
        return true;
    }

    internal static AppResolution? Resolve(string app)
    {
        string trimmed = NormalizeAppName(app);
        if (trimmed.Length == 0 || trimmed.Length > 120) return null;
        if (trimmed.Equals("blinkdive", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("BlinkDive cannot launch or target itself.");

        // 1. Built-in aliases, Windows Settings URIs & common desktop apps
        if (Builtins.TryGetValue(trimmed, out var alias))
        {
            string? target = alias.Target();
            if (!string.IsNullOrWhiteSpace(target) && (alias.Shell || File.Exists(target)))
                return new AppResolution(alias.Process, target, alias.Hints, alias.Shell, alias.Display);
        }

        // 2. Direct path to an .exe or .lnk only inside standard installed application roots
        if (File.Exists(trimmed) &&
            (Path.GetExtension(trimmed).Equals(".exe", StringComparison.OrdinalIgnoreCase) ||
             Path.GetExtension(trimmed).Equals(".lnk", StringComparison.OrdinalIgnoreCase)))
        {
            string full = Path.GetFullPath(trimmed);
            if (!IsTrustedInstallPath(full))
                throw new InvalidOperationException("Only apps from installed system, Program Files, Start Menu, or user Programs folders can be launched.");
            string procName = Path.GetFileNameWithoutExtension(full);
            if (procName.Equals("BlinkDive", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("BlinkDive cannot launch or target itself.");
            bool isShortcut = Path.GetExtension(full).Equals(".lnk", StringComparison.OrdinalIgnoreCase);
            return new AppResolution(procName, full, [procName], isShortcut, procName);
        }

        // 3. Windows Start Menu shortcuts (.lnk) — discovers ANY installed app on this PC!
        if (FindStartMenu(trimmed) is { } lnkPath)
        {
            string shortcutName = Path.GetFileNameWithoutExtension(lnkPath);
            return new AppResolution(shortcutName, lnkPath, [shortcutName, trimmed], UseShellExecute: true, DisplayName: shortcutName);
        }

        // 4. Windows Registry App Paths (e.g. winword.exe, excel.exe, notepad++.exe, etc.)
        if (!trimmed.Contains(' ') && FindAppPath(trimmed) is { } regPath)
        {
            string procName = Path.GetFileNameWithoutExtension(regPath);
            return new AppResolution(procName, regPath, [procName, trimmed], UseShellExecute: false, DisplayName: procName);
        }

        return null;
    }

    internal static string? ResolveFuzzyName(string app)
    {
        string cleaned = NormalizeAppName(app);
        if (cleaned.Length < 3 || cleaned.Length > 40) return null;
        if (Resolve(cleaned) != null) return cleaned;
        string lower = cleaned.ToLowerInvariant();
        // Common ASR homophones for browsers
        if (lower is "crumb" or "crome" or "chome" or "google crumb" or "google crome")
            return "Chrome";
        if (lower is "note pad" or "notepd")
            return "Notepad";
        var candidates = Builtins.Keys.Concat(GetStartMenuIndex().Keys).Distinct(StringComparer.OrdinalIgnoreCase);
        string? best = TargetClassifier.FuzzyPickBest(cleaned, candidates, minSimilarity: 0.78);
        return best != null && Resolve(best) != null ? best : null;
    }

    internal static bool CanResolveOrRunning(string app)
    {
        string cleaned = NormalizeAppName(app);
        if (cleaned.Length == 0 || cleaned.Equals("blinkdive", StringComparison.OrdinalIgnoreCase)) return false;
        try
        {
            if (Resolve(cleaned) != null) return true;
        }
        catch (InvalidOperationException) { return false; }
        return FindRunningApplication(cleaned, null) != null;
    }

    // App identity is the installed executable/process, never the title of a
    // browser tab or document. Window-title matching remains available only
    // to explicit window-selection tools.
    private static WindowSummary? FindRunningApplication(string name, AppResolution? resolved, long? preferredHwnd = null)
    {
        string normalized = NormalizeAppName(name);
        var windows = FrontWindow.ListWindows();
        IEnumerable<WindowSummary> matches;
        if (TryBrowserRequest(normalized, out var browser))
            matches = windows.Where(w => browser == null ? IsBrowser(w.Process) : w.Process.Equals(browser, StringComparison.OrdinalIgnoreCase));
        else
            matches = windows.Where(w => w.Process.Equals(normalized, StringComparison.OrdinalIgnoreCase) ||
                resolved != null && w.Process.Equals(resolved.ProcessName, StringComparison.OrdinalIgnoreCase));
        return matches.OrderByDescending(w => w.Hwnd == preferredHwnd).ThenByDescending(w => w.Active)
            .ThenBy(w => w.Minimized).FirstOrDefault();
    }

    internal static string[] GetAvailableAppNames()
    {
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var kv in Builtins.Values)
            names.Add(kv.Display);
        foreach (var key in GetStartMenuIndex().Keys)
            names.Add(key);
        return names.OrderBy(n => n, StringComparer.OrdinalIgnoreCase).Take(140).ToArray();
    }

    internal static bool IsBrowser(string processName) =>
        processName.Equals("chrome", StringComparison.OrdinalIgnoreCase) ||
        processName.Equals("msedge", StringComparison.OrdinalIgnoreCase) ||
        processName.Equals("firefox", StringComparison.OrdinalIgnoreCase);

    private static bool IsTrustedInstallPath(string fullPath)
    {
        string[] roots =
        [
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
            Environment.GetFolderPath(Environment.SpecialFolder.System),
            Environment.GetFolderPath(Environment.SpecialFolder.Windows),
            Environment.GetFolderPath(Environment.SpecialFolder.StartMenu),
            Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs")
        ];
        foreach (string root in roots)
        {
            if (string.IsNullOrWhiteSpace(root)) continue;
            string prefix = Path.GetFullPath(root).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
            if (fullPath.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }

    internal static async Task<(FrontWindow Window, bool Launched)> LaunchOrSwitchAsync(
        string app, string? url, bool newWindow, TimeSpan timeout, CancellationToken token, long? preferredHwnd = null)
    {
        string? validUrl = null;
        if (!string.IsNullOrWhiteSpace(url))
        {
            validUrl = Command.NormalizeUrl(url)
                ?? throw new InvalidOperationException("Only valid http:// or https:// URLs are allowed.");
        }

        string cleaned = NormalizeAppName(app);
        var resolved = Resolve(cleaned);
        var existing = FindRunningApplication(cleaned, resolved, preferredHwnd);
        if (validUrl != null)
        {
            bool browserRequest = TryBrowserRequest(cleaned, out _) || resolved != null && IsBrowser(resolved.ProcessName);
            if (!browserRequest)
                throw new InvalidOperationException("A URL requires an explicitly named browser application.");
            if (existing != null && !newWindow)
            {
                var win = FrontWindow.ReadAllowMinimized((nint)existing.Hwnd)
                    ?? throw new InvalidOperationException("The requested browser window closed.");
                var navigated = await BrowserNavigation.NavigateAsync(validUrl, win, token);
                return (navigated, false);
            }
        }

        // For specific ms-settings: subpages (e.g. ms-settings:bluetooth), still invoke the URI so Settings navigates!
        bool isSettingsSubpage = resolved != null &&
            resolved.ExecutablePath.StartsWith("ms-settings:", StringComparison.OrdinalIgnoreCase) &&
            resolved.ExecutablePath.Length > "ms-settings:".Length;

        if (existing != null && !newWindow && validUrl == null && !isSettingsSubpage)
        {
            var activated = await FrontWindow.ActivateWindowAsync((nint)existing.Hwnd, token);
            return (activated, false);
        }

        if (resolved == null)
            throw new InvalidOperationException($"App “{app}” is not running and could not be found in Start Menu or installed apps.");

        var knownBefore = FrontWindow.ListWindows().Select(w => w.Hwnd).ToHashSet();
        var start = new ProcessStartInfo(resolved.ExecutablePath) { UseShellExecute = resolved.UseShellExecute };
        if (validUrl != null && !resolved.UseShellExecute && IsBrowser(resolved.ProcessName))
        {
            if (newWindow || existing != null)
                start.ArgumentList.Add("--new-window");
            start.ArgumentList.Add(validUrl);
        }
        else if (newWindow && !resolved.UseShellExecute && IsBrowser(resolved.ProcessName))
        {
            start.ArgumentList.Add("--new-window");
        }
        using var proc = Process.Start(start);
        // Note: ShellExecute of UWP URIs like ms-settings: may return null process handle while still launching the UWP host.

        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < timeout)
        {
            token.ThrowIfCancellationRequested();
            var allNow = FrontWindow.ListWindows();
            var candidates = allNow
                .Where(w => w.Process.Equals(resolved.ProcessName, StringComparison.OrdinalIgnoreCase) ||
                            resolved.WindowHints.Any(h => w.Process.Equals(h, StringComparison.OrdinalIgnoreCase)) ||
                            !knownBefore.Contains(w.Hwnd) && resolved.UseShellExecute &&
                                resolved.WindowHints.Any(h=>w.Title.Equals(h,StringComparison.OrdinalIgnoreCase)))
                .ToList();
            nint fg = Native.GetForegroundWindow();
            var picked = candidates.FirstOrDefault(w => !knownBefore.Contains(w.Hwnd))
                         ?? (validUrl == null ? candidates.FirstOrDefault(w=>!newWindow && (nint)w.Hwnd==fg) : null);
            if (picked != null)
            {
                var activated = await FrontWindow.ActivateWindowAsync((nint)picked.Hwnd, token);
                if (validUrl != null)
                    activated = await BrowserNavigation.NavigateAsync(validUrl,activated,token);
                return (activated, true);
            }
            await Task.Delay(150, token);
        }
        throw new InvalidOperationException($"Timed out waiting for “{resolved.DisplayName ?? app}” window.");
    }

    internal static void OpenUrlDefault(string rawUrl)
    {
        string url = Command.NormalizeUrl(rawUrl)
            ?? throw new InvalidOperationException("Only valid http:// or https:// URLs are allowed.");
        Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
    }

    internal static void OpenMapsSearch(string query)
    {
        string uri = "bingmaps:?where=" + Uri.EscapeDataString(query);
        Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true });
    }
}
