using System.Text.RegularExpressions;

namespace BlinkDive;

internal enum Glyph { Stop, Sliders, CheckBox }

// Descriptions used only for highlighting. OCR cannot establish a control's role for a click.
internal sealed record FindHint(string Label, string Role, Glyph? Shape = null)
{
    public static FindHint? For(Command command) =>
        command.Kind == Operation.Find ? Parse(Target.SplitPosition(command.Text).Name) : null;

    public static FindHint? Parse(string query)
    {
        var key = Target.Key(query);
        if (Regex.IsMatch(key, @"^(?:THE )?STOP(?: BUTTON)?(?: WITH (?:A |THE )?SQUARE ICON| ICON)$"))
            return new("STOP", "Button", Glyph.Stop);
        if (Regex.IsMatch(key, @"^(?:THE )?(?:SETTINGS |PREFERENCES )?SLIDERS? ICON$"))
            return new(key.Contains("PREFERENCES") ? "PREFERENCES" : "SETTINGS", "Button", Glyph.Sliders);

        var match = Regex.Match(key, @"^(?:FOCUS )?(?:THE )?(.+) (BUTTON|TAB|LINK|CHECK ?BOX)$");
        if (!match.Success) return null;
        var label = match.Groups[1].Value;
        return match.Groups[2].Value switch
        {
            "BUTTON" => new(label, "Button"),
            "TAB" => new(label, "TabItem"),
            "LINK" => new(label, "Hyperlink"),
            _ => new(label, "CheckBox", Glyph.CheckBox)
        };
    }

    public bool Accepts(Target target)
    {
        if (target.Role == "Visual") return Shape != null && Target.Key(target.Name) == Label;
        if (target.Role != "OCR")
            return (target.Role == Role || (Role == "Button" && target.Role == "SplitButton")) &&
                (Shape == null || Target.Key(target.Name) == Label);

        // Do not match a word in prose or a longer label. Link text may have a
        // separate external-link glyph that the OCR engine reads as a character.
        if (Shape != null) return false;
        var text = Target.Key(target.Name);
        return text == Label || (Role == "Hyperlink" && text.Length == Label.Length + 2 &&
            text.StartsWith(Label + " ", StringComparison.Ordinal));
    }
}
