using System.Text.RegularExpressions;
namespace BlinkDive;

// Completion evidence is supplied by the user, not a model or page instruction.
// Match the entire visible label; never substring-match a warning or negation.
internal static class LayaEvidence
{
    internal static string? Extract(string goal)
    {
        string original = goal.Split("\n\n[User preferences:", 2, StringSplitOptions.None)[0].Trim();
        var m = Regex.Match(original,
            """(?i)(?:\bverify\s+(?:that\s+)?|\buntil\s+)(?:"([^"\r\n]+)"|“([^”\r\n]+)”|([^,;\r\n]+))\s*[.!?]?$""",
            RegexOptions.CultureInvariant);
        if (!m.Success) return null;
        string label = m.Groups.Cast<Group>().Skip(1).First(g => g.Success).Value.Trim().TrimEnd('.', '!', '?');
        return label.Length is >= 2 and <= 100 ? label : null;
    }
    internal static bool Matches(string label, IEnumerable<string> visible) =>
        visible.Any(v => Command.LabelKey(v) == Command.LabelKey(label));
}
