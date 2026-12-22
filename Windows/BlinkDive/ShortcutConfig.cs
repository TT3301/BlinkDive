using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace BlinkDive;

[Flags]
internal enum ShortcutModifiers
{
    None = 0,
    Alt = 1,
    Ctrl = 2,
    Shift = 4,
    Win = 8
}

internal sealed record ShortcutBinding(ShortcutModifiers Modifiers, string Key, string Source = "default")
{
    public const uint ModAlt = 0x0001;
    public const uint ModControl = 0x0002;
    public const uint ModShift = 0x0004;
    public const uint ModWin = 0x0008;
    public const uint ModNoRepeat = 0x4000;

    public static readonly ShortcutBinding BlinkDiveDefault = new(ShortcutModifiers.Ctrl | ShortcutModifiers.Alt, "Space", "default");
    public static readonly ShortcutBinding SkydiveDefault = new(ShortcutModifiers.Ctrl | ShortcutModifiers.Shift, "Space", "skydive");

    public uint Win32Modifiers
    {
        get
        {
            uint mod = ModNoRepeat;
            if (Modifiers.HasFlag(ShortcutModifiers.Alt)) mod |= ModAlt;
            if (Modifiers.HasFlag(ShortcutModifiers.Ctrl)) mod |= ModControl;
            if (Modifiers.HasFlag(ShortcutModifiers.Shift)) mod |= ModShift;
            if (Modifiers.HasFlag(ShortcutModifiers.Win)) mod |= ModWin;
            return mod;
        }
    }

    public uint? VirtualKey => ShortcutConfig.TryGetVirtualKey(Key, out uint vk) ? vk : null;

    public bool IsValid =>
        Modifiers != ShortcutModifiers.None &&
        VirtualKey.HasValue &&
        !IsDisallowedSystemChord(Modifiers, Key);

    public string Format(bool spaced = true)
    {
        var parts = new List<string>(4);
        if (Modifiers.HasFlag(ShortcutModifiers.Ctrl)) parts.Add("Ctrl");
        if (Modifiers.HasFlag(ShortcutModifiers.Alt)) parts.Add("Alt");
        if (Modifiers.HasFlag(ShortcutModifiers.Shift)) parts.Add("Shift");
        if (Modifiers.HasFlag(ShortcutModifiers.Win)) parts.Add("Win");
        parts.Add(ShortcutConfig.NormalizeKeyName(Key) ?? Key);
        return string.Join(spaced ? " + " : "+", parts);
    }

    public string Serialize() => Format(spaced: false);

