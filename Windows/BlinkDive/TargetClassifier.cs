using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal enum TargetEntityKind
{
    Control,
    Website,
    Application
}

internal sealed record SiteTarget(
    string Key,
    string DisplayName,
    string HomeUrl,
    string? SearchUrlTemplate,
    string[] Aliases);

internal sealed record SearchCardNode(
    string Name,
    string Role,
    double Left,
    double Top,
    double Right,
    double Bottom,
    int SourceIndex = -1);

internal sealed record SearchResultCard(
    SearchCardNode Primary,
    string MetadataText,
    bool IsSponsored);

internal enum CompoundStepKind
{
    ClickControl,
    OpenTarget,
    LaunchApp,
    OpenWebsite,
    SearchSite,
    OpenSearchResult,
    CommandText
}

internal sealed record CompoundStep(
    CompoundStepKind Kind,
    string Value,
    string? Url = null,
    string? SiteKey = null,
    string? Query = null);

/// <summary>
/// Distinguishes websites, desktop applications, and in-page UI controls cleanly,
/// and decomposes multi-clause spoken tasks (including inline clauses without "then")
/// such as selecting a Chrome profile, opening YouTube, searching, and opening the result.
/// Pure net10.0 helper with zero WPF dependency so unit tests can link it directly.
/// </summary>
internal static class TargetClassifier
{
    private const RegexOptions Options = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;

    private static readonly SiteTarget[] KnownSites =
    [
        new("youtube", "YouTube", "https://www.youtube.com/", "https://www.youtube.com/results?search_query={0}",
            ["youtube", "yt", "you tube", "油管", "優管", "优管"]),
        new("google", "Google", "https://www.google.com/", "https://www.google.com/search?q={0}",
            ["google", "谷歌", "google search", "谷歌搜索", "谷歌搜尋"]),
        new("github", "GitHub", "https://github.com/", "https://github.com/search?q={0}",
            ["github", "git hub"]),
        new("bilibili", "Bilibili", "https://www.bilibili.com/", "https://search.bilibili.com/all?keyword={0}",
            ["bilibili", "b站", "b 站", "哔哩哔哩", "嗶哩嗶哩"]),
        new("chatgpt", "ChatGPT", "https://chatgpt.com/", null,
            ["chatgpt", "chat gpt"]),
        new("openai", "OpenAI", "https://openai.com/", null,
            ["openai"]),
        new("reddit", "Reddit", "https://www.reddit.com/", "https://www.reddit.com/search/?q={0}",
            ["reddit"]),
        new("x", "X", "https://x.com/", "https://x.com/search?q={0}",
            ["twitter", "x.com"]),
        new("facebook", "Facebook", "https://www.facebook.com/", null,
            ["facebook", "臉書", "脸书"]),
        new("instagram", "Instagram", "https://www.instagram.com/", null,
            ["instagram"]),
        new("netflix", "Netflix", "https://www.netflix.com/", "https://www.netflix.com/search?q={0}",
            ["netflix", "網飛", "网飞"]),
        new("twitch", "Twitch", "https://www.twitch.tv/", "https://www.twitch.tv/search?term={0}",
            ["twitch"]),
        new("wikipedia", "Wikipedia", "https://www.wikipedia.org/", "https://en.wikipedia.org/w/index.php?search={0}",
            ["wikipedia", "wiki", "維基百科", "维基百科"]),
        new("amazon", "Amazon", "https://www.amazon.com/", "https://www.amazon.com/s?k={0}",
            ["amazon", "亞馬遜", "亚马逊"]),
        new("baidu", "Baidu", "https://www.baidu.com/", "https://www.baidu.com/s?wd={0}",
            ["baidu", "百度"]),
        new("bing", "Bing", "https://www.bing.com/", "https://www.bing.com/search?q={0}",
            ["bing", "必應", "必应"]),
        new("zhihu", "Zhihu", "https://www.zhihu.com/", "https://www.zhihu.com/search?type=content&q={0}",
            ["zhihu", "知乎"]),
        new("weibo", "Weibo", "https://weibo.com/", "https://s.weibo.com/weibo?q={0}",
            ["weibo", "微博"]),
        new("taobao", "Taobao", "https://www.taobao.com/", "https://s.taobao.com/search?q={0}",
            ["taobao", "淘寶", "淘宝"]),
        new("jd", "JD", "https://www.jd.com/", "https://search.jd.com/Search?keyword={0}",
            ["jd", "京東", "京东"]),
        new("stackoverflow", "Stack Overflow", "https://stackoverflow.com/", "https://stackoverflow.com/search?q={0}",
            ["stackoverflow", "stack overflow"]),
        new("gmail", "Gmail", "https://mail.google.com/", null,
            ["gmail"]),
        new("yahoo", "Yahoo", "https://www.yahoo.com/", "https://search.yahoo.com/search?p={0}",
            ["yahoo", "雅虎"]),
        new("duckduckgo", "DuckDuckGo", "https://duckduckgo.com/", "https://duckduckgo.com/?q={0}",
            ["duckduckgo"]),
    ];

    private static readonly Dictionary<string, SiteTarget> SiteAliasMap = BuildAliasMap();

