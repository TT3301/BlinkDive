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
        if (trimmed.Contains("然后") || trimmed.Contains("接着"))
        {
            string[] parts = Regex.Split(trimmed, "然后|接着");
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
        if (flat is "停止" or "取消" or "停" or "停下来" or "停下") return "stop";
        if (flat is "向下滚动" or "往下滚" or "向下滚") return "scroll down";
        if (flat is "向上滚动" or "往上滚" or "向上滚") return "scroll up";
        if (Remainder(trimmed, "输入") is { Length: > 0 } typed) return "type " + typed;
        if (Remainder(trimmed, "打字") is { Length: > 0 } typedAgain) return "type " + typedAgain;
        foreach (string marker in new[] { "点击", "点一下", "按下", "选择", "打开", "按", "点" })
        {
            if (Remainder(trimmed, marker) is { Length: > 0 } label) return "click " + label;
        }
        if (flat == "打印") return "click 打印";
        if (Remainder(trimmed, "打印") is { Length: > 0 } printed) return "click " + printed;
        if (Remainder(trimmed, "查找") is { Length: > 0 } found) return "find " + found;
        if (Remainder(trimmed, "找到") is { Length: > 0 } foundAgain) return "find " + foundAgain;
        return null;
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