    private static bool IsDisallowedSystemChord(ShortcutModifiers mods, string rawKey)
    {
        string key = ShortcutConfig.NormalizeKeyName(rawKey) ?? rawKey;
        if (string.Equals(key, "Escape", StringComparison.OrdinalIgnoreCase)) return true;
        if (mods == ShortcutModifiers.Alt && string.Equals(key, "F4", StringComparison.OrdinalIgnoreCase)) return true;
        if (mods == ShortcutModifiers.Win && string.Equals(key, "L", StringComparison.OrdinalIgnoreCase)) return true;
        if (mods == (ShortcutModifiers.Ctrl | ShortcutModifiers.Alt) && string.Equals(key, "Delete", StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }
}

internal sealed record ChatGPTShortcutResult(bool Found, ShortcutBinding? Binding, string? SourcePath, string Message);

/// <summary>
/// Parses, validates, persists, and (only with explicit user permission) imports
/// global toggle shortcuts from local ChatGPT / Codex configuration files.
/// </summary>
internal static class ShortcutConfig
{
    private static readonly Dictionary<string, uint> KeyTable = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Space"] = 0x20,
        ["Enter"] = 0x0D,
        ["Return"] = 0x0D,
        ["Tab"] = 0x09,
        ["Slash"] = 0xBF,
        ["/"] = 0xBF,
        ["Backslash"] = 0xDC,
        ["\\"] = 0xDC,
        ["Backquote"] = 0xC0,
        ["`"] = 0xC0,
        ["Semicolon"] = 0xBA,
        [";"] = 0xBA,
        ["Comma"] = 0xBC,
        [","] = 0xBC,
        ["Period"] = 0xBE,
        ["."] = 0xBE
    };

    static ShortcutConfig()
    {
        for (char c = 'A'; c <= 'Z'; c++)
            KeyTable[c.ToString()] = c;
        for (char c = '0'; c <= '9'; c++)
            KeyTable[c.ToString()] = c;
        for (int i = 1; i <= 12; i++)
            KeyTable[$"F{i}"] = (uint)(0x70 + (i - 1));
    }

    private static readonly string[] PreferredJsonKeys =
    [
        "openSkydive",
        "skydiveShortcut",
        "skydive_shortcut",
        "skydiveHotkey",
        "skydive_hotkey",
        "companionWindowHotkey",
        "companion_window_hotkey",
        "companionShortcut",
        "globalShortcut",
        "global_shortcut",
        "toggleShortcut",
        "hotkey",
        "shortcut"
    ];

    public static string? NormalizeKeyName(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        string trimmed = raw.Trim();
        return trimmed.ToLowerInvariant() switch
        {
            " " or "space" or "spacebar" => "Space",
            "return" or "enter" => "Enter",
            "tab" => "Tab",
            "esc" or "escape" => "Escape",
            "slash" or "oem2" or "/" => "/",
            "backslash" or "oem5" or "\\" => "\\",
            "backquote" or "grave" or "tilde" or "oem3" or "`" => "`",
            "comma" or "oemcomma" or "," => ",",
            "period" or "dot" or "oemperiod" or "." => ".",
            "semicolon" or "oem1" or ";" => ";",
            "del" or "delete" => "Delete",
            _ when trimmed.Length == 1 && char.IsAsciiLetterOrDigit(trimmed[0]) => char.ToUpperInvariant(trimmed[0]).ToString(),
            _ when Regex.IsMatch(trimmed, "^[Ff]([1-9]|1[0-2])$") => "F" + trimmed[1..],
            _ when Regex.IsMatch(trimmed, "^Key([A-Za-z])$") => char.ToUpperInvariant(trimmed[3]).ToString(),
            _ when Regex.IsMatch(trimmed, "^Digit([0-9])$") => trimmed[5..],
            _ => null
        };
    }

    public static bool TryGetVirtualKey(string? key, out uint vk)
    {
        vk = 0;
        string? normalized = NormalizeKeyName(key);
        if (normalized == null) return false;
        return KeyTable.TryGetValue(normalized, out vk);
    }

    public static bool TryParse(string? spec, string source, out ShortcutBinding? binding)
    {
        binding = null;
        if (string.IsNullOrWhiteSpace(spec)) return false;

        string cleaned = spec.Trim()
            .Replace("⌃", "Ctrl+")
            .Replace("⌥", "Alt+")
            .Replace("⇧", "Shift+")
            .Replace("⌘", "Win+")
            .Replace("CommandOrControl", "Ctrl", StringComparison.OrdinalIgnoreCase)
            .Replace("CmdOrCtrl", "Ctrl", StringComparison.OrdinalIgnoreCase);

        string[] tokens = cleaned.Split(['+', '-', ' '], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (tokens.Length < 2) return false;

        var mods = ShortcutModifiers.None;
        string? key = null;

        foreach (string rawToken in tokens)
        {
            switch (rawToken.ToLowerInvariant())
            {
                case "ctrl":
                case "control":
                case "ctl":
                    mods |= ShortcutModifiers.Ctrl;
                    break;
                case "alt":
                case "option":
                case "opt":
                    mods |= ShortcutModifiers.Alt;
                    break;
                case "shift":
                    mods |= ShortcutModifiers.Shift;
                    break;
                case "win":
                case "windows":
                case "meta":
                case "super":
                case "cmd":
                case "command":
                    mods |= ShortcutModifiers.Win;
                    break;
                default:
                    if (key != null) return false;
                    string? normalized = NormalizeKeyName(rawToken);
                    if (normalized == null) return false;
                    key = normalized;
                    break;
            }
        }

        if (mods == ShortcutModifiers.None || key == null) return false;
        var candidate = new ShortcutBinding(mods, key, source);
        if (!candidate.IsValid) return false;
        binding = candidate;
        return true;
    }

    /// <summary>
    /// Extracts a shortcut from JSON content belonging to ChatGPT desktop app config files.
    /// Does not modify any file and never reads credential/token fields.
    /// </summary>
    public static ShortcutBinding? TryExtractFromJson(string json)
    {
        if (string.IsNullOrWhiteSpace(json) || json.Length > 256 * 1024) return null;
        try
        {
            using var doc = JsonDocument.Parse(json);
            return SearchJsonElement(doc.RootElement, 0, preferredContext: false);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>
    /// Extracts a Skydive / companion shortcut from ~/.codex/config.toml if present.
    /// </summary>
    public static ShortcutBinding? TryExtractFromToml(string toml)
    {
        if (string.IsNullOrWhiteSpace(toml) || toml.Length > 128 * 1024) return null;
        bool inRelevantSection = false;
        foreach (string rawLine in toml.Split('\n'))
        {
            string line = rawLine.Trim();
            if (line.Length == 0 || line.StartsWith('#')) continue;
            if (line.StartsWith('[') && line.EndsWith(']'))
            {
                string section = line[1..^1].Trim().ToLowerInvariant();
                inRelevantSection = section.Contains("skydive") || section.Contains("keybinding") || section.Contains("shortcut") || section.Contains("companion");
                continue;
            }
            var eq = line.IndexOf('=');
            if (eq <= 0) continue;
            string key = line[..eq].Trim().ToLowerInvariant();
            string value = line[(eq + 1)..].Trim().Trim('"', '\'');
            bool keyMatches = key is "open_skydive" or "skydive_shortcut" or "skydive_hotkey" or "companion_window_hotkey" or "toggle_shortcut" or "hotkey" or "shortcut"
                || (inRelevantSection && key is "toggle" or "open" or "summon" or "activate");
            if (keyMatches && TryParse(value, "chatgpt", out var parsed) && parsed != null)
                return parsed;
        }
        return null;
    }

    private static ShortcutBinding? SearchJsonElement(JsonElement element, int depth, bool preferredContext)
    {
        if (depth > 5) return null;
        if (element.ValueKind != JsonValueKind.Object) return null;

        // First pass: look directly for known Skydive / companion keys.
        foreach (string wanted in PreferredJsonKeys)
        {
            foreach (var prop in element.EnumerateObject())
            {
                if (!prop.Name.Equals(wanted, StringComparison.OrdinalIgnoreCase)) continue;
                if (prop.Value.ValueKind == JsonValueKind.String &&
                    TryParse(prop.Value.GetString(), "chatgpt", out var parsed) && parsed != null)
                {
                    return parsed;
                }
                if (prop.Value.ValueKind == JsonValueKind.Object &&
                    TryExtractStructuredChord(prop.Value) is { } structured)
                {
                    return structured;
                }
            }
        }

        // Second pass: descend into skydive/shortcut/keybindings/companion/settings nodes.
        foreach (var prop in element.EnumerateObject())
        {
            if (prop.Value.ValueKind != JsonValueKind.Object) continue;
            string name = prop.Name.ToLowerInvariant();
            bool interesting = preferredContext ||
                name.Contains("skydive") ||
                name.Contains("shortcut") ||
                name.Contains("hotkey") ||
                name.Contains("keybinding") ||
                name.Contains("companion") ||
                name is "app" or "settings" or "preferences" or "integrations";
            if (!interesting) continue;
            if (SearchJsonElement(prop.Value, depth + 1, name.Contains("skydive") || name.Contains("companion")) is { } found)
                return found;
        }

        return null;
    }

    private static ShortcutBinding? TryExtractStructuredChord(JsonElement obj)
    {
        var mods = ShortcutModifiers.None;
        string? key = null;
        if (obj.TryGetProperty("key", out var k) && k.ValueKind == JsonValueKind.String)
            key = k.GetString();
        if (obj.TryGetProperty("modifiers", out var m) && m.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in m.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.String) continue;
                switch (item.GetString()?.ToLowerInvariant())
                {
                    case "ctrl":
                    case "control": mods |= ShortcutModifiers.Ctrl; break;
                    case "alt":
                    case "option": mods |= ShortcutModifiers.Alt; break;
                    case "shift": mods |= ShortcutModifiers.Shift; break;
                    case "win":
                    case "meta":
                    case "super":
                    case "cmd":
                    case "command": mods |= ShortcutModifiers.Win; break;
                }
            }
        }
        else
        {
            if (ReadBool(obj, "ctrl") || ReadBool(obj, "control")) mods |= ShortcutModifiers.Ctrl;
            if (ReadBool(obj, "alt") || ReadBool(obj, "option")) mods |= ShortcutModifiers.Alt;
            if (ReadBool(obj, "shift")) mods |= ShortcutModifiers.Shift;
            if (ReadBool(obj, "win") || ReadBool(obj, "meta") || ReadBool(obj, "super")) mods |= ShortcutModifiers.Win;
        }
        if (mods == ShortcutModifiers.None || string.IsNullOrWhiteSpace(key)) return null;
        string? norm = NormalizeKeyName(key);
        if (norm == null) return null;
        var binding = new ShortcutBinding(mods, norm, "chatgpt");
        return binding.IsValid ? binding : null;
    }

    private static bool ReadBool(JsonElement obj, string name) =>
        obj.TryGetProperty(name, out var val) && val.ValueKind == JsonValueKind.True;

    public static IReadOnlyList<string> CandidateConfigFiles()
    {
        var files = new List<string>();
        string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

        if (!string.IsNullOrWhiteSpace(localAppData))
        {
            string packages = Path.Combine(localAppData, "Packages");
            if (Directory.Exists(packages))
            {
                try
                {
                    foreach (string dir in Directory.EnumerateDirectories(packages, "OpenAI.ChatGPT*"))
                    {
                        string localState = Path.Combine(dir, "LocalState");
                        if (!Directory.Exists(localState)) continue;
                        foreach (string name in new[] { "settings.json", "preferences.json", "config.json", "shortcuts.json", "skydive.json" })
                            files.Add(Path.Combine(localState, name));
                    }
                }
                catch (Exception) { }
            }
            files.Add(Path.Combine(localAppData, "OpenAI", "ChatGPT", "settings.json"));
            files.Add(Path.Combine(localAppData, "OpenAI", "ChatGPT", "config.json"));
        }

        if (!string.IsNullOrWhiteSpace(appData))
        {
            files.Add(Path.Combine(appData, "ChatGPT", "settings.json"));
            files.Add(Path.Combine(appData, "ChatGPT", "preferences.json"));
            files.Add(Path.Combine(appData, "OpenAI", "ChatGPT", "settings.json"));
        }

        if (!string.IsNullOrWhiteSpace(home))
        {
            files.Add(Path.Combine(home, ".codex", "config.toml"));
        }

        return files;
    }

    /// <summary>
    /// Opt-in, read-only scan of known ChatGPT / Codex configuration files.
    /// Call ONLY after the user explicitly enables or clicks Import.
    /// </summary>
    public static ChatGPTShortcutResult TryImportFromChatGPT(int lang = 1, IEnumerable<string>? overridePaths = null)
    {
        foreach (string path in overridePaths ?? CandidateConfigFiles())
        {
            try
            {
                if (!File.Exists(path)) continue;
                var info = new FileInfo(path);
                if (info.Length is <= 0 or > 256 * 1024) continue;
                string content = File.ReadAllText(path);
                ShortcutBinding? found = path.EndsWith(".toml", StringComparison.OrdinalIgnoreCase)
                    ? TryExtractFromToml(content)
                    : TryExtractFromJson(content);
                if (found != null)
                {
                    return new ChatGPTShortcutResult(
                        true,
                        found,
                        path,
                        AppUiLocale.T(
                            lang,
                            $"Imported {found.Format()} from ChatGPT configuration.",
                            $"已從 ChatGPT 設定匯入 {found.Format()}。",
                            $"已从 ChatGPT 设置导入 {found.Format()}。"));
                }
            }
            catch (Exception) { }
        }

        return new ChatGPTShortcutResult(
            false,
            null,
            null,
            AppUiLocale.T(
                lang,
                "No exported ChatGPT shortcut was found in local config files. Apply Skydive's default (Ctrl + Shift + Space) or press your preferred shortcut below.",
                "在本地設定檔中找不到可匯入的 ChatGPT 快捷鍵。你可以直接套用 Skydive 預設（Ctrl + Shift + Space），或在下方自訂錄製。",
                "在本地配置文件中未找到可导入的 ChatGPT 快捷键。你可以直接应用 Skydive 默认（Ctrl + Shift + Space），或在下方自定义录制。"));
    }
}