    private static Dictionary<string, SiteTarget> BuildAliasMap()
    {
        var map = new Dictionary<string, SiteTarget>(StringComparer.OrdinalIgnoreCase);
        foreach (var site in KnownSites)
        {
            map[site.Key] = site;
            map[site.DisplayName] = site;
            foreach (string alias in site.Aliases) map[alias] = site;
        }
        return map;
    }

    internal static SiteTarget? ResolveSite(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        string original = raw.Trim();
        string cleaned = original.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ||
                         original.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            ? original : CleanTarget(original);
        if (cleaned.Length == 0) return null;
        if (SiteAliasMap.TryGetValue(cleaned, out var exact)) return exact;
        string compact = Regex.Replace(cleaned, @"[\s\-_]+", "");
        if (compact.Length != cleaned.Length && SiteAliasMap.TryGetValue(compact, out var compactMatch))
            return compactMatch;
        if (Command.NormalizeUrl(cleaned) is { } url && Uri.TryCreate(url, UriKind.Absolute, out var uri))
        {
            string host = uri.Host.ToLowerInvariant();
            if (host.StartsWith("www.", StringComparison.Ordinal)) host = host[4..];
            foreach (var site in KnownSites)
            {
                if (Uri.TryCreate(site.HomeUrl, UriKind.Absolute, out var homeUri))
                {
                    string homeHost = homeUri.Host.ToLowerInvariant();
                    if (homeHost.StartsWith("www.", StringComparison.Ordinal)) homeHost = homeHost[4..];
                    if (host == homeHost || host.EndsWith("." + homeHost, StringComparison.Ordinal))
                        return site with { HomeUrl = url };
                }
            }
            return new SiteTarget(host, host, url, null, []);
        }
        return null;
    }

    internal static SiteTarget? ResolveSiteFuzzy(string? raw, out bool usedFuzzy)
    {
        usedFuzzy = false;
        if (string.IsNullOrWhiteSpace(raw)) return null;
        if (ResolveSite(raw) is { } exact) return exact;

        string cleaned = CleanTarget(raw).ToLowerInvariant();
        if (cleaned.Length < 4 || cleaned.Length > 28) return null;
        string compact = Regex.Replace(cleaned, @"[\s\-_'.]+", "");
        if (compact.Length < 4) return null;

        // Guard common short ASR confusions for YouTube / GitHub / etc.
        if (compact is "utube" or "yutube" or "youtoob" or "yourtube" or "youtub" or "yotube" or "youtbe" or "优土" or "油土")
        {
            usedFuzzy = true;
            return SiteAliasMap["youtube"];
        }

        SiteTarget? best = null;
        int bestDist = int.MaxValue;
        bool tied = false;

        foreach (var kv in SiteAliasMap)
        {
            string key = Regex.Replace(kv.Key.ToLowerInvariant(), @"[\s\-_'.]+", "");
            if (key.Length < 4) continue;
            int maxDist = key.Length >= 7 ? 2 : 1;
            if (Math.Abs(key.Length - compact.Length) > maxDist) continue;
            int dist = DamerauLevenshtein(compact, key);
            if (dist > maxDist) continue;
            if (dist < bestDist)
            {
                bestDist = dist;
                best = kv.Value;
                tied = false;
            }
            else if (dist == bestDist && best?.Key != kv.Value.Key)
            {
                tied = true;
            }
        }

        if (best != null && !tied)
        {
            usedFuzzy = true;
            return best;
        }
        return null;
    }

