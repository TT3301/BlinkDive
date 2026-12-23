namespace BlinkDive;

/// <summary>Only a unique, high-confidence visible native control becomes a reviewed proposal.</summary>
internal static class SpeechTargetRecovery
{
    internal static Target? Candidate(string spoken, IReadOnlyList<Target> labels)
    {
        var eligible = labels.Where(t => t.Role is "Button" or "Hyperlink" or "TabItem" or "MenuItem" or "ListItem")
            .Where(t => t.Checked != true).ToArray();
        if (labels.Any(t => Target.Key(t.Name) == Target.Key(spoken)) ||
            VoiceRecoveryRank.Select(spoken, eligible.Select(t => t.Name).ToArray()) is not { } index) return null;
        var best = eligible[index];
        if (labels.Count(t => Target.Key(t.Name) == Target.Key(best.Name)) != 1) return null;
        try { return Target.Resolve(best.Name, labels, literal: true); }
        catch (InvalidOperationException) { return null; }
    }
}
