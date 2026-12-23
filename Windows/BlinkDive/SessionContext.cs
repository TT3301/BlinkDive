using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal enum ContextualActionKind
{
    OpenWebsite,
    LaunchApp,
    SearchSite,
    OpenResultOrdinal,
    OpenResultQuery
}

internal sealed record ContextualAction(
    ContextualActionKind Kind,
    string Value,
    SiteTarget? Site = null,
    int Ordinal = 1,
    string? Query = null,
    string? Note = null);

/// <summary>
/// Tracks short-lived multi-turn desktop/browser context (active app, active website,
/// last mentioned topic, last search query, and recent turns) so follow-up utterances
/// like "And open YouTube", "Search this one", "Uh, check, uh, first one", and
/// "Open one video" resolve naturally instead of falling back to "app not found".
/// Pure net10.0 helper with zero WPF dependency so unit tests can link it directly.
/// </summary>
internal sealed class SessionContext
{
    private const RegexOptions Options = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private static readonly TimeSpan ContextTtl = TimeSpan.FromMinutes(10);

    private readonly object gate = new();
    private readonly Func<DateTimeOffset> clock;
    private string? lastAppProcess;
    private string? lastSiteKey;
    private string? lastSearchQuery;
    private string? lastTopic;
    private string? lastActionSummary;
    private DateTimeOffset lastUpdatedUtc = DateTimeOffset.MinValue;

    public SessionContext(Func<DateTimeOffset>? now = null)
    {
        clock = now ?? (() => DateTimeOffset.UtcNow);
    }

    public string? LastAppProcess { get { lock (gate) return IsFreshLocked() ? lastAppProcess : null; } }
    public string? LastSiteKey { get { lock (gate) return IsFreshLocked() ? lastSiteKey : null; } }
    public string? LastSearchQuery { get { lock (gate) return IsFreshLocked() ? lastSearchQuery : null; } }
    public string? LastTopic { get { lock (gate) return IsFreshLocked() ? lastTopic : null; } }
    public string? LastActionSummary { get { lock (gate) return IsFreshLocked() ? lastActionSummary : null; } }

    private bool IsFreshLocked() => lastUpdatedUtc != DateTimeOffset.MinValue && (clock() - lastUpdatedUtc) <= ContextTtl;

    public void RecordLaunchApp(string processName)
    {
        if (string.IsNullOrWhiteSpace(processName)) return;
        lock (gate)
        {
            lastAppProcess = processName.Trim();
            lastActionSummary = $"Launched/switched to {lastAppProcess}";
            lastUpdatedUtc = clock();
        }
    }

    public void RecordOpenSite(string siteKey, string? browserProcess = null)
    {
        if (string.IsNullOrWhiteSpace(siteKey)) return;
        lock (gate)
        {
            lastSiteKey = siteKey.Trim().ToLowerInvariant();
            if (!string.IsNullOrWhiteSpace(browserProcess)) lastAppProcess = browserProcess.Trim();
            lastActionSummary = $"Opened website {lastSiteKey}";
            lastUpdatedUtc = clock();
        }
    }

    public void RecordSearch(string? siteKey, string query, string? browserProcess = null)
    {
        if (string.IsNullOrWhiteSpace(query)) return;
        lock (gate)
        {
            if (!string.IsNullOrWhiteSpace(siteKey)) lastSiteKey = siteKey.Trim().ToLowerInvariant();
            if (!string.IsNullOrWhiteSpace(browserProcess)) lastAppProcess = browserProcess.Trim();
            lastSearchQuery = query.Trim();
            lastTopic = lastSearchQuery;
            lastActionSummary = $"Searched {lastSiteKey ?? "browser"} for {lastSearchQuery}";
            lastUpdatedUtc = clock();
        }
    }

    public void RecordTopic(string topic)
    {
        if (string.IsNullOrWhiteSpace(topic)) return;
        lock (gate)
        {
            lastTopic = topic.Trim();
            lastActionSummary = $"User wants to see {lastTopic}";
            lastUpdatedUtc = clock();
        }
    }

    public void RecordOpenedResult(string title)
    {
        if (string.IsNullOrWhiteSpace(title)) return;
        lock (gate)
        {
            lastActionSummary = $"Opened result: {title.Trim()}";
            lastUpdatedUtc = clock();
        }
    }