    internal static int DamerauLevenshtein(string a, string b)
    {
        if (a.Length == 0) return b.Length;
        if (b.Length == 0) return a.Length;
        int[,] d = new int[a.Length + 1, b.Length + 1];
        for (int i = 0; i <= a.Length; i++) d[i, 0] = i;
        for (int j = 0; j <= b.Length; j++) d[0, j] = j;
        for (int i = 1; i <= a.Length; i++)
        {
            for (int j = 1; j <= b.Length; j++)
            {
                int cost = a[i - 1] == b[j - 1] ? 0 : 1;
                d[i, j] = Math.Min(
                    Math.Min(d[i - 1, j] + 1, d[i, j - 1] + 1),
                    d[i - 1, j - 1] + cost);
                if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1])
                    d[i, j] = Math.Min(d[i, j], d[i - 2, j - 2] + 1);
            }
        }
        return d[a.Length, b.Length];
    }

    internal static double Similarity(string a, string b)
    {
        string la = Regex.Replace(a.Trim().ToLowerInvariant(), @"[\s\-_]+", "");
        string lb = Regex.Replace(b.Trim().ToLowerInvariant(), @"[\s\-_]+", "");
        if (la.Length == 0 && lb.Length == 0) return 1.0;
        if (la.Length == 0 || lb.Length == 0) return 0.0;
        int maxLen = Math.Max(la.Length, lb.Length);
        return 1.0 - ((double)DamerauLevenshtein(la, lb) / maxLen);
    }

    internal static string? FuzzyPickBest(string query, IEnumerable<string> candidates, double minSimilarity = 0.72)
    {
        if (string.IsNullOrWhiteSpace(query)) return null;
        string? best = null;
        double bestScore = 0;
        double secondScore = 0;
        foreach (string raw in candidates)
        {
            if (string.IsNullOrWhiteSpace(raw)) continue;
            double score = Similarity(query, raw);
            if (score > bestScore)
            {
                if (!string.Equals(best, raw, StringComparison.OrdinalIgnoreCase))
                    secondScore = bestScore;
                bestScore = score;
                best = raw;
            }
            else if (!string.Equals(best, raw, StringComparison.OrdinalIgnoreCase) && score > secondScore)
            {
                secondScore = score;
            }
        }
        if (best == null || bestScore < minSimilarity) return null;
        if (bestScore - secondScore < 0.08 && bestScore < 0.92) return null;
        return best;
    }

    internal static string CleanSearchQuery(string raw)
    {
        string s = raw.Trim().TrimEnd('.', '!', '?', '。', '！', '？', '"', '\'', '“', '”', '‘', '’');
        s = s.TrimStart('"', '\'', '“', '”', '‘', '’');
        s = Regex.Replace(s, @"^(?:about|for|of|regarding|on|關於|关于|一下)\s+", "", Options).Trim();
        return s.TrimEnd('.', '!', '?', '。', '！', '？');
    }

    internal static string StripSpokenFillers(string text)
    {
        string s = text.Trim().TrimStart('，', ',', '、', ';', '；', ' ');
        for (int i = 0; i < 6; i++)
        {
            string next = Regex.Replace(
                s,
                @"^(?:(?:hello|hi|hey|okay|ok|well|so|and|also|then|uh|um|erm|ah|actually|just|like|please|can\s+you|could\s+you|would\s+you|help\s+me(?:\s+to)?)(?:[,\s]+|$)|(?:你好|您好|哈囉|哈啰|嗨|嗯|啊|呃|那個|那个|就是|還有|还有|也|請幫我|请帮我|你幫我|你帮我|麻煩你|麻烦你|幫我|帮我|麻煩|麻烦|可以幫我|可以帮我|能不能幫我|能不能帮我|能幫我|能帮我|請|请|再|並|并)[，,、:\s]+)",
                "",
                Options).Trim();
            // Do not erase a standalone greeting when nothing follows it.
            if (next.Length == 0 || next == s) break;
            s = next;
        }
        // Collapse inline spoken hesitations such as "check, uh, first one" -> "check first one".
        s = Regex.Replace(s, @"(?:,\s*|\s+)(?:uh|um|erm|ah|呃|嗯)(?:,\s*|\s+)", " ", Options);
        return s.Trim().TrimEnd('。', '.', '!', '！', '?', '？', '，', ',', '、', ';', '；', ' ');
    }

    internal static SiteTarget? InferSiteFromTitle(string? title)
    {
        if (string.IsNullOrWhiteSpace(title)) return null;
        // Window titles are weak evidence. Browser names and incidental
        // substrings (notably "X" in "Example") are never website identities.
        var segments = Regex.Split(title.Trim(), @"\s+(?:-|—|–|\|)\s+")
            .Select(x=>x.Trim()).Where(x=>x.Length>0).ToList();
        if (segments.Count>0 && Regex.IsMatch(segments[^1],
            @"^(?:Google Chrome|Microsoft Edge|Mozilla Firefox|Firefox|Chromium|Brave|Safari|Opera|Arc)(?:\s.*)?$",Options))
            segments.RemoveAt(segments.Count-1);
        foreach(var segment in segments.AsEnumerable().Reverse())
            if(SiteAliasMap.TryGetValue(segment,out var exact))return exact;
        return null;
    }

    internal static string? BuildSearchUrl(string? siteKey, string? currentWindowTitle, string query)
    {
        if (string.IsNullOrWhiteSpace(query)) return null;
        SiteTarget? site = ResolveSite(siteKey) ?? InferSiteFromTitle(currentWindowTitle);
        if (site?.SearchUrlTemplate is not { Length: > 0 } template) return null;
        return string.Format(template, Uri.EscapeDataString(query.Trim()));
    }

    internal static TargetEntityKind Classify(string? raw, Func<string, bool>? isKnownApp = null)
    {
        string cleaned = CleanTarget(raw ?? "");
        if (cleaned.Length == 0) return TargetEntityKind.Control;
        if (Command.NormalizeUrl(cleaned) != null) return TargetEntityKind.Website;
        if (ResolveSite(cleaned) != null) return TargetEntityKind.Website;
        if (isKnownApp?.Invoke(CleanAppTarget(cleaned)) == true) return TargetEntityKind.Application;
        return TargetEntityKind.Control;
    }

    internal static bool IsKnownWebsiteName(string? raw) => ResolveSite(raw) != null;

    internal static string StripPolitePrefixes(string text)
    {
        string s = text.Trim().TrimStart('，', ',', '、', ';', '；', ' ');
        for (int i = 0; i < 4; i++)
        {
            string next = Regex.Replace(
                s,
                @"^(?:(?:請幫我|请帮我|你幫我|你帮我|麻煩你|麻烦你|幫我|帮我|麻煩|麻烦|可以幫我|可以帮我|能不能幫我|能不能帮我|能幫我|能帮我|請|请|再|並|并)[，,、:\s]*|(?:please|can\s+you|could\s+you|would\s+you|help\s+me(?:\s+to)?)\s+)",
                "",
                Options).Trim();
            if (next == s) break;
            s = next;
        }
        return s.TrimEnd('。', '.', '!', '！', '?', '？', '，', ',', '、', ';', '；', ' ');
    }

    internal static string CleanTarget(string raw)
    {
        string s = raw.Trim().TrimEnd('.', '!', '?', '。', '！', '？', '"', '\'', '“', '”', '‘', '’');
        s = s.TrimStart('"', '\'', '“', '”', '‘', '’');
        if (s.StartsWith("the ", StringComparison.OrdinalIgnoreCase)) s = s[4..].Trim();
        foreach (string suffix in new[] { " website", " site", " webpage", " page", " 網站", " 网站", " 網頁", " 网页" })
        {
            if (s.EndsWith(suffix, StringComparison.OrdinalIgnoreCase) && s.Length > suffix.Length)
                s = s[..^suffix.Length].Trim();
        }
        return s;
    }

    internal static string CleanAppTarget(string raw)
    {
        string s = raw.Trim().TrimEnd('.', '!', '?', '。', '！', '？', '"', '\'', '“', '”', '‘', '’');
        s = s.TrimStart('"', '\'', '“', '”', '‘', '’');
        if (s.StartsWith("the ", StringComparison.OrdinalIgnoreCase)) s = s[4..].Trim();
        for (int pass = 0; pass < 2; pass++)
        {
            // Preserve "谷歌浏览器"/"谷歌瀏覽器" (Chrome) and map generic browser names before stripping suffixes.
            if (s is "谷歌浏览器" or "谷歌瀏覽器") return s;
            if (s.ToLowerInvariant() is "web browser" or "browser" or "浏览器" or "瀏覽器") return "browser";
            string next = s;
            foreach (string suffix in new[] { " app", " application", " program", " browser", "应用", "應用", "软件", "軟體", "程序", "程式", "浏览器", "瀏覽器" })
            {
                if (next.EndsWith(suffix, StringComparison.OrdinalIgnoreCase) && next.Length > suffix.Length)
                {
                    next = next[..^suffix.Length].Trim();
                    break;
                }
            }
            if (next == s) break;
            s = next;
        }
        return s;
    }

    private static readonly Regex OpenVerbRegex = new(
        @"^(?:(?:open|go\s+to|visit|navigate\s+to|load|launch|start|run|switch\s+to)\s+|(?:打開|打开|開啟|开启|啟動|启动|訪問|访问|瀏覽|浏览|切換到|切换到|進入|进入|去)\s*)(.+)$",
        Options);

    private static readonly Regex SelectControlRegex = new(
        @"^(?:(?:select|pick|choose|click(?:\s+on)?|tap|press)\s+|(?:點擊|点击|點一下|点一下|點選|点选|選擇|选择|勾選|勾选|選(?!項|擇|手|舉)|选(?!项|择|手|举)|點(?!讚|赞)|点(?!赞))\s*)(.+)$",
        Options);

    private static readonly Regex InlineOpenThenSearchRegex = new(
        @"^(?:(?:open|go\s+to|visit)\s+|(?:打開|打开|開啟|开启|去|訪問|访问)\s*)(?<site>[^\s,，。]+?)(?:\s+(?:and\s+)?|\s*[,，]\s*)(?:(?:search(?:\s+for)?|look\s+up|find)\s+|(?:搜索|搜尋|搜一下|搜|查找)\s*)(?<query>.+)$",
        Options);

    private static readonly Regex SearchWithSiteRegex = new(
        @"^(?:(?:search(?:\s+for)?|look\s+up)\s+(?<q>.+?)\s+(?:on|in)\s+(?<site>[^\s,，。]+)|(?:在|用)\s*(?<site2>[^\s,，。]+?)\s*(?:上|裡|里)?\s*(?:搜索|搜尋|搜一下|搜|查找)\s*(?<q2>.+))$",
        Options);

    private static readonly Regex StandaloneSearchRegex = new(
        @"^(?:search(?:\s+for)?|look\s+up|搜索|搜尋|搜一下|搜|查找)\s*(.+)$",
        Options);

    private static readonly Regex TrailingOpenResultRegex = new(
        @"^(?<query>.+?)(?:\s*(?:然後|然后|並|并|再)?\s*(?:打開|打开|點擊|点击|點開|点开|播放|觀看|观看)(?:第一個|第一个|這個|这个|它|影片|視頻|视频)?|\s+(?:and\s+)?(?:open|click|play|watch)(?:\s+(?:it|the\s+first(?:\s+(?:one|video|result))?|that\s+video|first\s+result))?)$",
        Options);

    private static readonly Regex StandaloneOpenResultRegex = new(
        @"^(?:(?:打開|打开|點開|点开|點擊|点击|播放|觀看|观看)(?:第一個|第一个|這個|这个|它|影片|視頻|视频|結果|结果)|(?:open|click|play|watch)\s+(?:it|the\s+first(?:\s+(?:one|video|result))?|first\s+(?:video|result)|that(?:\s+video)?))$",
        Options);

    internal static List<CompoundStep>? TryDecompose(string raw, Func<string, bool>? isKnownApp = null)
    {
        string trimmed = raw.Trim();
        if (trimmed.Length == 0) return null;

        // Never split explicit literal typing commands.
        if (Command.RequiresAtomicRouting(trimmed) ||
            Regex.IsMatch(trimmed, @"^(?:please[,\s]+)?(?:enter|write|input)\s+", Options))
            return null;

        string[] rawClauses = Regex.Split(
            trimmed,
            @"(?:\s*,?\s+(?:and\s+then|then)\s+|\s*[，,；;]\s*|\s*(?:然後|然后|接著|接着|並且|并且|再去)\s*)",
            Options);

        var cleanedClauses = rawClauses
            .Select(StripPolitePrefixes)
            .Where(c => c.Length > 0)
            .ToList();

        // Drop standalone greeting/filler clauses (e.g. "Hello, open Chrome.") when real action clauses exist.
        var nonGreetingClauses = cleanedClauses
            .Where(c => !Regex.IsMatch(c, @"^(?:hello|hi|hey|yo|uh|um|erm|ah|ok|okay|well|thanks|thank\s+you|你好|您好|哈囉|哈啰|嗨|嗯|啊|呃)$", Options))
            .ToList();
        if (nonGreetingClauses.Count > 0)
            cleanedClauses = nonGreetingClauses;

        if (cleanedClauses.Count == 0) return null;

        // Preserve verified single-window sequences ("Click Settings then click Dark then verify Enabled")
        // so Review.cs handles them with strict exact-label preview.
        if (cleanedClauses.Count >= 2 &&
            cleanedClauses[^1].StartsWith("verify ", StringComparison.OrdinalIgnoreCase))
            return null;

        var steps = new List<CompoundStep>();
        string? activeSiteKey = null;
        string? lastQuery = null;

        foreach (string clause in cleanedClauses)
        {
            if (Command.RequiresAtomicRouting(clause))
                return null;
            // Further split English "and" only when the right side starts with an explicit action verb.
            var subClauses = Regex.Split(
                clause,
                @"\s+and\s+(?=(?:open|go\s+to|visit|launch|search|look\s+up|find|click|select|pick|choose|play|watch)\b)",
                Options)
                .Select(StripPolitePrefixes)
                .Where(c => c.Length > 0);

            foreach (string sub in subClauses)
            {
                AppendCompoundSteps(sub, steps, ref activeSiteKey, ref lastQuery, isKnownApp);
            }
        }

        // Only engage the compound pipeline when it contains at least one non-trivial desktop/web action
        // (multiple steps, a known website open, or a site search).
        bool hasWebOrSearch = steps.Any(s => s.Kind is CompoundStepKind.OpenWebsite or CompoundStepKind.SearchSite or CompoundStepKind.OpenSearchResult);
        bool hasLaunch = steps.Any(s => s.Kind == CompoundStepKind.LaunchApp);
        if (steps.Count >= 2 && (hasWebOrSearch || hasLaunch))
            return steps;
        if (steps.Count == 1 && steps[0].Kind is CompoundStepKind.SearchSite or CompoundStepKind.OpenWebsite)
            return steps;
        return null;
    }

    private static void AppendCompoundSteps(
        string clause,
        List<CompoundStep> steps,
        ref string? activeSiteKey,
        ref string? lastQuery,
        Func<string, bool>? isKnownApp)
    {
        // 1. "打開 Youtube 搜索 OpenAI Skydive 發佈視頻 [打開]"
        var inline = InlineOpenThenSearchRegex.Match(clause);
        if (inline.Success)
        {
            string siteRaw = inline.Groups["site"].Value.Trim();
            string queryRaw = inline.Groups["query"].Value.Trim();
            if (ResolveSite(siteRaw) is { } site)
            {
                activeSiteKey = site.Key;
                bool wantsOpenResult = TryStripTrailingOpenResult(queryRaw, out string cleanQuery);
                steps.Add(new(CompoundStepKind.OpenWebsite, site.DisplayName, Url: site.HomeUrl, SiteKey: site.Key));
                if (cleanQuery.Length > 0)
                {
                    lastQuery = cleanQuery;
                    steps.Add(new(CompoundStepKind.SearchSite, cleanQuery, SiteKey: site.Key, Query: cleanQuery));
                    if (wantsOpenResult)
                        steps.Add(new(CompoundStepKind.OpenSearchResult, cleanQuery, SiteKey: site.Key, Query: cleanQuery));
                }
                return;
            }
        }

        // 2. "search X on YouTube" / "在 YouTube 搜索 X"
        var onSite = SearchWithSiteRegex.Match(clause);
        if (onSite.Success)
        {
            string siteRaw = onSite.Groups["site"].Success ? onSite.Groups["site"].Value : onSite.Groups["site2"].Value;
            string queryRaw = onSite.Groups["q"].Success ? onSite.Groups["q"].Value : onSite.Groups["q2"].Value;
            if (ResolveSite(siteRaw) is { } site)
            {
                activeSiteKey = site.Key;
                bool wantsOpenResult = TryStripTrailingOpenResult(queryRaw, out string cleanQuery);
                lastQuery = cleanQuery;
                steps.Add(new(CompoundStepKind.SearchSite, cleanQuery, SiteKey: site.Key, Query: cleanQuery));
                if (wantsOpenResult)
                    steps.Add(new(CompoundStepKind.OpenSearchResult, cleanQuery, SiteKey: site.Key, Query: cleanQuery));
                return;
            }
        }

        // 3. Standalone "open the first video" / "打開第一個" / "播放"
        if (StandaloneOpenResultRegex.IsMatch(clause) && lastQuery != null)
        {
            steps.Add(new(CompoundStepKind.OpenSearchResult, lastQuery, SiteKey: activeSiteKey, Query: lastQuery));
            return;
        }

        // 4. Standalone "搜索 X" / "search for X"
        var searchMatch = StandaloneSearchRegex.Match(clause);
        if (searchMatch.Success)
        {
            string queryRaw = searchMatch.Groups[1].Value.Trim();
            bool wantsOpenResult = TryStripTrailingOpenResult(queryRaw, out string cleanQuery);
            if (cleanQuery.Length > 0)
            {
                lastQuery = cleanQuery;
                steps.Add(new(CompoundStepKind.SearchSite, cleanQuery, SiteKey: activeSiteKey, Query: cleanQuery));
                if (wantsOpenResult)
                    steps.Add(new(CompoundStepKind.OpenSearchResult, cleanQuery, SiteKey: activeSiteKey, Query: cleanQuery));
                return;
            }
        }

        // 5. "打開 Chrome" / "打開 YouTube" / "open github.com" / "打開 設定"
        var openMatch = OpenVerbRegex.Match(clause);
        if (openMatch.Success)
        {
            string target = openMatch.Groups[1].Value.Trim();
            if (OpenRouting.Parse(clause) is { Kind: OpenKind.Application } explicitApp)
            {
                if (isKnownApp?.Invoke(explicitApp.Target) == true)
                    steps.Add(new(CompoundStepKind.LaunchApp, explicitApp.Target));
                else
                    steps.Add(new(CompoundStepKind.CommandText, clause));
                return;
            }
            if (Command.NormalizeUrl(target) is { } url)
            {
                var site = ResolveSite(url);
                activeSiteKey = site?.Key;
                if (steps.Count > 0 && steps[^1].Kind == CompoundStepKind.LaunchApp && steps[^1].Url == null)
                    steps[^1] = steps[^1] with { Url = url, SiteKey = site?.Key };
                else
                    steps.Add(new(CompoundStepKind.OpenWebsite, site?.DisplayName ?? target, Url: url, SiteKey: site?.Key));
                return;
            }
            if (ResolveSite(target) is { } knownSite)
            {
                activeSiteKey = knownSite.Key;
                if (steps.Count > 0 && steps[^1].Kind == CompoundStepKind.LaunchApp && steps[^1].Url == null)
                    steps[^1] = steps[^1] with { Url = knownSite.HomeUrl, SiteKey = knownSite.Key };
                else
                    steps.Add(new(CompoundStepKind.OpenWebsite, knownSite.DisplayName, Url: knownSite.HomeUrl, SiteKey: knownSite.Key));
                return;
            }
            if (OpenRouting.Parse(clause) != null)
                steps.Add(new(CompoundStepKind.OpenTarget, clause));
            else
                steps.Add(new(CompoundStepKind.ClickControl, CleanTarget(target)));
            return;
        }

        // 6. "選xxx" / "選擇 xxx" / "click xxx" / "select xxx"
        var selectMatch = SelectControlRegex.Match(clause);
        if (selectMatch.Success)
        {
            string label = CleanTarget(selectMatch.Groups[1].Value);
            if (label.Length > 0)
            {
                steps.Add(new(CompoundStepKind.ClickControl, label));
                return;
            }
        }

        // 7. Bare URL / known website / app / raw command fallback
        if (Command.NormalizeUrl(clause) is { } bareUrl)
        {
            var site = ResolveSite(bareUrl);
            activeSiteKey = site?.Key;
            if (steps.Count > 0 && steps[^1].Kind == CompoundStepKind.LaunchApp && steps[^1].Url == null)
                steps[^1] = steps[^1] with { Url = bareUrl, SiteKey = site?.Key };
            else
                steps.Add(new(CompoundStepKind.OpenWebsite, site?.DisplayName ?? bareUrl, Url: bareUrl, SiteKey: site?.Key));
            return;
        }
        string bareAppCandidate = CleanAppTarget(clause);
        if (isKnownApp?.Invoke(bareAppCandidate) == true)
        {
            steps.Add(new(CompoundStepKind.LaunchApp, bareAppCandidate));
            return;
        }
        steps.Add(new(CompoundStepKind.CommandText, clause));
    }

    internal static bool TryStripTrailingOpenResult(string rawQuery, out string cleanQuery)
    {
        string trimmed = rawQuery.Trim().TrimEnd('.', '!', '?', '。', '！', '？', '"', '\'');
        var match = TrailingOpenResultRegex.Match(trimmed);
        if (match.Success)
        {
            string q = match.Groups["query"].Value.Trim().TrimEnd('的', ',', '，', ' ');
            if (q.Length >= 2)
            {
                cleanQuery = q;
                return true;
            }
        }
        cleanQuery = trimmed;
        return false;
    }

    internal static bool IsAdIndicatorText(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return false;
        string lower = text.Trim().ToLowerInvariant();
        return lower is "sponsored" or "ad" or "promoted" or "廣告" or "广告" or "贊助" or "赞助" or "paid promotion"
            || lower.StartsWith("sponsored ·", StringComparison.Ordinal)
            || lower.StartsWith("ad ·", StringComparison.Ordinal)
            || lower.Contains("sponsored", StringComparison.Ordinal) && lower.Length <= 40;
    }

    internal static bool IsNoiseSearchControlText(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return true;
        string lower = text.Trim().ToLowerInvariant();
        if (lower is "home" or "shorts" or "subscriptions" or "youtube" or "sign in" or "search" or "skip navigation"
            or "clear search query" or "search with your voice" or "filters" or "首頁" or "首页" or "訂閱內容" or "订阅"
            or "登入" or "登录" or "搜尋" or "搜索" or "篩選器" or "筛选" or "menu" or "guide"
            or "all" or "unwatched" or "watched" or "videos" or "recently uploaded" or "live" or "ask youtube"
            or "watch" or "learn more" or "create" or "subscribe" or "history" or "playlists" or "watch later"
            or "you" or "more" or "settings" or "summary" or "like" or "share" or "save")
            return true;
        if (Regex.IsMatch(lower, @"^\d{1,2}:\d{2}(?::\d{2})?$")) return true; // video duration badge
        if (Regex.IsMatch(lower, @"^\d+(?:\.\d+)?[kmb]?\s+(?:views?|subscribers?)$")) return true;
        return false;
    }

    internal static List<SearchResultCard> BuildSearchResultCards(
        IReadOnlyList<SearchCardNode> nodes,
        double viewportLeft,
        double viewportTop,
        double viewportWidth)
    {
        bool wideLayout = viewportWidth >= 700;
        double navRailMaxRight = viewportLeft + 250;
        double minContentTop = viewportTop + 145;

        static bool IsNavSubscriptionNoise(string name) =>
            name.EndsWith(". New content available.", StringComparison.OrdinalIgnoreCase) ||
            name.StartsWith("Go to channel ", StringComparison.OrdinalIgnoreCase);

        // Identify candidate main-feed title hyperlinks (never sidebar nav, filter chips, or ad CTAs).
        var primaries = nodes
            .Where(n => n.Role == "Hyperlink")
            .Where(n => n.Top >= minContentTop && (n.Right - n.Left) >= 90)
            .Where(n => !wideLayout || n.Right > navRailMaxRight)
            .Where(n => !string.IsNullOrWhiteSpace(n.Name) && n.Name.Trim().Length >= 8)
            .Where(n => !IsAdIndicatorText(n.Name) && !IsNoiseSearchControlText(n.Name) && !IsNavSubscriptionNoise(n.Name))
            .OrderBy(n => n.Top)
            .ThenBy(n => n.Left)
            .ToList();

        // Collapse duplicate Hyperlinks covering the exact same title box or secondary lines inside the same card
        // (e.g. ad description hyperlink sitting ~25px beneath the ad headline).
        var titles = new List<SearchCardNode>();
        foreach (var cand in primaries)
        {
            bool dupSameBox = titles.Any(t => Math.Abs(t.Top - cand.Top) <= 12 && Math.Abs(t.Left - cand.Left) <= 20);
            if (dupSameBox) continue;
            bool subLinkInSameCard = titles.Any(t =>
                cand.Top > t.Top &&
                cand.Top - t.Bottom <= 45 &&
                Math.Abs(cand.Left - t.Left) <= 40);
            if (subLinkInSameCard) continue;
            titles.Add(cand);
        }

        // Fallback if a page uses OCR/Text instead of Hyperlinks for results.
        if (titles.Count == 0)
        {
            titles = nodes
                .Where(n => n.Role is "Button" or "ListItem" or "Text" or "OCR")
                .Where(n => n.Top >= minContentTop && (n.Right - n.Left) >= 120)
                .Where(n => !wideLayout || n.Right > navRailMaxRight)
                .Where(n => !string.IsNullOrWhiteSpace(n.Name) && n.Name.Trim().Length >= 12)
                .Where(n => !IsAdIndicatorText(n.Name) && !IsNoiseSearchControlText(n.Name) && !IsNavSubscriptionNoise(n.Name))
                .OrderBy(n => n.Top)
                .ToList();
        }

        var cards = new List<SearchResultCard>(titles.Count);
        for (int i = 0; i < titles.Count; i++)
        {
            var title = titles[i];
            // Bound vertical metadata collection before the next card in the same column so ad markers never bleed across cards.
            double nextSameColumnTop = double.MaxValue;
            for (int j = i + 1; j < titles.Count; j++)
            {
                var next = titles[j];
                bool sameColumn = Math.Min(next.Right, title.Right + 120) > Math.Max(next.Left, title.Left - 30);
                if (sameColumn && next.Top > title.Top + 10)
                {
                    nextSameColumnTop = next.Top;
                    break;
                }
            }
            double maxBottom = Math.Min(nextSameColumnTop - 5, title.Bottom + 210);
            double minTop = title.Top - 10;

            var metaParts = new List<string>();
            bool isSponsored = IsAdIndicatorText(title.Name);
            foreach (var n in nodes)
            {
                if (string.IsNullOrWhiteSpace(n.Name)) continue;
                if (n.Top < minTop || n.Top > maxBottom) continue;
                if (wideLayout && n.Right <= navRailMaxRight) continue;
                bool horizOverlap = Math.Min(n.Right, title.Right + 180) > Math.Max(n.Left, title.Left - 30);
                if (!horizOverlap) continue;
                if (IsAdIndicatorText(n.Name)) isSponsored = true;
                if (n.SourceIndex == title.SourceIndex && title.SourceIndex >= 0) continue;
                if (!string.Equals(n.Name.Trim(), title.Name.Trim(), StringComparison.OrdinalIgnoreCase))
                    metaParts.Add(n.Name.Trim());
            }

            string metadata = string.Join(" ", metaParts.Distinct(StringComparer.OrdinalIgnoreCase));
            cards.Add(new SearchResultCard(title, metadata, isSponsored));
        }
        return cards;
    }

    internal static int ScoreSearchResultCard(SearchResultCard card, string query)
    {
        if (card.IsSponsored || string.IsNullOrWhiteSpace(query)) return 0;
        int titleScore = ScoreSearchResultTitle(card.Primary.Name, query, card.Primary.Role);
        string combined = card.Primary.Name + " " + card.MetadataText;
        string combinedLower = combined.ToLowerInvariant();
        string qLower = CleanSearchQuery(query).Trim().ToLowerInvariant();
        if (qLower.Length == 0) return 0;

        int score = titleScore;

        // Cross-lingual release/new descriptors ("发布"/"刚发布"/"新产品" <-> "introducing"/"launch"/"new"/"demo").
        bool wantsRelease = qLower.Contains("发布") || qLower.Contains("發布") || qLower.Contains("发")
            || qLower.Contains("新产品") || qLower.Contains("新產品") || qLower.Contains("launch")
            || qLower.Contains("release") || qLower.Contains("new ") || qLower.Contains("latest");
        if (wantsRelease)
        {
            if (Regex.IsMatch(combinedLower, @"\b(?:introducing|launch|launches|launched|announce|announces|announced|release|releases|released|new\s+feature|demo|unveil)\b"))
                score += 14;
        }

        // Score entity / ASCII tokens against channel + description + summary metadata (e.g. "OpenAI" on channel row!).
        var combinedWords = Regex.Matches(combinedLower, @"[a-z0-9]{2,}")
            .Select(m => m.Value)
            .Distinct(StringComparer.Ordinal)
            .ToList();
        var queryTokens = Regex.Matches(qLower, @"[a-z0-9]{2,}")
            .Select(m => m.Value)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        foreach (string tok in queryTokens)
        {
            if (tok is "about" or "the" or "for" or "and" or "with" or "from" or "video" or "videos" or "by" or "just") continue;
            if (card.Primary.Name.Contains(tok, StringComparison.OrdinalIgnoreCase)) continue; // already scored in titleScore
            if (card.MetadataText.Contains(tok, StringComparison.OrdinalIgnoreCase))
            {
                score += tok.Length >= 5 ? 16 : 10;
            }
            else if (tok.Length >= 4)
            {
                int maxDist = tok.Length >= 7 ? 2 : 1;
                if (combinedWords.Any(w => Math.Abs(w.Length - tok.Length) <= maxDist && DamerauLevenshtein(w, tok) <= maxDist))
                    score += tok.Length >= 5 ? 13 : 8;
            }
        }

        return score;
    }

    internal static int ScoreSearchResultTitle(string candidateName, string query, string? role = null)
    {
        if (string.IsNullOrWhiteSpace(candidateName) || string.IsNullOrWhiteSpace(query)) return 0;
        if (IsAdIndicatorText(candidateName) || IsNoiseSearchControlText(candidateName)) return 0;
        // Avoid matching the search input box itself!
        if (role is "Edit" or "ComboBox") return 0;

        string lower = candidateName.Trim().ToLowerInvariant();
        string qClean = CleanSearchQuery(query);
        int score = 0;
        string qLower = qClean.Trim().ToLowerInvariant();
        if (qLower.Length == 0) return 0;
        if (lower.Contains(qLower, StringComparison.Ordinal)) score += 30;

        var candidateWords = Regex.Matches(lower, @"[a-z0-9]{2,}")
            .Select(m => m.Value)
            .Distinct(StringComparer.Ordinal)
            .ToList();

        var tokens = Regex.Matches(qLower, @"[a-z0-9]{2,}")
            .Select(m => m.Value)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        int matched = 0;
        foreach (string tok in tokens)
        {
            if (tok is "about" or "the" or "for" or "and" or "with" or "from" or "video" or "videos") continue;
            if (lower.Contains(tok, StringComparison.Ordinal))
            {
                score += tok.Length >= 5 ? 14 : 9;
                matched++;
            }
            else if (tok.Length >= 4)
            {
                // Fuzzy match ASR errors like "SkyDrive" <-> "Skydive"!
                int maxDist = tok.Length >= 7 ? 2 : 1;
                if (candidateWords.Any(w => Math.Abs(w.Length - tok.Length) <= maxDist && DamerauLevenshtein(w, tok) <= maxDist))
                {
                    score += tok.Length >= 5 ? 12 : 8;
                    matched++;
                }
            }
        }
        // Match CJK bigrams for Chinese search queries
        foreach (Match cjkRun in Regex.Matches(qLower, @"[\u4e00-\u9fff]{2,}"))
        {
            string run = cjkRun.Value;
            for (int i = 0; i < run.Length - 1; i++)
            {
                string bi = run.Substring(i, 2);
                if (bi is "發佈" or "發布" or "发布" or "視頻" or "视频" or "影片") continue;
                if (lower.Contains(bi, StringComparison.Ordinal))
                {
                    score += 8;
                    matched++;
                }
            }
            if (lower.Contains(run, StringComparison.Ordinal)) score += 12;
        }
        if (tokens.Count >= 2 && matched >= 2) score += 12;
        if (score <= 0) return 0;

        score += role switch
        {
            "Hyperlink" => 10,
            "Button" => 6,
            "ListItem" => 5,
            "Text" or "OCR" => 2,
            _ => 0
        };
        return score;
    }
}
