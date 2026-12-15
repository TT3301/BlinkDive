using System.Text.RegularExpressions;

namespace BlinkDive;

internal enum Operation { Stop, Find, Click, Type, Scroll, Follow, Ask, FollowUp, Task }

internal sealed record Command(Operation Kind, string Text, string[]? Steps = null,
                               string? Evidence = null, int Seconds = 0)
{
    private const RegexOptions Options = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private static readonly Regex ClickVerb = new(@"^(click(?: on)?|open|choose|select|press|go to|switch to)\s+", Options);

    internal string? LocalGoal { get; init; }

    public static Command Parse(string input)
    {
        string text = Regex.Replace(input.TrimStart(), @"^(?:please[,\s]+)", "", Options);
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
        if (text.StartsWith("task ", StringComparison.OrdinalIgnoreCase)) return new(Operation.Task, text[5..]);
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

    public static Command Sequence(string[] steps, string? evidence)
    {
        var labels = evidence is null ? steps : [.. steps, evidence];
        if (steps.Length is < 1 or > 6 ||
            labels.Any(label => Target.Key(label).Length == 0 || label.Length > 120 || label.Any(char.IsControl)) ||
            labels.Select(Target.Key).Distinct().Count() != labels.Length)
            throw new InvalidOperationException("Use up to six distinct, short labels.");
        return new(Operation.Click, steps[0], steps, evidence);

    }

    // Decide from the submitted command. A planned Task can also produce Click steps.
    public bool CanRunDirectly(bool confirmBeforeRunning, bool requireInputReview) =>
        !confirmBeforeRunning && !requireInputReview && !HoldsForReview() &&
        Kind is Operation.Click or Operation.Scroll or Operation.Type or Operation.Follow;

    // Sending or deleting still waits for an explicit confirmation.
    private bool HoldsForReview()
    {
        foreach (var name in Steps ?? [Text])
        {
            var key = Target.Key(name).Replace(" ", "");
            if (key is "DELETE" or "SEND" or "PAY" or "PURCHASE" or "ERASE" or "SHRED"
                || key.StartsWith("DELETE") || key.StartsWith("ERASE")) return true;
        }
        return false;
    }

    public string Summary => Kind switch
    {
        Operation.Type => $"Type “{Text}”",
        Operation.Scroll => "Scroll " + Text,
        Operation.Follow => $"Follow “{Text}” for {Seconds} seconds",
        _ => "Click " + string.Join(" → ", Steps ?? [Text]) + (Evidence == null ? "" : $" → Verify “{Evidence}”")
    };
}

internal sealed record Target(string Name, Rect Box, string Role, bool? Checked = null, string Id = "")
{
    public Target? ParentRow { get; init; }
    public Point Center => new(Box.X + Box.Width / 2, Box.Y + Box.Height / 2);
    public static string Key(string value) =>
        Regex.Replace(value.Trim().TrimEnd('.', '!', '?').TrimEnd(), @"\s+", " ").ToUpperInvariant();
    public static string ActionKey(string value) => Key(value).TrimEnd('…').TrimEnd();

    public bool Matches(Target other) =>
        Name == other.Name && Role == other.Role && Checked == other.Checked &&
        Id == other.Id && Math.Abs(Box.Left - other.Box.Left) <= 3 && Math.Abs(Box.Top - other.Box.Top) <= 3 &&
        Math.Abs(Box.Right - other.Box.Right) <= 3 && Math.Abs(Box.Bottom - other.Box.Bottom) <= 3;

    internal static (string Name, string? Side) SplitPosition(string query)
    {
        var position = Regex.Match(query, @"^(.+) (?:on the |at the )(left|right|top|bottom)$", RegexOptions.IgnoreCase);
        return position.Success
            ? (position.Groups[1].Value, position.Groups[2].Value.ToLowerInvariant())
            : (query, null);
    }

    public static Target? Resolve(string query, IReadOnlyList<Target> labels, bool find = false, bool literal = true)
    {
        var choices = find ? labels.AsEnumerable() : labels.Where(t => t.Role != "Visual");
        string name = query;
        string? side = null;
        var toggle = Regex.Match(query, "^turn (on|off) (.+)$", RegexOptions.IgnoreCase);
        var queryKey = Key(query);
        if (!literal && !labels.Any(t => Key(t.Name) == queryKey))
        {
            if (toggle.Success)
            {
                name = toggle.Groups[2].Value;
                choices = choices.Where(t => t.Role == "CheckBox");
            }
            (name, side) = SplitPosition(name);
            if (find && FindHint.Parse(name) is { } hint)
            {
                name = hint.Label;
                choices = choices.Where(hint.Accepts);
            }
            else
            {
                var role = Regex.Match(name, @"^(?:focus )?(?:the )?(.+) (button|field)$", RegexOptions.IgnoreCase);
                if (role.Success)
                {
                    name = role.Groups[1].Value;
                    string required = role.Groups[2].Value.Equals("button", StringComparison.OrdinalIgnoreCase) ? "Button" : "Edit";
                    choices = choices.Where(t => t.Role == required);
                }
            }
        }
        var key = Key(name);
        if (key.Length == 0) return null;
        var matches = choices.Where(t => Key(t.Name) == key).ToArray();
        if (matches.Length == 0 && find) matches = choices.Where(t => Key(t.Name).Contains(key)).ToArray();
        if (matches.Length == 0) return null;
        if (side != null)
        {
            if (matches.Length < 2) throw new InvalidOperationException("The relative position is unclear.");
            matches = matches.Where(a => matches.All(b => ReferenceEquals(a, b) || side switch
            {
                "left" => a.Box.Right <= b.Box.Left,
                "right" => a.Box.Left >= b.Box.Right,
                "top" => a.Box.Bottom <= b.Box.Top,
                _ => a.Box.Top >= b.Box.Bottom
            })).ToArray();
        }
        if (matches.Length != 1) throw new InvalidOperationException("Several matches. Specify a unique label.");
        var selected = matches[0];
        if (!find && toggle.Success && selected.Role == "CheckBox")
        {
            bool desired = toggle.Groups[1].Value.Equals("on", StringComparison.OrdinalIgnoreCase);
            if (selected.Checked == null) throw new InvalidOperationException("Can't read the checkbox state.");
            if (selected.Checked == desired) throw new InvalidOperationException("Already set as requested.");
        }
        if (!find && labels.Any(t => t != selected && t.Role is not ("OCR" or "Text") &&
            t.Box.Contains(selected.Center) && !selected.InsideRow(t)))
            throw new InvalidOperationException("Another control covers the target.");
        return selected;
    }

    private bool InsideRow(Target row)
    {
        for (var parent = ParentRow; parent != null; parent = parent.ParentRow)
            if (ReferenceEquals(parent, row)) return true;
        return false;
    }
}