    public string FormatHint()
    {
        lock (gate)
        {
            if (!IsFreshLocked()) return "";
            var parts = new List<string>();
            if (!string.IsNullOrWhiteSpace(lastAppProcess)) parts.Add($"app={lastAppProcess}");
            if (!string.IsNullOrWhiteSpace(lastSiteKey)) parts.Add($"site={lastSiteKey}");
            if (!string.IsNullOrWhiteSpace(lastSearchQuery)) parts.Add($"lastSearch={lastSearchQuery}");
            if (!string.IsNullOrWhiteSpace(lastTopic) && !string.Equals(lastTopic, lastSearchQuery, StringComparison.OrdinalIgnoreCase))
                parts.Add($"topic={lastTopic}");
            if (!string.IsNullOrWhiteSpace(lastActionSummary)) parts.Add($"lastAction={lastActionSummary}");
            return parts.Count == 0 ? "" : "Context: " + string.Join(" | ", parts);
        }
    }

    public void Clear()
    {
        lock (gate)
        {
            lastAppProcess = null;
            lastSiteKey = null;
            lastSearchQuery = null;
            lastTopic = null;
            lastActionSummary = null;
            lastUpdatedUtc = DateTimeOffset.MinValue;
        }
    }

    private static readonly Regex ExplicitLiteralPrefix = new(
        @"^(?:please[,\s]+)?(?:type|enter|write|input|ask|follow[ -]up|click(?:\s+on)?|press|scroll|find|point\s+to|where\s+is|输入|輸入|打字|点击|點擊|点一下|點一下|按下|滚动|滾動|向下滚动|向上滚动|往下滑|往上滑|stop|cancel|停止|取消)\b",
        Options);

    private static readonly Regex OpenOrGoVerb = new(
        @"^(?:(?:open|go\s+to|visit|navigate\s+to|load|launch|start|switch\s+to|bring\s+up|pull\s+up)\s+|(?:打開|打开|開啟|开启|啟動|启动|訪問|访问|切換到|切换到|進入|进入|去)\s*)(.+)$",
        Options);

    private static readonly Regex WantToSeeRegex = new(
        @"^(?:i\s+(?:want(?:\s+to)?|wanna|would\s+like\s+to)\s+(?:see|watch|find|check\s+out|look\s+up)|show\s+me|let['’]?s\s+(?:see|watch)|(?:我想|我要)(?:看|找|搜|查)|(?:幫我|帮我)(?:找|搜|看))\s+(.+)$",
        Options);

    private static readonly Regex SearchRegex = new(
        @"^(?:(?:search(?:\s+for|\s+about)?|look\s+up|google|find\s+videos?(?:\s+about|\s+of|\s+for)?)\s+|(?:搜索|搜尋|搜一下|搜|查找)\s*)(.+)$",
        Options);

    private static readonly Regex PronounOnlyRegex = new(
        @"^(?:this(?:\s+one|\s+video|\s+topic)?|that(?:\s+one|\s+video|\s+topic)?|it|same(?:\s+one)?|這個|这个|那個|那个|這一個|这一个|它)$",
        Options);

    private static readonly Regex OrdinalResultRegex = new(
        @"^(?:(?:open|check(?:\s+out)?|play|watch|click(?:\s+on)?|select|pick|choose|show|try)\s+|(?:打開|打开|點開|点开|點擊|点击|看|播放|觀看|观看|選|选|選擇|选择|點|点)\s*)?(?:the\s+|a\s+|this\s+|that\s+|這個|这个|那個|那个)?(?:(?<ord1>first|1st|one|number\s+one|top|第一|第1|首个|首個|头一个|頭一個|一个|一個)|(?<ord2>second|2nd|number\s+two|第二|第2)|(?<ord3>third|3rd|number\s+three|第三|第3)|(?<dem>this|that))?(?:\s*(?:one|video|clip|result|link|item|个|個|条|條|视频|視頻|影片|結果|结果|链接|連結))?$",
        Options);

