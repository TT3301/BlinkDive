using System.Text.RegularExpressions;

namespace BlinkDive;

/// <summary>Bounded scroll cadence and explicit execution evidence guards.</summary>
internal static class DesktopExecutionGuard
{
    internal const int SlowWheelIntervalMs = 360;

    internal static int[] WheelPulses(int requested, bool up, bool paced)
    {
        int amount = (int)Math.Clamp(Math.Abs((long)requested), 120, 1800);
        int sign = up ? 1 : -1;
        if (!paced) return [amount * sign];
        // Standard Windows wheel units. Split into individual detents, never
        // emit an unbounded/infinite scroll or a high-amplitude burst.
        int steps = Math.Clamp((int)Math.Round(amount / 120.0), 1, 8);
        return Enumerable.Repeat(sign * 120, steps).ToArray();
    }

    // A single contiguous insertion/replacement with unchanged surrounding
    // text is independent evidence. An unchanged screen or an unrelated
    // edit is not proof, and does not authorize another dispatch.
    internal static bool VerifiedTextInsertion(string? before, string? after, string typed)
    {
        if (before == null || after == null || before == after || typed.Length == 0 ||
            before.Length > 4096 || after.Length > 4096 || typed.Length > after.Length) return false;
        int max = Math.Min(before.Length, after.Length - typed.Length);
        for (int p = 0; p <= max; p++)
        {
            if (p > 0 && before[p-1] != after[p-1]) break;
            if (!after.AsSpan(p, typed.Length).SequenceEqual(typed.AsSpan())) continue;
            int suffix = after.Length - p - typed.Length;
            if (suffix <= before.Length - p &&
                before.AsSpan(before.Length - suffix).SequenceEqual(after.AsSpan(p + typed.Length)))
                return true;
        }
        return false;
    }

    internal static bool ExplicitExecution(string goal)
    {
        if (Command.StartsWithGuidance(goal)) return false;
        string text = Regex.Replace(goal.TrimStart(), @"^(?:please[,\s]+)", "", RegexOptions.IgnoreCase);
        return Regex.IsMatch(text,
            @"(?i)^(?:task|click|tap|open|launch|close|switch|select|choose|scroll|type|enter|write|fill|press|set|change|replace|rename|edit|enable|disable|turn (?:on|off)|save|submit|apply|move|delete|create|adjust|configure|navigate|go to)\b|^(?:点击|點擊|打开|打開|关闭|關閉|切换|切換|选择|選擇|滚动|滾動|向[上下]滚动|向[上下]滾動|缓慢|緩慢|慢慢|输入|輸入|修改|设置|設定|保存|提交|删除|刪除|创建|建立|调整|調整)",
            RegexOptions.CultureInvariant);
    }
}
