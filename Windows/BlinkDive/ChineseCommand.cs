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
        if (Command.TryLiteralText(text, out string literal)) return "type " + literal;
        if (!ContainsChinese(text)) return null;
        string trimmed = StripPolitePrefix(text.Trim());
        // Keep literal text intact even if it contains sequence connectors.
        string core = trimmed.Trim(Punctuation);
        if (Remainder(core, "输入") is { Length: > 0 } typed) return "type " + typed;
        if (Remainder(core, "輸入") is { Length: > 0 } typedTrad) return "type " + typedTrad;
        if (Remainder(core, "打字") is { Length: > 0 } typedAgain) return "type " + typedAgain;
        if (trimmed.Contains("然后") || trimmed.Contains("接着") || trimmed.Contains("然後") || trimmed.Contains("接著"))
        {
            string[] parts = Regex.Split(trimmed, "然后|接着|然後|接著");
            var rewritten = parts.Select(part => RewriteAtom(StripPolitePrefix(part.Trim())) ?? StripPolitePrefix(part.Trim()))
                .Where(part => part.Length > 0)
                .ToArray();
            return rewritten.Length >= 2 ? string.Join(" then ", rewritten) : RewriteAtom(trimmed);
        }
        return RewriteAtom(trimmed);
    }

    private static string StripPolitePrefix(string text) =>
        TargetClassifier.StripPolitePrefixes(text);

    private static string? RewriteAtom(string text)
    {
        string trimmed = StripPolitePrefix(text).Trim(Punctuation);
        string flat = trimmed.Replace(" ", "");
        if (flat is "停止" or "取消" or "停" or "停下来" or "停下" or "停下來") return "stop";
        var slow = Regex.Match(flat, @"^(?:(?:缓慢|緩慢|慢慢|缓缓|緩緩)(?:向|往)([上下])|(?:向|往)([上下])(?:缓慢|緩慢|慢慢|缓缓|緩緩))(?:滚动|滾動|滚|滾|滑动|滑動|滑)$");
        if (slow.Success) return "scroll " + ((slow.Groups[1].Success ? slow.Groups[1].Value : slow.Groups[2].Value) == "上" ? "up" : "down") + " slowly";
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
        foreach (string openMarker in new[] { "打开", "打開", "开启", "開啟", "访问", "訪問" })
        {
            if (Remainder(trimmed, openMarker) is { Length: > 0 } openLabel)
            {
                if (ResolveKnownAppLaunchName(openLabel) is { } appName) return "launch " + appName;
                if (TargetClassifier.ResolveSite(openLabel) is { } site) return "open " + site.HomeUrl;
            }
        }
        foreach (string marker in new[] { "点击", "點擊", "点一下", "點一下", "点选", "點選", "勾选", "勾選", "按下", "选择", "選擇", "打开", "打開", "按", "点", "點", "选", "選" })
        {
            if (Remainder(trimmed, marker) is { Length: > 0 } label)
            {
                if (marker is "选" or "選" && label[0] is '项' or '項' or '择' or '擇' or '手' or '举' or '舉')
                    continue;
                if (marker is "点" or "點" && label[0] is '赞' or '讚')
                    continue;
                return "click " + label;
            }
        }
        if (flat == "打印") return "click 打印";
        if (Remainder(trimmed, "打印") is { Length: > 0 } printed) return "click " + printed;
        if (Remainder(trimmed, "查找") is { Length: > 0 } found) return "find " + found;
        if (Remainder(trimmed, "找到") is { Length: > 0 } foundAgain) return "find " + foundAgain;
        return null;
    }

    private static string? ResolveKnownAppLaunchName(string label)
    {
        string trimmed = label.Trim().Trim(Punctuation);
        if (IsKnownAppKey(trimmed)) return trimmed;
        string cleaned = TargetClassifier.CleanAppTarget(trimmed);
        return cleaned.Length > 0 && IsKnownAppKey(cleaned) ? cleaned : null;
    }

    private static bool IsKnownAppKey(string label)
    {
        string key = label.Trim().ToLowerInvariant();
        return key is "chrome" or "google chrome" or "谷歌浏览器" or "谷歌瀏覽器"
            or "browser" or "web browser" or "浏览器" or "瀏覽器"
            or "edge" or "microsoft edge" or "msedge" or "firefox" or "火狐"
            or "notepad" or "记事本" or "記事本"
            or "explorer" or "file explorer" or "文件资源管理器" or "檔案總管"
            or "calc" or "calculator" or "计算器" or "計算機"
            or "terminal" or "windows terminal" or "终端" or "終端機"
            or "cmd" or "command prompt" or "命令提示符"
            or "paint" or "画图" or "小畫家"
            or "vscode" or "vs code" or "visual studio code"
            or "discord" or "slack" or "telegram" or "spotify" or "steam"
            or "wechat" or "微信" or "qq" or "feishu" or "飞书" or "dingtalk" or "钉钉"
            or "task manager" or "任务管理器" or "工作管理員"
            or "control panel" or "控制面板" or "控制台"
            or "系统设置" or "系統設定" or "电脑设置" or "電腦設定"
            or "应用商店" or "商店" or "microsoft store";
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