    private static readonly Regex OpenDescriptiveVideoRegex = new(
        @"^(?:(?:open|play|watch|click(?:\s+on)?)\s+(?:the\s+)?(?<en1>.+?)\s*(?:video|clip|result)|(?:open|play|watch)\s+(?:a\s+|the\s+)?video\s+(?:by|from|about|of)\s+(?<en2>.+)|(?:打開|打开|點開|点开|播放|觀看|观看|看)\s*(?<zh>.+?)(?:的)?(?:視頻|视频|影片|結果|结果))$",
        Options);

    private static readonly Regex NoiseUtteranceRegex = new(
        @"^(?:oh|uh|um|erm|ah|hmm|huh|meh|嗯|啊|呃|哦|噢|唉|咳)[.!,。！，?？\s]*$",
        Options);

    internal static bool IsNoiseUtterance(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return true;
        return NoiseUtteranceRegex.IsMatch(raw.Trim());
    }

    internal static string CleanVideoFilterQuery(string raw)
    {
        string s = raw.Trim().TrimEnd('.', '!', '?', '。', '！', '？');
        s = Regex.Replace(s, @"^(?:由|来自|來自|关于|關於|the|a|that|this)\s*", "", Options);
        s = Regex.Replace(s, @"(?:它|他|她|他们|他們|刚刚|剛剛|刚|剛|所|的|这个|這個|那个|那個)", " ", Options);
        s = Regex.Replace(s, @"(?:发布|發布|推出|上传|上傳)", " 发布 ", Options);
        s = Regex.Replace(s, @"\s+", " ").Trim();
        return s;
    }

    internal static bool IsBrowserProcess(string? proc) =>
        !string.IsNullOrWhiteSpace(proc) &&
        (proc.Equals("chrome", StringComparison.OrdinalIgnoreCase) ||
         proc.Equals("msedge", StringComparison.OrdinalIgnoreCase) ||
         proc.Equals("firefox", StringComparison.OrdinalIgnoreCase));

    internal static bool IsGenericMediaOrResultPhrase(string text)
    {
        string cleaned = TargetClassifier.StripSpokenFillers(text);
        return OrdinalResultRegex.IsMatch(cleaned);
    }

