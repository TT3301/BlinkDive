using System.Text.RegularExpressions;

namespace BlinkDive;

internal sealed record DisplayDirective(int Number, string? Command)
{
    internal static DisplayDirective? Parse(string text)
    {
        const string display = @"(?:the\s+)?(?:(?:screen|monitor|display)\s*([1-9][0-9]?)|(first|second|third|fourth)\s+(?:screen|monitor|display))";
        string value = text.Trim();
        for (int scoped = 0; scoped <= 1; scoped++)
        {
            var pattern = scoped == 0 ? @"^(?:switch\s+to|focus|go\s+to)\s+" + display + @"[.!]?$"
                : @"^(.+?)\s+on\s+" + display + @"[.!]?$";
            var m = Regex.Match(value, pattern, RegexOptions.IgnoreCase);
            if (!m.Success) continue;
            int n = scoped + 1;
            int number = int.TryParse(m.Groups[n].Value, out int parsed) ? parsed :
                m.Groups[n + 1].Value.ToLowerInvariant() switch
                { "first" => 1, "second" => 2, "third" => 3, "fourth" => 4, _ => 0 };
            if (number == 0) continue;
            if (scoped == 0) return new(number, null);
            string command = m.Groups[1].Value;
            try { if (BlinkDive.Command.Parse(command).Kind == Operation.Click) return new(number, command); }
            catch (InvalidOperationException) { }
        }
        var zh = Regex.Match(value, @"^(?:切换到|切換到|切到|聚焦)(?:第)?([一二三四1-9])(?:个|個|号|號)?(?:屏幕|螢幕|显示器|顯示器)[。！!]?$");
        if (zh.Success)
        {
            string s = zh.Groups[1].Value;
            int number = int.TryParse(s, out int n) ? n : s switch { "一" => 1, "二" => 2, "三" => 3, "四" => 4, _ => 0 };
            if (number > 0) return new(number, null);
        }
        return null;
    }
}
