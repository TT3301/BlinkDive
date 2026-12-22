using System.Text.RegularExpressions;

namespace BlinkDive;

internal sealed record Target(string Name, Rect Box, string Role, bool? Checked = null, string Id = "")
{
    public Target? ParentRow { get; init; }
    public Point Center => new(Box.X + Box.Width / 2, Box.Y + Box.Height / 2);
    public static string Key(string value) => Command.LabelKey(value);
    public static string ActionKey(string value) => Key(value).TrimEnd('…').TrimEnd();

    public bool Matches(Target other) =>
        SameControl(other) && Math.Abs(Box.Left - other.Box.Left) <= 3 && Math.Abs(Box.Top - other.Box.Top) <= 3 &&
        Math.Abs(Box.Right - other.Box.Right) <= 3 && Math.Abs(Box.Bottom - other.Box.Bottom) <= 3;

    public bool SameControl(Target other) =>
        Name == other.Name && Role == other.Role && Checked == other.Checked && Id == other.Id;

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
