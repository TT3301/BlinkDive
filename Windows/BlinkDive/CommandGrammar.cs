using System.Text.RegularExpressions;

namespace BlinkDive;

internal enum Operation { Stop, Find, Click, Type, Scroll, Follow, Ask, FollowUp, Task, Press, Open, Launch }

internal sealed record KeyShortcut(ushort[] Modifiers, ushort VirtualKey, bool Extended, string Label)
{
    internal static KeyShortcut Parse(string text)
    {
        string[] raw = text.Trim().Split(['+', ' '], StringSplitOptions.RemoveEmptyEntries);
        if (raw.Length == 0) throw new InvalidOperationException("Specify a key or shortcut.");
        var modifiers = new List<ushort>();
        ushort? key = null;
        bool extended = false;
        foreach (string token in raw)
        {
            string lower = token.ToLowerInvariant();
            switch (lower)
            {
                case "ctrl" or "control" or "command" or "cmd":
                    if (!modifiers.Contains(0x11)) modifiers.Add(0x11);
                    break;
                case "alt" or "option":
                    if (!modifiers.Contains(0x12)) modifiers.Add(0x12);
                    break;
                case "shift":
                    if (!modifiers.Contains(0x10)) modifiers.Add(0x10);
                    break;
                default:
                    if (key != null) throw new InvalidOperationException($"Unsupported shortcut: {text}");
                    (key, extended) = lower switch
                    {
                        "return" or "enter" => ((ushort)0x0D, false),
                        "tab" => ((ushort)0x09, false),
                        "escape" or "esc" => ((ushort)0x1B, false),
                        "backspace" => ((ushort)0x08, false),
                        "space" => ((ushort)0x20, false),
                        "delete" or "del" => ((ushort)0x2E, true),
                        "pageup" or "pgup" => ((ushort)0x21, true),
                        "pagedown" or "pgdn" => ((ushort)0x22, true),
                        "home" => ((ushort)0x24, true),
                        "end" => ((ushort)0x23, true),
                        "left" or "arrowleft" => ((ushort)0x25, true),
                        "up" or "arrowup" => ((ushort)0x26, true),
                        "right" or "arrowright" => ((ushort)0x27, true),
                        "down" or "arrowdown" => ((ushort)0x28, true),
                        _ when lower.Length == 1 && char.IsAsciiLetterOrDigit(lower[0]) =>
                            ((ushort)char.ToUpperInvariant(lower[0]), false),
                        _ when lower.Length is >= 2 and <= 3 && lower[0] == 'f' &&
                               int.TryParse(lower[1..], out int fn) && fn is >= 1 and <= 12 =>
                            ((ushort)(0x6F + fn), false),
                        _ => throw new InvalidOperationException($"Unsupported key: {token}")
                    };
                    break;
            }
        }
        if (key == null) throw new InvalidOperationException($"Unsupported shortcut: {text}");
        return new KeyShortcut(modifiers.ToArray(), key.Value, extended, string.Join("+", raw));
    }
}

