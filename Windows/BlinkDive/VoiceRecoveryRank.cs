namespace BlinkDive;

internal static class VoiceRecoveryRank
{
    internal static int? Select(string spoken, IReadOnlyList<string> candidates)
    {
        if (string.IsNullOrWhiteSpace(spoken) || spoken.Any(char.IsDigit) || ActionReview.Required(spoken))
            return null;
        static string Key(string name) => string.Concat(name.Where(c => !char.IsWhiteSpace(c))).ToUpperInvariant();
        string query = Key(spoken);
        if (query.Length < 4 || query.Length > 64 || candidates.Any(n => Key(n) == query)) return null;
        var scores = candidates.Select((name, index) => (Name: name, Index: index, Key: Key(name)))
            .Where(v => v.Key.Length is >= 4 and <= 64 && !v.Name.Any(char.IsDigit) && !ActionReview.Required(v.Name))
            .Select(v => (v.Index, Score: TargetClassifier.Similarity(query, v.Key)))
            .OrderByDescending(v => v.Score).ToArray();
        if (scores.Length == 0 || scores[0].Score < 0.76 ||
            (scores.Length > 1 && scores[0].Score - scores[1].Score < 0.12))
            return null;
        return scores[0].Index;
    }
}
