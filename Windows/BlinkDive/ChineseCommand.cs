using System.Linq;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal static class ChineseCommand
{
    private static readonly char[] Punctuation = ['。', '！', '？', '，', '.', ',', '!', '?'];

    internal static bool ContainsChinese(string text) =>
        text.Any(character => character is >= '\u4e00' and <= '\u9fff');

    internal static string? Rewrite(string text)
    {
        if (!ContainsChinese(text)) return null;
        string trimmed = text.Trim();
        if (trimmed.StartsWith("请") || trimmed.StartsWith("請"))
        {
            if (trimmed.Length > 1)
                trimmed = trimmed[1..].TrimStart(' ', '，', ',', '：', ':');
        }
        // Keep literal text intact even if it contains sequence connectors.
        string core = trimmed.Trim(Punctuation);
        if (Remainder(core, "输入") is { Length: > 0 } typed) return "type " + typed;
        if (Remainder(core, "輸入") is { Length: > 0 } typedTrad) return "type " + typedTrad;
        if (Remainder(core, "打字") is { Length: > 0 } typedAgain) return "type " + typedAgain;
        if (trimmed.Contains("然后") || trimmed.Contains("接着") || trimmed.Contains("然後") || trimmed.Contains("接著"))
        {
            string[] parts = Regex.Split(trimmed, "然后|接着|然後|接著");
            var rewritten = parts.Select(part => RewriteAtom(part.Trim()) ?? part.Trim())
                .Where(part => part.Length > 0)
                .ToArray();
            return rewritten.Length >= 2 ? string.Join(" then ", rewritten) : RewriteAtom(trimmed);
        }
        return RewriteAtom(trimmed);
    }

    private static string? RewriteAtom(string text)
    {
        string trimmed = text.Trim().Trim(Punctuation);
        string flat = trimmed.Replace(" ", "");
        if (flat is "停止" or "取消" or "停" or "停下来" or "停下" or "停下來") return "stop";
        if (flat is "向下滚动" or "往下滚" or "向下滚" or "向下滾動" or "往下滾" or "向下滾" or "往下滑") return "scroll down";
        if (flat is "向上滚动" or "往上滚" or "向上滚" or "向上滾動" or "往上滾" or "向上滾" or "往上滑") return "scroll up";
        if (Remainder(trimmed, "输入") is { Length: > 0 } typed) return "type " + typed;
        if (Remainder(trimmed, "輸入") is { Length: > 0 } typedTrad) return "type " + typedTrad;
        if (Remainder(trimmed, "打字") is { Length: > 0 } typedAgain) return "type " + typedAgain;
        foreach (string launchMarker in new[] { "启动", "啟動", "切换到", "切換到" })
        {
            if (Remainder(trimmed, launchMarker) is { Length: > 0 } appLabel)
                return "launch " + appLabel;
        }
        foreach (string openMarker in new[] { "打开", "打開" })
        {
            if (Remainder(trimmed, openMarker) is { Length: > 0 } appLabel && IsKnownAppName(appLabel))
                return "launch " + appLabel;
        }
        foreach (string marker in new[] { "点击", "點擊", "点一下", "點一下", "按下", "选择", "選擇", "打开", "打開", "按", "点", "點" })
        {
            if (Remainder(trimmed, marker) is { Length: > 0 } label) return "click " + label;
        }
        if (flat == "打印") return "click 打印";
        if (Remainder(trimmed, "打印") is { Length: > 0 } printed) return "click " + printed;
        if (Remainder(trimmed, "查找") is { Length: > 0 } found) return "find " + found;
        if (Remainder(trimmed, "找到") is { Length: > 0 } foundAgain) return "find " + foundAgain;
        return null;
    }

    private static bool IsKnownAppName(string label)
    {
        string key = label.Trim().ToLowerInvariant();
        return key is "chrome" or "google chrome" or "谷歌浏览器" or "谷歌瀏覽器"
            or "edge" or "microsoft edge" or "firefox" or "火狐"
            or "notepad" or "记事本" or "記事本"
            or "explorer" or "file explorer" or "文件资源管理器" or "檔案總管"
            or "calc" or "calculator" or "计算器" or "計算機";
    }

    private static string? Remainder(string text, string marker)
    {
        int index = 0;
        foreach (char expected in marker)
        {
            while (index < text.Length && char.IsWhiteSpace(text[index])) index++;
            if (index >= text.Length || text[index] != expected) return null;
            index++;
        }
        return text[index..].Trim().Trim(Punctuation);
    }
}