    public ContextualAction? ResolveContextualAction(
        string rawInput,
        string? frontProcess,
        string? frontTitle,
        Func<string, bool>? isKnownApp = null,
        Func<string, string?>? fuzzyResolveApp = null,
        string? frontAddress = null)
    {
        if (string.IsNullOrWhiteSpace(rawInput)) return null;
        string trimmed = rawInput.Trim();
        // Never hijack explicit literal typing, questions, key presses, clicks, or stop commands.
        if (Command.RequiresAtomicRouting(trimmed) || ExplicitLiteralPrefix.IsMatch(trimmed)) return null;

        string stripped = TargetClassifier.StripSpokenFillers(trimmed);
        if (stripped.Length == 0) return null;

        // Preserve verified multi-step commands and compound multi-clause pipelines.
        if (Regex.IsMatch(stripped, @"\b(?:then|and\s+then|verify)\b|然後|然后|接著|接着", Options))
            return null;

        bool inBrowser = IsBrowserProcess(frontProcess);
        // A previous tab is not the current website. Do not infer a site from
        // memory when the foreground title gives no site evidence.
        SiteTarget? inferredSite = inBrowser
            ? frontAddress != null ? TargetClassifier.ResolveSite(frontAddress) : TargetClassifier.InferSiteFromTitle(frontTitle)
            : null;

        // 1. "Also I want see OpenAI SkyDive." / "我想看 ..." -> record topic and search if on a searchable site!
        var wantMatch = WantToSeeRegex.Match(stripped);
        if (wantMatch.Success)
        {
            string topic = TargetClassifier.CleanSearchQuery(wantMatch.Groups[1].Value);
            if (topic.Length >= 2)
            {
                // Keep exact topic intact even before searching.
                RecordTopic(topic);
                SiteTarget? site = inferredSite;
                if (site?.SearchUrlTemplate != null)
                    return new(ContextualActionKind.SearchSite, topic, Site: site, Query: topic, Note: "topic_search");
            }
            return null;
        }

        // 2. "Search this one." / "Search about OpenAI SkyDrive."
        var searchMatch = SearchRegex.Match(stripped);
        if (searchMatch.Success)
        {
            string rawQuery = TargetClassifier.CleanSearchQuery(searchMatch.Groups[1].Value);
            if (rawQuery.Length == 0) return null;

            SiteTarget? site = inferredSite?.SearchUrlTemplate != null ? inferredSite : TargetClassifier.ResolveSite("google");
            if (PronounOnlyRegex.IsMatch(rawQuery))
            {
                if (inferredSite == null || !string.Equals(LastSiteKey, inferredSite.Key, StringComparison.OrdinalIgnoreCase))
                    return null;
                string? referent = LastTopic ?? LastSearchQuery;
                if (!string.IsNullOrWhiteSpace(referent) && site?.SearchUrlTemplate != null)
                    return new(ContextualActionKind.SearchSite, referent!, Site: site, Query: referent, Note: "pronoun_resolved");
                return null;
            }

            // Fuzzy-align ASR typos against the user's just-mentioned topic (e.g. SkyDrive -> SkyDive).
            string corrected = inferredSite != null && string.Equals(LastSiteKey, inferredSite.Key, StringComparison.OrdinalIgnoreCase)
                ? FuzzyAlignQueryWithContext(rawQuery, LastTopic) : rawQuery;
            if (site?.SearchUrlTemplate != null)
            {
                string? note = !string.Equals(corrected, rawQuery, StringComparison.OrdinalIgnoreCase) ? $"asr_aligned:{rawQuery}->{corrected}" : null;
                return new(ContextualActionKind.SearchSite, corrected, Site: site, Query: corrected, Note: note);
            }
        }

        // 3. "Uh, check, uh, first one." / "Open one video." / "打开视频。" / "打开第二个视频"
        var ordMatch = OrdinalResultRegex.Match(stripped);
        if (ordMatch.Success && inBrowser)
        {
            bool hasSpecificRef = ordMatch.Groups["ord1"].Success || ordMatch.Groups["ord2"].Success || ordMatch.Groups["ord3"].Success || ordMatch.Groups["dem"].Success;
            bool hasVerbOrNoun = Regex.IsMatch(stripped, @"(?:open|check|play|watch|click|select|pick|choose|show|try|video|clip|result|link|item|one|打開|打开|點開|点开|點擊|点击|看|播放|觀看|观看|视频|視頻|影片|結果|结果|链接|連結|個|个|條|条)", Options);
            bool hasMediaNoun = Regex.IsMatch(stripped, @"(?:video|clip|result|link|视频|視頻|影片|結果|结果)", Options);
            bool hasActiveSearch = LastSearchQuery != null ||
                                   (frontTitle?.Contains("search", StringComparison.OrdinalIgnoreCase) == true) ||
                                   (frontTitle?.Contains("results", StringComparison.OrdinalIgnoreCase) == true);
            if (hasVerbOrNoun && (hasSpecificRef || hasMediaNoun) && (hasActiveSearch || inferredSite != null || (inBrowser && hasMediaNoun)))
            {
                int ordinal = ordMatch.Groups["ord2"].Success ? 2
                    : ordMatch.Groups["ord3"].Success ? 3
                    : 1;
                string? pref = LastSearchQuery ?? LastTopic;
                return new(ContextualActionKind.OpenResultOrdinal, $"#{ordinal}", Site: inferredSite, Ordinal: ordinal, Query: pref, Note: "context_ordinal");
            }
        }

        // 3b. "打开由OpenAI发布的视频。" / "打开OpenAI它刚发布的这个新产品的视频。" / "open video by OpenAI"
        var descVideoMatch = OpenDescriptiveVideoRegex.Match(stripped);
        if (descVideoMatch.Success && inBrowser)
        {
            string rawDesc = descVideoMatch.Groups["zh"].Success ? descVideoMatch.Groups["zh"].Value
                : descVideoMatch.Groups["en1"].Success ? descVideoMatch.Groups["en1"].Value
                : descVideoMatch.Groups["en2"].Value;
            string filterQuery = CleanVideoFilterQuery(rawDesc);
            if (filterQuery.Length >= 2)
                return new(ContextualActionKind.OpenResultQuery, filterQuery, Site: inferredSite, Query: filterQuery, Note: "descriptive_video_query");
            return new(ContextualActionKind.OpenResultOrdinal, "#1", Site: inferredSite, Ordinal: 1, Query: LastSearchQuery ?? LastTopic, Note: "bare_video_fallback");
        }

        // 4. "Hello, open Chrome." / "And open YouTube." / "Open YuTube." / "Open Crumb."
        var openMatch = OpenOrGoVerb.Match(stripped);
        if (openMatch.Success)
        {
            string targetRaw = openMatch.Groups[1].Value.Trim();
            string cleanSiteCandidate = TargetClassifier.CleanTarget(targetRaw);
            string cleanAppCandidate = TargetClassifier.CleanAppTarget(targetRaw);

            if (OpenRouting.Parse(stripped) is { Kind: OpenKind.Application } explicitApp)
                return isKnownApp?.Invoke(explicitApp.Target) == true
                    ? new(ContextualActionKind.LaunchApp, explicitApp.Target) : null;
            // Check exact app FIRST only for explicit browser/desktop aliases like "谷歌浏览器"
            if (cleanAppCandidate is "谷歌浏览器" or "谷歌瀏覽器" && isKnownApp?.Invoke(cleanAppCandidate) == true)
                return new(ContextualActionKind.LaunchApp, cleanAppCandidate);

            // Always prefer website matches (exact OR fuzzy ASR match) over treating sites as apps!
            if (TargetClassifier.ResolveSiteFuzzy(cleanSiteCandidate, out bool siteFuzzy) is { } site)
                return new(ContextualActionKind.OpenWebsite, site.DisplayName, Site: site, Note: siteFuzzy ? $"fuzzy_site:{cleanSiteCandidate}->{site.DisplayName}" : null);

            // Exact known desktop app (avoid hijacking "Open Settings" or "Open Calendar" when inside a window)
            if (cleanAppCandidate.ToLowerInvariant() is not ("settings" or "setting" or "preferences" or "设置" or "設定" or "files" or "file" or "store" or "code" or "calendar") &&
                isKnownApp?.Invoke(cleanAppCandidate) == true)
            {
                return new(ContextualActionKind.LaunchApp, cleanAppCandidate);
            }

            // If we're NOT matching a control keyword and fuzzy app finds a high-confidence installed app (e.g. "Crumb" -> "Chrome"), launch it.
            if (frontProcess == null && !IsGenericMediaOrResultPhrase(targetRaw) && fuzzyResolveApp?.Invoke(cleanAppCandidate) is { } fuzzyApp)
            {
                return new(ContextualActionKind.LaunchApp, fuzzyApp, Note: $"fuzzy_app:{cleanAppCandidate}->{fuzzyApp}");
            }
        }

        // 5. Bare fuzzy website name (e.g. user says just "YuTube" or "You Tube")
        if (stripped.Split(' ', StringSplitOptions.RemoveEmptyEntries).Length <= 2 &&
            TargetClassifier.ResolveSiteFuzzy(stripped, out bool bareFuzzy) is { } bareSite)
        {
            return new(ContextualActionKind.OpenWebsite, bareSite.DisplayName, Site: bareSite, Note: bareFuzzy ? $"fuzzy_site:{stripped}->{bareSite.DisplayName}" : null);
        }

        return null;
    }

    internal static string FuzzyAlignQueryWithContext(string rawQuery, string? lastTopic)
    {
        if (string.IsNullOrWhiteSpace(rawQuery) || string.IsNullOrWhiteSpace(lastTopic))
            return rawQuery;

        var topicTokens = Regex.Matches(lastTopic, @"[A-Za-z0-9]{4,}")
            .Select(m => m.Value)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        if (topicTokens.Count == 0) return rawQuery;

        return Regex.Replace(rawQuery, @"[A-Za-z0-9]{4,}", m =>
        {
            string tok = m.Value;
            foreach (string refTok in topicTokens)
            {
                if (tok.Equals(refTok, StringComparison.OrdinalIgnoreCase)) return refTok;
                int dist = TargetClassifier.DamerauLevenshtein(tok.ToLowerInvariant(), refTok.ToLowerInvariant());
                int maxDist = refTok.Length >= 7 ? 2 : 1;
                if (dist > 0 && dist <= maxDist)
                    return refTok;
            }
            return tok;
        });
    }
}
