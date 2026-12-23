using System.Text.RegularExpressions;

namespace BlinkDive;

/// <summary>
/// Decides when a partial spoken transcript is already complete enough to start
/// acting, without waiting for the rest of the sentence. Uses the same command
/// grammar as typed input — no single-phrase hardcoding.
/// </summary>
internal static class EarlyIntent
{
    private const RegexOptions Options = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;

    private static readonly HashSet<string> OpenEndings = new(StringComparer.OrdinalIgnoreCase)
    {
        "and", "then", "to", "in", "on", "the", "a", "an", "for", "with",
        "at", "of", "into", "onto", "by", "from", "or", "but", "so",
        "please", "click", "open", "find", "press", "type", "launch",
        "select", "choose", "scroll", "follow", "ask", "go", "switch"
    };

    private static readonly HashSet<string> BareVerbs = new(StringComparer.OrdinalIgnoreCase)
    {
        "click", "open", "find", "press", "type", "launch", "select", "choose",
        "scroll", "follow", "ask", "please", "go", "switch", "start", "run"
    };

    private static readonly string[] ChineseOpenEndings =
    [
        "然后", "然後", "接着", "接著", "并且", "並且", "并", "並", "再",
        "打开", "打開", "点击", "點擊", "输入", "輸入", "查找", "启动", "啟動"
    ];

    internal static bool IsStop(string text)
    {
        string trimmed = text.Trim().TrimEnd('。', '.', '!', '！', '?', '？');
        if (trimmed.Length == 0) return false;
        try
        {
            if (Command.Parse(trimmed).Kind == Operation.Stop) return true;
        }
        catch (InvalidOperationException) { }
        string flat = trimmed.Replace(" ", "");
        return flat is "停止" or "取消" or "停" or "停下来" or "停下" or "停下來"
            or "結束" or "结束" or "退出" or "掰掰" or "拜拜" or "再見" or "再见"
            || flat.Equals("bye", StringComparison.OrdinalIgnoreCase)
            || flat.Equals("goodbye", StringComparison.OrdinalIgnoreCase)
            || flat.Equals("stopconversation", StringComparison.OrdinalIgnoreCase);
    }

