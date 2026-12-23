using System.Text.RegularExpressions;

namespace BlinkDive;

// Only explicit quoted user text is eligible. No UI labels or model-generated
// text are ever interpreted as literal input, and multiline/oversize is refused.
internal static class LayaLiteralAction
{
    internal static string? Extract(string goal)
    {
        // Exclude controller-added preferences from the authorization source.
        string original = goal.Split("\n\n[User preferences:", 2, StringSplitOptions.None)[0];
        if (Command.StartsWithGuidance(original) || Command.IsExplicitCorrection(original) ||
            Regex.IsMatch(original, @"(?i)\b(?:don't|do not|never|avoid|how to|example of)\b|不要|别输入|不要输入|不要輸入"))
            return null;
        var matches = Regex.Matches(original,
            """(?i)(?:^|[,，;；]\s*|\bthen\s+|然后\s*|然後\s*)(?:\b(?:type|enter|write)\s+|(?:输入|輸入|写入|寫入)\s*)(?:"([^"\r\n]+)"|“([^”\r\n]+)”|‘([^’\r\n]+)’|'([^'\r\n]+)')""",
            RegexOptions.CultureInvariant);
        if (matches.Count != 1) return null;
        string value = matches[0].Groups.Cast<Group>().Skip(1).First(g => g.Success).Value;
        return value.Length is >= 1 and <= 128 && !value.Any(char.IsControl) ? value : null;
    }

    internal static bool MayOffer(string goal, string app) =>
        Regex.IsMatch(goal, @"(?i)\b(?:focused field|current editor|focused editor)\b|当前输入框|目前輸入框") ||
        (app.Equals("notepad", StringComparison.OrdinalIgnoreCase) &&
         Regex.IsMatch(goal, @"(?i)\bnotepad\b|记事本|記事本"));
}
