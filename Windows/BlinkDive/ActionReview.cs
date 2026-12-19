using System.Text;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal static class ActionReview
{
    private static readonly HashSet<string> Sensitive = new(StringComparer.OrdinalIgnoreCase)
    {
        "delete", "send", "pay", "purchase", "erase", "shred", "buy", "submit",
        "transfer", "publish", "remove", "subscribe"
    };

    // UI labels can carry an accelerator (&Send), an ellipsis, a keyboard
    // shortcut, a recipient, or an amount. Don't match unrelated words like Sender.
    internal static bool Required(string label)
    {
        var visible = label.Replace("&", "");
        try { visible = visible.Normalize(NormalizationForm.FormKC); }
        catch (ArgumentException) { return true; }
        var key = Regex.Replace(visible, @"\s+", "").TrimEnd('.', '!', '?', '…');
        if (Sensitive.Contains(key) || key.StartsWith("delete", StringComparison.OrdinalIgnoreCase)
            || key.StartsWith("erase", StringComparison.OrdinalIgnoreCase)) return true;
        var words = Regex.Replace(visible, @"([a-z])([A-Z])", "$1 $2");
        return Regex.Split(words, @"[^\p{L}]+").Any(Sensitive.Contains);
    }
}

// A local utterance authorizes interruption listening on exactly its own
// proposal, never on a later edited, paired, typed or remote command.
internal sealed class LocalVoiceIntent
{
    private bool pending;
    internal void Replace(bool dictatedLocally) => pending = dictatedLocally;
    internal bool Take(bool fromPhone)
    {
        var allowed = pending && !fromPhone;
        pending = false;
        return allowed;
    }
}