    internal static bool EndsOpen(string text)
    {
        string outer = text.Trim();
        if (outer.Length == 0) return true;
        if (outer.EndsWith(',') || outer.EndsWith('，') || outer.EndsWith(';') || outer.EndsWith('、'))
            return true;
        string compact = Regex.Replace(outer, @"\s+", "");
        foreach (string ending in ChineseOpenEndings)
        {
            if (compact.EndsWith(ending, StringComparison.Ordinal)) return true;
        }
        string[] words = outer.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length == 0) return true;
        string last = words[^1].Trim(',', '.', ';', ':', '!', '?');
        return OpenEndings.Contains(last);
    }

    internal static bool SameCommand(string left, string right) =>
        string.Equals(Normalize(left), Normalize(right), StringComparison.OrdinalIgnoreCase);

    internal static bool HasCorrection(string text) =>
        Regex.IsMatch(text, @"\b(?:actually|i mean|no wait|sorry|instead)\b|不是|不對|不对|改成|改開|改开|改搜|換成|换成|算了|應該是|应该是", Options);

    /// <summary>
    /// Extracts the replacement instruction when the user corrects or pivots mid-action
    /// (e.g. "不對，打開 Edge" or "no, wait, search headphones").
    /// </summary>
    internal static bool TryExtractCorrection(string text, out string replacement)
    {
        replacement = "";
        if (Command.TryLiteralText(text, out _) || Command.StartsWithGuidance(text)) return false;
        string trimmed = text.Trim().TrimEnd('。', '.', '!', '！', '?', '？');
        if (trimmed.Length == 0) return false;
        var match = Regex.Match(
            trimmed,
            @"(?:^|[，,、\s])(?:不對|不对|不是那個|不是那个|不是這個|不是这个|不是|算了|改成|換成|换成|no,?\s*wait|actually|i\s+mean|sorry,?\s*instead|instead)[，,、:\s]+(.+)$",
            Options);
        if (match.Success)
        {
            string rest = StripFillerPrefix(match.Groups[1].Value);
            if (rest.Length >= 2)
            {
                replacement = rest;
                return true;
            }
        }
        var prefixSwap = Regex.Match(trimmed, @"^(?:改開|改开)\s*(.+)$", Options);
        if (prefixSwap.Success)
        {
            string target = prefixSwap.Groups[1].Value.Trim();
            if (target.Length >= 1)
            {
                replacement = "打开 " + target;
                return true;
            }
        }
        var searchSwap = Regex.Match(trimmed, @"^改搜\s*(.+)$", Options);
        if (searchSwap.Success)
        {
            string target = searchSwap.Groups[1].Value.Trim();
            if (target.Length >= 1)
            {
                replacement = "搜索 " + target;
                return true;
            }
        }
        return false;
    }

    internal static bool Extends(string later, string earlier)
    {
        string a = Normalize(later);
        string b = Normalize(earlier);
        if (b.Length == 0 || !a.StartsWith(b, StringComparison.OrdinalIgnoreCase)) return false;
        string rest = a[b.Length..].Trim();
        if (rest.Length == 0) return true;
        if (HasCorrection(later)) return false;
        return true;
    }

    /// <summary>
    /// True when the partial already names a complete action that can start now.
    /// Greetings, questions, dangling verbs, and unfinished clauses wait.
    /// </summary>
    internal static bool TryReady(string partial, out string command)
    {
        command = "";
        if (string.IsNullOrWhiteSpace(partial)) return false;
        string text = partial.Trim();
        if (IsStop(text))
        {
            command = text;
            return true;
        }
        if (EndsOpen(text) || IsBareVerb(text)) return false;
        if (DesktopAgent.IsGreetingOrIdentityQuery(text)) return false;

        Command parsed;
        try { parsed = Command.Parse(text); }
        catch (InvalidOperationException) { return false; }

        if (parsed.Kind is Operation.Ask or Operation.FollowUp or Operation.Task) return false;
        if (DesktopAgent.IsNaturalQuestionOrSentence(text) &&
            parsed.Kind == Operation.Find &&
            !Command.StartsWithGuidance(text))
            return false;

        if (parsed.Kind == Operation.Find &&
            !Command.StartsWithGuidance(text) &&
            EarlyIntent.SameCommand(parsed.Text, text))
        {
            if (Command.NormalizeUrl(text) != null || AppLauncher.CanResolveOrRunning(text))
            {
                command = text;
                return true;
            }
            return false;
        }

        if (parsed.Kind is Operation.Click or Operation.Find or Operation.Launch or Operation.Open
            or Operation.Type or Operation.Press or Operation.Scroll or Operation.Follow)
        {
            if (string.IsNullOrWhiteSpace(parsed.Text)) return false;
            if (parsed.Kind is Operation.Click or Operation.Find &&
                parsed.Text.Trim().Length < 2 &&
                parsed.ElementIndex == null)
                return false;
            command = text;
            return true;
        }

        return false;
    }

    internal static string StripFillerPrefix(string text)
    {
        string s = text.Trim().TrimStart('，', ',', '、', ';', '；', '。', ' ');
        for (int i = 0; i < 4; i++)
        {
            string next = Regex.Replace(
                s,
                @"^(?:(?:然后|然後|接着|接著|并且|並且|再|那|那个|那個|你帮我看|你幫我看|帮我看|幫我看|你帮我|你幫我|帮我|幫我|麻烦你|麻煩你|麻烦|麻煩|请|請)[，,、\s]*|" +
                @"(?:and\s+then|then|and|so|um|uh|well|ok|okay|please|can\s+you|could\s+you|help\s+me)\s+)",
                "",
                Options).Trim();
            if (next == s) break;
            s = next;
        }
        return s.TrimEnd('。', '.', '!', '！', '?', '？', '，', ',', '、', ' ');
    }

    internal static bool TryBrowserShortcut(string raw, out string shortcutCommand, out string hudLabel)
    {
        shortcutCommand = "";
        hudLabel = "";
        string core = StripFillerPrefix(raw);
        if (core.Length == 0) return false;
        core = Regex.Replace(
            core,
            @"^(?:在(?:我)?(?:当前|當前|现在|現在)?(?:这个|這個)?(?:谷歌|chrome|edge|firefox)?(?:浏览器|瀏覽器)(?:里面|裡面|里|裡)?[，,\s]*|in\s+(?:this|the|my)\s+(?:chrome\s+|edge\s+|firefox\s+)?browser[,\s]*)",
            "",
            Options).Trim();
        if (core.Length == 0) return false;
        string compact = Regex.Replace(core, @"\s+", "").ToLowerInvariant();

        if (Regex.IsMatch(compact, @"^(?:打开|打開|开|開|新建|新增|创建|創建)?(?:一个|一個|个|個)?(?:新的|新)?(?:标签页|標籤頁|标签|標籤|分页|分頁|tab)$") ||
            Regex.IsMatch(core, @"^(?:open\s+)?(?:a\s+)?new\s+tab$", Options))
        {
            shortcutCommand = "Press Ctrl+T";
            hudLabel = "New tab";
            return true;
        }
        if (Regex.IsMatch(compact, @"^(?:关闭|關閉|关掉|關掉|关|關)(?:这个|這個|当前|當前)?(?:标签页|標籤頁|标签|標籤|分页|分頁|tab)$") ||
            Regex.IsMatch(core, @"^close\s+(?:this\s+|the\s+)?tab$", Options))
        {
            shortcutCommand = "Press Ctrl+W";
            hudLabel = "Close tab";
            return true;
        }
        if (Regex.IsMatch(compact, @"^(?:刷新|重新载入|重新載入|重新加载|重新加載)(?:页面|頁面|网页|網頁)?$") ||
            Regex.IsMatch(core, @"^(?:refresh|reload)(?:\s+(?:this\s+|the\s+)?page)?$", Options))
        {
            shortcutCommand = "Press Ctrl+R";
            hudLabel = "Refresh";
            return true;
        }
        if (Regex.IsMatch(compact, @"^(?:后退|後退|返回上一页|返回上一頁|上一页|上一頁)$") ||
            Regex.IsMatch(core, @"^(?:go\s+)?back$", Options))
        {
            shortcutCommand = "Press Alt+Left";
            hudLabel = "Back";
            return true;
        }
        if (Regex.IsMatch(compact, @"^(?:前进|前進|下一页|下一頁)$") ||
            Regex.IsMatch(core, @"^(?:go\s+)?forward$", Options))
        {
            shortcutCommand = "Press Alt+Right";
            hudLabel = "Forward";
            return true;
        }
        if (Regex.IsMatch(compact, @"^(?:选中|選中|打开|打開|点|點)?地址栏$|^地址欄$") ||
            Regex.IsMatch(core, @"^(?:focus\s+)?address\s+bar$", Options))
        {
            shortcutCommand = "Press Ctrl+L";
            hudLabel = "Address bar";
            return true;
        }
        return false;
    }

    internal static List<string> SplitStreamingClauses(string raw)
    {
        string trimmed = raw.Trim();
        if (trimmed.Length == 0) return [];
        if (Regex.IsMatch(trimmed, @"^(?:please[,\s]+)?(?:type|enter|write|input|输入|輸入|打字)\s+", Options))
            return [trimmed];

        string[] parts = Regex.Split(
            trimmed,
            @"(?:[，,；;。!！?？]+|\s+(?:and\s+then|then|and|also)\s+|(?:然后|然後|接着|接著|并且|並且|再(?=(?:打开|打開|点击|點擊|搜索|搜尋|查找|输入|輸入|关闭|關閉|刷新|新建|切换|切換|滚动|滾動|按))))",
            Options);

        var result = new List<string>();
        for (int i = 0; i < parts.Length; i++)
        {
            string cleaned = StripFillerPrefix(parts[i]);
            bool isLast = i == parts.Length - 1;
            if (isLast)
            {
                // Preserve the tail slot (even 0–1 chars like "打" after "然后") so a completed
                // preceding clause is committed immediately instead of being treated as the tail!
                result.Add(cleaned);
            }
            else if (cleaned.Length >= 2)
            {
                result.Add(cleaned);
            }
        }
        return result;
    }

    internal static string ClauseCoreKey(string clause)
    {
        if (TryBrowserShortcut(clause, out string sc, out _))
            return Regex.Replace(sc, @"\s+", "").ToLowerInvariant();
        return Regex.Replace(StripFillerPrefix(clause), @"[\s，,。\.!！?？;；、""'“”‘’]+", "").ToLowerInvariant();
    }

    internal static bool IsClauseAlreadyDispatched(string clause, IReadOnlyCollection<string> dispatchedCores)
    {
        string key = ClauseCoreKey(clause);
        if (key.Length == 0) return true;
        foreach (string existing in dispatchedCores)
        {
            if (string.Equals(existing, key, StringComparison.OrdinalIgnoreCase)) return true;
            // Handle tiny ASR revisions wrapping the same already-started clause
            if (existing.Length >= 4 && key.Length >= 4 &&
                (key.Contains(existing, StringComparison.OrdinalIgnoreCase) ||
                 existing.Contains(key, StringComparison.OrdinalIgnoreCase)))
            {
                if (Math.Abs(key.Length - existing.Length) <= 4) return true;
            }
        }
        return false;
    }

    internal static bool IsActionableClause(string clause, out string executable)
    {
        executable = "";
        string cleaned = StripFillerPrefix(clause);
        if (cleaned.Length == 0 || EndsOpen(cleaned) || IsBareVerb(cleaned)) return false;
        if (TryBrowserShortcut(cleaned, out string shortcutCmd, out _))
        {
            executable = shortcutCmd;
            return true;
        }
        if (DesktopAgent.TrySearchQuery(cleaned) != null)
        {
            executable = cleaned;
            return true;
        }
        if (TryReady(cleaned, out string ready))
        {
            executable = ready;
            return true;
        }
        return false;
    }

    /// <summary>
    /// Extracts ready clauses in left-to-right speaking order so completed clauses begin
    /// executing immediately while the user is still speaking the rest of the sentence.
    /// </summary>
    internal static List<string> ExtractReadyClauses(
        string transcript,
        bool isFinal,
        IReadOnlyCollection<string> alreadyDispatched,
        out string? pendingTail)
    {
        pendingTail = null;
        if (Command.RequiresAtomicRouting(transcript))
        {
            // Wait for the final transcript: a literal or correction cannot be
            // split on punctuation/connectors and dispatched in pieces.
            return [];
        }
        var clauses = SplitStreamingClauses(transcript);
        if (clauses.Count == 0) return [];

        var ready = new List<string>();
        int committedCount = isFinal ? clauses.Count : clauses.Count - 1;
        for (int i = 0; i < committedCount; i++)
        {
            string clause = clauses[i];
            if (IsActionableClause(clause, out string exec) && !IsClauseAlreadyDispatched(clause, alreadyDispatched))
                ready.Add(exec);
        }
        if (!isFinal)
            pendingTail = clauses[^1];
        return ready;
    }

    private static bool IsBareVerb(string text)
    {
        string trimmed = Regex.Replace(text.Trim(), @"^(?:please[,\s]+)", "", Options).Trim();
        if (BareVerbs.Contains(trimmed)) return true;
        string compact = trimmed.Replace(" ", "");
        return compact is "打开" or "打開" or "点击" or "點擊" or "输入" or "輸入"
            or "查找" or "启动" or "啟動" or "按下" or "选择" or "選擇" or "打" or "开" or "開" or "点" or "點";
    }

    private static string Normalize(string text) =>
        Regex.Replace(text.Trim().TrimEnd('.', '!', '?', '。', '！', '？'), @"\s+", " ");
}