internal sealed record Command(Operation Kind, string Text, string[]? Steps = null,
                               string? Evidence = null, int Seconds = 0)
{
    private const RegexOptions Options = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private static readonly Regex ClickVerb = new(@"^(click(?: on)?|open|choose|select|press|go to|switch to)\s+", Options);
    private static readonly Regex ClickIndexRegex = new(@"^(?:click|tap|press|select|choose|focus)\s+#([1-9]\d{0,3})$", Options);
    private static readonly Regex LaunchAppRegex = new(@"^(?:launch|switch to|focus app|open app)\s+(.+)$", Options);
    private static readonly Regex ClickPointRegex = new(@"^click\s+point\s+(\d{1,4})\s+(\d{1,4})(?:\s+for\s+(.+))?$", Options);
    private static readonly Regex PressKeyRegex = new(@"^press\s+((?:(?:ctrl|control|alt|option|shift|command|cmd)[+\s]+)*(?:return|enter|tab|escape|esc|backspace|space|delete|del|pageup|pgup|pagedown|pgdn|home|end|left|right|up|down|arrowleft|arrowright|arrowup|arrowdown|f(?:1[0-2]|[1-9])|[a-z0-9]))$", Options);
    private static readonly Regex UrlRegex = new(@"^(?:https?://\S+|(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/\S*)?)$", Options);

    private static readonly Regex ExplicitFind = new(@"^(find|point to|where is|where['’]s|show me)\b[,:]?\s*", Options);

    private static readonly Regex LiteralPrefix = new(
        @"^(?:(?:please[,\s]+)|(?:请帮我|請幫我|帮我|幫我|请|請)[，,、:\s]*)*(?:(?:type)\s|(?:输\s*入|輸\s*入|打\s*字)\s?)", Options);
    private static readonly Regex ChineseFind = new(
        @"^(?:(?:请帮我|請幫我|帮我|幫我|请|請)[，,、:\s]*)*(?:查\s*找|找到|尋找|寻找)", Options);
    private static readonly Regex Correction = new(
        @"(?:^|[,，、;；\s]+)(?:actually\b|i\s+mean\b|no[,，]?\s*wait\b|sorry[,，]?\s+instead\b|不对|不對|改成|换成|換成|算了)[,，、:：\s]*", Options);

    internal static bool TryLiteralText(string input, out string payload)
    {
        string text = input.TrimStart();
        var match = LiteralPrefix.Match(text);
        payload = match.Success ? text[match.Length..] : "";
        return match.Success;
    }

    internal static bool StartsWithGuidance(string text) =>
        ExplicitFind.IsMatch(Regex.Replace(text.TrimStart(), @"^(?:please[,\s]+)", "", Options)) ||
        ChineseFind.IsMatch(text.TrimStart());

    // These intents own the entire utterance, not substrings inside it.
    internal static bool RequiresAtomicRouting(string text) =>
        TryLiteralText(text, out _) || StartsWithGuidance(text) || Correction.IsMatch(text) || EndsWithStopClause(text) ||
        Regex.IsMatch(text.TrimStart(), @"^(?:please[,\s]+)?(?:stop|cancel)(?:[.!?。！？\s]|$)|^(?:停止|取消)(?:[。！？\s]|$)", Options);

    private static bool EndsWithStopClause(string text) =>
        Regex.IsMatch(text, @"(?:[,，;；]\s*|\s+(?:and\s+)?then\s+|然后\s*|然後\s*)(?:stop|cancel|停止|取消)[.!?。！？\s]*$", Options);

    internal static bool IsExplicitCorrection(string text) =>
        !TryLiteralText(text, out _) && Correction.IsMatch(text);

    internal string? LocalGoal { get; init; }
    internal int? ElementIndex { get; init; }
    internal int? PointX { get; init; }
    internal int? PointY { get; init; }
    internal KeyShortcut? Shortcut { get; init; }
    internal bool SlowScroll { get; init; }

    internal static string? NormalizeUrl(string raw)
    {
        string value = raw.Trim();
        if (value.Length == 0 || value.Any(char.IsWhiteSpace) || value.Any(char.IsControl)) return null;
        if (!UrlRegex.IsMatch(value)) return null;
        string candidate = value.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ||
                           value.StartsWith("https://", StringComparison.OrdinalIgnoreCase)
            ? value
            : "https://" + value;
        return Uri.TryCreate(candidate, UriKind.Absolute, out var uri) &&
               uri.Scheme is "http" or "https" && !string.IsNullOrWhiteSpace(uri.Host) && string.IsNullOrEmpty(uri.UserInfo)
            ? uri.AbsoluteUri
            : null;
    }

    public static Command Parse(string input)
    {
        string text = Regex.Replace(input.TrimStart(), @"^(?:please[,\s]+)", "", Options);
        if (TryLiteralText(text, out string literal))
        {
            if (literal.Length is < 1 or > 128 || literal.Any(char.IsControl))
                throw new InvalidOperationException("Type 1 to 128 characters on one line.");
            return new(Operation.Type, literal);
        }
        if (!StartsWithGuidance(text) && EndsWithStopClause(text))
            return new(Operation.Stop, "");
        // Corrections are resolved before app/site/sequence parsing. A read-only
        // request cannot be promoted to an action by a correction.
        if (Correction.IsMatch(text))
        {
            string[] chain = Correction.Split(text).Select(part => part.Trim()).ToArray();
            string replacement = chain[^1];
            if (replacement.Length == 0) return new(Operation.Stop, "");
            var revised = Parse(replacement);
            if (revised.Kind == Operation.Stop) return revised;
            if (StartsWithGuidance(text))
                return revised.Kind == Operation.Find && StartsWithGuidance(replacement)
                    ? revised : new(Operation.Find, "");
            // A question in a correction chain remains a question. Later
            // bare words replace its body but can never silently become clicks.
            for (int i = chain.Length - 2; i >= 0; i--)
            {
                var question = Regex.Match(chain[i], @"^(ask|follow[ -]up)[,:]?\s+(.+)$", Options);
                if (!question.Success) continue;
                if (revised.Kind is Operation.Ask or Operation.FollowUp) return revised;
                return new(question.Groups[1].Value.Equals("ask", StringComparison.OrdinalIgnoreCase)
                    ? Operation.Ask : Operation.FollowUp, replacement);
            }
            // A bare label inherits only the nearest explicit verb, not the
            // initial verb. In particular "click ... actually find ... I mean"
            // must remain read-only.
            if (revised.Kind == Operation.Find && !StartsWithGuidance(replacement) &&
                revised.Text == replacement)
            {
                foreach (string prior in chain.SkipLast(1).Reverse())
                {
                    if (StartsWithGuidance(prior)) return revised;
                    if (ClickVerb.IsMatch(prior)) return new(Operation.Click, replacement);
                    if (Regex.IsMatch(prior, @"^(?:ask|follow[ -]up|type|task|follow|scroll)\s+", Options)) break;
                }
            }
            return revised;
        }
        if (ChineseFind.Match(text) is { Success: true } zhGuide)
            return new(Operation.Find, text[zhGuide.Length..].Trim().TrimEnd('。','！','？'));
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
        if (Regex.Match(text, @"^(?:slowly\s+scroll\s+(up|down)|scroll\s+(?:slowly\s+(up|down)|(up|down)\s+(?:slowly|gently|a little at a time)))\s*[.!?]?$", Options) is { Success: true } slow)
            return new Command(Operation.Scroll, slow.Groups.Cast<Group>().Skip(1).First(g => g.Success).Value.ToLowerInvariant()) { SlowScroll = true };
        if (Regex.Match(text, @"^scroll (up|down)[.!?]?$", Options) is { Success: true } scroll)
            return new(Operation.Scroll, scroll.Groups[1].Value.ToLowerInvariant());
        if (ClickIndexRegex.Match(text) is { Success: true } indexMatch)
        {
            int idx = int.Parse(indexMatch.Groups[1].Value);
            return new Command(Operation.Click, $"#{idx}") { ElementIndex = idx };
        }
        if (OpenRouting.Parse(text) is { } openRequest)
        {
            if (openRequest.Kind == OpenKind.Application)
                return new(Operation.Launch, openRequest.Target);
            if (openRequest.Kind != OpenKind.Visible && TargetClassifier.ResolveSite(openRequest.Target) is { } openSite)
                return new(Operation.Open, openSite.HomeUrl);
            if (openRequest.Kind == OpenKind.Visible)
                return new(Operation.Click, openRequest.Target);
        }
        if (LaunchAppRegex.Match(text) is { Success: true } launchMatch)
        {
            string targetApp = launchMatch.Groups[1].Value.Trim().TrimEnd('.', '!', '?');
            if (targetApp.Length > 0 && targetApp.Length <= 120)
                return new(Operation.Launch, targetApp);
        }
        if (Regex.Match(text, @"^(?:open|go to)\s+(?:the\s+)?(google chrome|chrome|microsoft edge|edge|firefox|notepad|file explorer|explorer|calculator|calc|windows terminal|terminal|vs code|vscode|browser|web browser)(?:\s+(?:app|browser))?\.?$", Options) is { Success: true } knownAppMatch)
        {
            return new(Operation.Launch, TargetClassifier.CleanAppTarget(knownAppMatch.Groups[1].Value));
        }
        if (PressKeyRegex.Match(text.TrimEnd('.', '!', '?', '。', '！', '？')) is { Success: true } pressMatch)
        {
            var shortcut = KeyShortcut.Parse(pressMatch.Groups[1].Value);
            return new Command(Operation.Press, shortcut.Label) { Shortcut = shortcut };
        }
        if (ClickPointRegex.Match(text) is { Success: true } pointMatch)
        {
            int px = int.Parse(pointMatch.Groups[1].Value);
            int py = int.Parse(pointMatch.Groups[2].Value);
            if (px is < 0 or > 1000 || py is < 0 or > 1000)
                throw new InvalidOperationException("Point coordinates must be between 0 and 1000.");
            string label = pointMatch.Groups[3].Success ? pointMatch.Groups[3].Value.Trim() : $"point ({px}, {py})";
            return new Command(Operation.Click, label) { PointX = px, PointY = py };
        }
        if (Regex.Match(text, @"^(?:open|go to|visit)\s+(\S+(?:\s+\S+)?)$", Options) is { Success: true } openSiteMatch)
        {
            string rawOpenTarget = openSiteMatch.Groups[1].Value.Trim().TrimEnd('.', '!', '?');
            if (NormalizeUrl(rawOpenTarget) is { } url)
                return new(Operation.Open, url);
            if (TargetClassifier.ResolveSite(rawOpenTarget) is { } site)
                return new(Operation.Open, site.HomeUrl);
        }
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
        if (ClickVerb.IsMatch(text)) return new(Operation.Click, UnwrapSpokenLabel(ClickVerb.Replace(text, "", 1)));
        if (Regex.IsMatch(text, @"^(turn (on|off)|focus) ", Options)) return new(Operation.Click, text);
        return new(Operation.Find, Regex.Replace(text, @"^(find|point to|where is|show me)\s+", "", Options));
    }

    // Whisper often wraps a control name in quotes: Click "Corner".
    private static string UnwrapSpokenLabel(string value)
    {
        string label = value.Trim().TrimEnd('.', '!', '?').Trim();
        if (label.Length >= 2)
        {
            char open = label[0], close = label[^1];
            if ((open == '"' && close == '"') || (open == '\'' && close == '\'') ||
                (open == '“' && close == '”') || (open == '‘' && close == '’'))
                label = label[1..^1].Trim();
        }
        return label;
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
        Operation.Scroll => "Scroll " + Text + (SlowScroll ? " slowly" : ""),
        Operation.Press => $"Press {Text}",
        Operation.Open => $"Open {Text}",
        Operation.Launch => $"Open {Text}",
        Operation.Follow => $"Follow “{Text}” for {Seconds} seconds",
        _ => "Click " + string.Join(" → ", Steps ?? [Text]) + (Evidence == null ? "" : $" → Verify “{Evidence}”")
    };
}
