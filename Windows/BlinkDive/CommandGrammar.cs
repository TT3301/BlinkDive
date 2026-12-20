using System.Text.RegularExpressions;

namespace BlinkDive;

internal enum Operation { Stop, Find, Click, Type, Scroll, Follow, Ask, FollowUp, Task }

internal sealed record Command(Operation Kind, string Text, string[]? Steps = null,
                               string? Evidence = null, int Seconds = 0)
{
    private const RegexOptions Options = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private static readonly Regex ClickVerb = new(@"^(click(?: on)?|open|choose|select|press|go to|switch to)\s+", Options);

    private static readonly Regex ExplicitFind = new(@"^(find|point to|where is|where['’]s|show me)\b[,:]?\s*", Options);

    internal static bool StartsWithGuidance(string text) =>
        ExplicitFind.IsMatch(Regex.Replace(text.TrimStart(), @"^(?:please[,\s]+)", "", Options));

    internal string? LocalGoal { get; init; }

    public static Command Parse(string input)
    {
        string text = Regex.Replace(input.TrimStart(), @"^(?:please[,\s]+)", "", Options);
        if (ChineseCommand.Rewrite(text) is { } chinese) text = chinese;
        if (text.Length == 0 || text.Length > 2000 || text.Any(char.IsControl))
            throw new InvalidOperationException("Enter one line of up to 2,000 characters.");
        if (text.StartsWith("type ", StringComparison.OrdinalIgnoreCase))
        {
            if (text.Length is <= 5 or > 133) throw new InvalidOperationException("Type 1 to 128 characters.");
            return new(Operation.Type, text[5..]);
        }
        text = text.TrimEnd();
        if (Regex.IsMatch(text, @"^(?:cancel|stop)[.!]?$", Options)) return new(Operation.Stop, "");
        if (text.StartsWith("ask ", StringComparison.OrdinalIgnoreCase)) return new(Operation.Ask, text[4..]);
        var followUp = Regex.Match(text, @"^follow[ -]up[,:]?\s+(.+)$", Options);
        if (followUp.Success) return new(Operation.FollowUp, followUp.Groups[1].Value);
        if (ExplicitFind.Match(text) is { Success: true } guide)
        {
            var guideCorrection = Regex.Split(text, @"[, ]+\b(?:actually|i mean)\b[,. …]*", Options);
            if (guideCorrection.Length > 1)
            {
                if (Regex.IsMatch(guideCorrection[^1], @"^(?:cancel|stop)[.!]?$", Options))
                    return new(Operation.Stop, "");
                var revised = ExplicitFind.Match(guideCorrection[^1]);
                return new(Operation.Find, revised.Success ? guideCorrection[^1][revised.Length..] : "");
            }
            return new(Operation.Find, text[guide.Length..]);
        }
        var local = Regex.Match(text, @"^local\s+task(?:[,:]\s*|\s+|$)", Options);
        if (local.Success)
        {
            var sequence = Parse(text[local.Length..]);
            if (sequence.Kind != Operation.Click || sequence.Steps == null)
                throw new InvalidOperationException("Use click steps followed by an optional verification.");
            return sequence;
        }
        if (text.StartsWith("task ", StringComparison.OrdinalIgnoreCase))
        {
            string goal = text[5..].TrimStart();
            if (ClickVerb.IsMatch(goal) && Regex.IsMatch(goal, @"\s+then(?:\s+|$)", Options))
            {
                var sequence = Parse(goal);
                if (sequence.Kind != Operation.Click || sequence.Steps == null)
                    throw new InvalidOperationException("Use click steps followed by an optional verification.");
                return sequence;
            }
            return new(Operation.Task, goal);
        }
        if (Regex.IsMatch(text, "^scroll (up|down)$", Options)) return new(Operation.Scroll, text[7..].ToLowerInvariant());
        var follow = Regex.Match(text, @"^follow (.+) for ([1-9]|[1-5][0-9]|60) seconds?\.?$", Options);
        if (follow.Success) return new(Operation.Follow, follow.Groups[1].Value, Seconds: int.Parse(follow.Groups[2].Value));

        // Parse questions before workflow steps, even after a change of intent.
        var correction = Regex.Split(text, @"[, ]+\b(?:actually|i mean)\b[,. …]*", Options);
        for (int index = 1; index < correction.Length; index++)
        {
            var question = Regex.Match(correction[index], @"^(ask|follow[ -]up)[,:]?\s+(.+)$", Options);
            if (!question.Success) continue;
            var kind = question.Groups[1].Value.Equals("ask", StringComparison.OrdinalIgnoreCase)
                ? Operation.Ask : Operation.FollowUp;
            var body = index == correction.Length - 1 ? question.Groups[2].Value : correction[^1];
            if (body.Length == 0) throw new InvalidOperationException("Finish the question.");
            return new(kind, body);
        }

        string[] parts = Regex.Split(text, @",?\s+(?:and\s+)?then\s+", Options);
        if (parts.Length > 1)
        {
            string? evidence = null;
            if (parts[^1].StartsWith("verify ", StringComparison.OrdinalIgnoreCase))
            {
                evidence = parts[^1][7..].Trim();
                parts = parts[..^1];
            }
            string[] steps = parts.Select(part =>
            {
                var step = Parse(part);
                if (step.Kind != Operation.Click) throw new InvalidOperationException("Use click steps followed by an optional verification.");
                return step.Text;
            }).ToArray();
            return Sequence(steps, evidence);
        }

        if (correction.Length > 1)
        {
            string replacement = correction[^1];
            if (replacement.Length == 0) throw new InvalidOperationException("Which target did you mean?");
            var revised = Parse(replacement);
            if (revised.Kind == Operation.Find && revised.Text == replacement)
            {
                // A bare correction inherits the most recent explicit action.
                foreach (string prior in correction.SkipLast(1).Reverse())
                {
                    if (ClickVerb.IsMatch(prior)) return new(Operation.Click, replacement);
                    if (Regex.IsMatch(prior, @"^(find|point to|where is|show me|ask|type|task|follow|scroll)\s+", Options))
                        break;
                }
            }
            return revised;
        }
        if (ClickVerb.IsMatch(text)) return new(Operation.Click, ClickVerb.Replace(text, "", 1));
        if (Regex.IsMatch(text, @"^(turn (on|off)|focus) ", Options)) return new(Operation.Click, text);
        return new(Operation.Find, Regex.Replace(text, @"^(find|point to|where is|show me)\s+", "", Options));
    }

    internal static string LabelKey(string value) =>
        Regex.Replace(value.Trim().TrimEnd('.', '!', '?').TrimEnd(), @"\s+", " ").ToUpperInvariant();

    public static Command Sequence(string[] steps, string? evidence)
    {
        var labels = evidence is null ? steps : [.. steps, evidence];
        if (steps.Length is < 1 or > 6 ||
            labels.Any(label => LabelKey(label).Length == 0 || label.Length > 120 || label.Any(char.IsControl)) ||
            labels.Select(LabelKey).Distinct().Count() != labels.Length)
            throw new InvalidOperationException("Use up to six distinct, short labels.");
        return new(Operation.Click, steps[0], steps, evidence);

    }

    // Decide from the submitted command. A planned Task can also produce Click steps.
    public bool CanRunDirectly(bool confirmBeforeRunning, bool requireInputReview, string? matchedLabel = null) =>
        Steps == null && !confirmBeforeRunning && !requireInputReview && !HoldsForReview(matchedLabel) &&
        Kind is Operation.Click or Operation.Scroll or Operation.Type or Operation.Follow;

    // Inspect the resolved label too: "the Send button" and "Send on the left"
    // are two ways to request the same sensitive control.
    private bool HoldsForReview(string? matchedLabel) =>
        Kind is Operation.Click or Operation.Follow &&
        ((Steps ?? [Text]).Any(ActionReview.Required) ||
        matchedLabel != null && ActionReview.Required(matchedLabel));

    public string Summary => Kind switch
    {
        Operation.Type => $"Type “{Text}”",
        Operation.Scroll => "Scroll " + Text,
        Operation.Follow => $"Follow “{Text}” for {Seconds} seconds",
        _ => "Click " + string.Join(" → ", Steps ?? [Text]) + (Evidence == null ? "" : $" → Verify “{Evidence}”")
    };
}
