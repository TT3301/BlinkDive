using System.Text.Json;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal sealed record DesktopAgentAction(
    string Action,
    string? App,
    string? Url,
    int? Id,
    string? Text,
    bool Submit,
    string? Keys,
    string? Direction,
    int? Amount,
    int? Ms,
    string? Summary,
    string? Question,
    string? Reason);

internal sealed record ConversationTurn(string Role, string Text);

internal sealed record PendingQuestionState(string OriginalGoal, string Question, string[] PriorTrace);

internal sealed class ConversationMemory
{
    private const int MaxTurns = 14;
    private readonly object gate = new();
    private readonly List<ConversationTurn> turns = [];

    public PendingQuestionState? PendingQuestion { get; set; }

    public void Add(string role, string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        string cleaned = text.Trim();
        if (cleaned.Length > 400) cleaned = cleaned[..400] + "…";
        lock (gate)
        {
            turns.Add(new ConversationTurn(role, cleaned));
            if (turns.Count > MaxTurns)
                turns.RemoveRange(0, turns.Count - MaxTurns);
        }
    }

    public ConversationTurn[] Snapshot()
    {
        lock (gate) return turns.ToArray();
    }

    public string FormatSummary()
    {
        lock (gate)
        {
            if (turns.Count == 0) return "";
            return string.Join("\n", turns.TakeLast(10).Select(t => $"{t.Role}: {t.Text}"));
        }
    }

    public Exchange? LastExchange()
    {
        lock (gate)
        {
            string? lastUser = turns.LastOrDefault(t => t.Role == "user")?.Text;
            string? lastAsst = turns.LastOrDefault(t => t.Role == "assistant")?.Text;
            return lastUser != null && lastAsst != null ? new Exchange(lastUser, lastAsst) : null;
        }
    }

    public void Clear()
    {
        lock (gate)
        {
            turns.Clear();
            PendingQuestion = null;
        }
    }
}

internal enum LocalStepKind { LaunchApp, OpenUrl, CommandText }
internal sealed record LocalCompositionalStep(LocalStepKind Kind, string Value, string? Url = null);

/// <summary>
/// OS-wide autonomous multi-step desktop agent for Windows:
/// - Works with ANY connected TextModel (ChatGPT/Codex or any of the 316 providers) without hardcoding phrases.
/// - Window changes, app launches, and browser navigations are first-class steps (never trigger "Window changed").
/// - Also provides a general compositional offline multi-clause splitter for app/URL combinations when no model is connected.
/// </summary>
internal static class DesktopAgent
{
    private const string SystemPrompt = GroundingSkill.DesktopAgentPrompt;

    internal static async Task<AgentLoopResult> RunAutonomousAsync(
        string goal,
        TextModel model,
        AgentOverlay overlay,
        bool guideMode,
        Func<FrontWindow?> getTargetWindow,
        Action<FrontWindow> setTargetWindow,
        Action<string> progress,
        CancellationToken token,
        int maxSteps = 8,
        Exchange? previousExchange = null,
        ConversationTurn[]? conversationHistory = null)
    {
        var trace = new List<string>();
        FrontWindow? current = getTargetWindow() ?? FrontWindow.TopExternal();
        Native.Pixel? lastAgentCursor = null;
        string[] installedApps = AppLauncher.GetAvailableAppNames();
        int antiPromiseRetries = 0;
        int duplicateClickGuards = 0;
        int consecutiveNoChange = 0;
        int consecutiveScrolls = 0;
        string? lastClickBucket = null;
        var clickedBuckets = new HashSet<string>(StringComparer.Ordinal);
        var hitScrollEdges = new HashSet<string>(StringComparer.Ordinal);
        bool multiStepGoal = GroundingSkill.IsMultiStepGoal(goal);
        bool zhGoal = ContainsCjk(goal);

        try
        {
            for (int step = 1; step <= maxSteps; step++)
            {
                token.ThrowIfCancellationRequested();
                if (await CheckPointerTakeover(lastAgentCursor, progress, token))
                {
                    string pausedDelta = UserTakeover.ConsumePausedContext(out int observedCount);
                    if (!string.IsNullOrEmpty(pausedDelta))
                    {
                        trace.Add(pausedDelta);
                        progress(PauseKeyConfig.ResumedStatus(Preferences.Read("AppLanguage", 0), observedCount));
                    }
                    if (Native.GetCursorPos(out var resumed)) lastAgentCursor = resumed;
                    step--;
                    continue;
                }
                progress("Working…");

                var openWindows = FrontWindow.ListWindows();
                if (FrontWindow.Current() is { } liveFg)
                {
                    current = liveFg;
                    setTargetWindow(liveFg);
                }
                else if (current != null && current.Refresh() is { } refreshed)
                {
                    current = refreshed;
                }

                string frontmostApp = current?.ProcessName ?? "Desktop";
                string frontmostTitle = current?.Title ?? "";
                Rect captureRect = current != null ? ScreenVerify.VisibleRectFor(current) : Rect.Empty;
                if (captureRect.IsEmpty && current != null) captureRect = current.Bounds;

                var targets = new List<Target>();
                if (current != null && !Native.IsIconic(current.Handle))
                {
                    try { targets.AddRange(await current.ReadControlsSnapshotAsync(token)); }
                    catch (Exception) when (!token.IsCancellationRequested) { }

                    int contentControls = targets.Count(t => captureRect.IsEmpty || (t.Box.Top - captureRect.Top) >= 90);
                    bool needsOcr = contentControls < 12 || (GroundingSkill.MentionsVisualColor(goal) &&
                        GroundingSkill.RankCandidates(goal, ElementSnapshot.Build(current.Handle.ToInt64(), "", targets, maxElements: 140).Elements, captureRect, 3).Count == 0);
                    if (needsOcr)
                    {
                        try { targets.AddRange(await Vision.WordsAsync(current, new Command(Operation.Find, ""), token)); }
                        catch (Exception) when (!token.IsCancellationRequested) { }
                    }
                }
                var snapshot = ElementSnapshot.Build(current?.Handle.ToInt64() ?? 0, "", targets, maxElements: 140, captureRect: captureRect);
                var topCandidates = GroundingSkill.RankCandidates(goal, snapshot.Elements, captureRect, maxCount: 8);
                string? viewportHint = GroundingSkill.BuildViewportHint(goal, snapshot.Elements, topCandidates);

                var payload = new
                {
                    goal,
                    previousConversation = previousExchange == null ? null : new { user = previousExchange.Question, assistant = previousExchange.Answer },
                    conversationHistory = conversationHistory?.TakeLast(10).Select(t => new { role = t.Role, text = t.Text }).ToArray(),
                    frontmostApp,
                    frontmostTitle,
                    viewportHint,
                    topCandidates = topCandidates.Select(c => new { id = c.Id, text = c.Text, role = c.Role, selected = c.Selected, pos = c.Pos }).ToArray(),
                    openWindows = openWindows.Take(20).Select(w => new { app = w.Process, title = w.Title, active = w.Active }).ToArray(),
                    installedApps = installedApps.Take(100).ToArray(),
                    controls = snapshot.Elements.Select(e => new
                    {
                        id = e.Index,
                        text = e.Name,
                        role = e.Role,
                        selected = e.Target.Checked,
                        pos = GroundingSkill.DescribePosition(captureRect, e.Target.Center)
                    }).ToArray(),
                    history = trace
                };

                progress("Thinking…");
                string custom = Preferences.ReadString("CustomInstructions");
                string effectivePrompt = string.IsNullOrWhiteSpace(custom)
                    ? SystemPrompt
                    : $"{SystemPrompt}\n\nUser custom instructions:\n{custom.Trim()}";
                string rawReply = await model.CompleteAgentAsync(effectivePrompt, JsonSerializer.Serialize(payload), token);
                token.ThrowIfCancellationRequested();
                if (await CheckPointerTakeover(lastAgentCursor, progress, token))
                {
                    if (Native.GetCursorPos(out var resumed)) lastAgentCursor = resumed;
                    step--;
                    continue;
                }

                var action = ParseAction(rawReply);

                // Guardrail: never let a small/low-end model abort an action goal with a verbal promise ("好的，我來選藍色").
                if (action.Action == "reply" && antiPromiseRetries < 2 &&
                    GroundingSkill.IsActionGoal(goal) && GroundingSkill.IsVerbalPromise(action.Text ?? ""))
                {
                    antiPromiseRetries++;
                    trace.Add(GroundingSkill.BuildAntiPromiseCorrection(goal, topCandidates, viewportHint));
                    continue;
                }

                switch (action.Action)
                {
                    case "reply":
                        return new AgentLoopResult(true, string.IsNullOrWhiteSpace(action.Text) ? "Hi! How can I help you?" : action.Text!.Trim(), step - 1, trace, IsReply: true);

                    case "done":
                        return new AgentLoopResult(true, string.IsNullOrWhiteSpace(action.Summary) ? "Done." : action.Summary!, step - 1, trace);

                    case "ask":
                        return new AgentLoopResult(false, string.IsNullOrWhiteSpace(action.Question) ? "Need your input to continue." : action.Question!, step - 1, trace, IsQuestion: true);

                    case "launch_app":
                    {
                        string appName = action.App ?? "";
                        if (string.IsNullOrWhiteSpace(appName))
                        {
                            trace.Add($"step {step}: launch_app skipped (missing app)");
                            continue;
                        }
                        if (guideMode)
                            return new AgentLoopResult(true, $"Guide mode: next step is open {appName}" + (string.IsNullOrWhiteSpace(action.Url) ? "." : $" ({action.Url})."), step - 1, trace);
                        progress($"Opening {appName}…");
                        try
                        {
                            string? url = string.IsNullOrWhiteSpace(action.Url) ? null : Command.NormalizeUrl(action.Url);
                            var (opened, launched) = await AppLauncher.LaunchOrSwitchAsync(appName, url, newWindow: false, TimeSpan.FromSeconds(10), token);
                            current = opened;
                            setTargetWindow(opened);
                            lastAgentCursor = null;
                            trace.Add($"step {step}: {(launched ? "opened" : "switched to")} {opened.ProcessName}" + (url != null ? $" ({url})" : ""));
                            await Task.Delay(400, token);
                        }
                        catch (Exception err)
                        {
                            trace.Add($"step {step}: launch_app({appName}) failed: {err.Message}");
                        }
                        break;
                    }

                    case "open_url":
                    {
                        string? url = string.IsNullOrWhiteSpace(action.Url) ? null : Command.NormalizeUrl(action.Url);
                        if (url == null)
                        {
                            trace.Add($"step {step}: open_url failed (invalid url)");
                            continue;
                        }
                        if (guideMode)
                            return new AgentLoopResult(true, $"Guide mode: next step is open {url}.", step - 1, trace);
                        progress($"Opening {url}…");
                        AppLauncher.OpenUrlDefault(url);
                        await Task.Delay(600, token);
                        if (FrontWindow.Current() is { } browserWin)
                        {
                            current = browserWin;
                            setTargetWindow(browserWin);
                        }
                        lastAgentCursor = null;
                        trace.Add($"step {step}: opened {url}");
                        break;
                    }

                    case "focus_window":
                    {
                        string query = action.App ?? "";
                        var found = FrontWindow.FindWindow(null, query);
                        if (found != null)
                        {
                            if (guideMode)
                                return new AgentLoopResult(true, $"Guide mode: switch to {found.Process}.", step - 1, trace);
                            progress($"Switching to {found.Process}…");
                            current = await FrontWindow.ActivateWindowAsync((nint)found.Hwnd, token);
                            setTargetWindow(current);
                            lastAgentCursor = null;
                            trace.Add($"step {step}: focused {found.Process} ({found.Title})");
                            await Task.Delay(250, token);
                        }
                        else if (!string.IsNullOrWhiteSpace(query) && AppLauncher.CanResolveOrRunning(query))
                        {
                            var (opened, _) = await AppLauncher.LaunchOrSwitchAsync(query, null, false, TimeSpan.FromSeconds(10), token);
                            current = opened;
                            setTargetWindow(opened);
                            lastAgentCursor = null;
                            trace.Add($"step {step}: launched {opened.ProcessName}");
                        }
                        else
                        {
                            trace.Add($"step {step}: focus_window({query}) not found");
                        }
                        break;
                    }

                    case "click":
                    {
                        if (current == null || action.Id is not { } elemId || snapshot.Resolve(elemId, current.Handle.ToInt64()) is not { } elem)
                        {
                            string validRange = snapshot.Elements.Count > 0 ? $"1..{snapshot.Elements.Count}" : "none";
                            string hint = topCandidates.Count > 0
                                ? $" Try one of: {string.Join(", ", topCandidates.Take(4).Select(c => $"#{c.Id} \"{c.Text}\""))}."
                                : " Scroll up/down to reveal the target.";
                            trace.Add($"[SYSTEM] click(#{action.Id}) not found (valid ids: {validRange}).{hint}");
                            continue;
                        }
                        string bucket = GroundingSkill.ClickElementBucket(elem.Name, captureRect, elem.Center);
                        if (elem.Checked == true || bucket == lastClickBucket || clickedBuckets.Contains(bucket))
                        {
                            if (!multiStepGoal)
                                return new AgentLoopResult(true, zhGoal ? $"已選擇 {elem.Name}。" : $"Selected {elem.Name}.", step - 1, trace);
                            duplicateClickGuards++;
                            if (duplicateClickGuards >= 2)
                                return new AgentLoopResult(false, zhGoal
                                    ? "頁面上還有必選項目尚未決定，請告訴我你想選哪些選項？"
                                    : "Some required options still need your choice before continuing. Which options would you like?", step - 1, trace, IsQuestion: true);
                            trace.Add($"[SYSTEM] \"{elem.Name}\" is already selected or clicked. Do NOT click it again. Move to the next unselected option, scroll, or ask the user.");
                            continue;
                        }
                        if (guideMode)
                        {
                            overlay.ShowTarget(elem.Box, $"Guide · #{elemId} {elem.Name}", guideMode: true, animate: true, hideAfterMs: 3200);
                            await overlay.GlideCursorAsync(elem.Center, elem.Name, guideMode: true, ripple: true, token);
                            return new AgentLoopResult(true, $"Guide mode: click “{elem.Name}”.", step - 1, trace);
                        }
                        progress($"Clicking {elem.Name}…");
                        current = await FrontWindow.ActivateWindowAsync(current.Handle, token);
                        setTargetWindow(current);
                        var beforeClick = ScreenVerify.Capture(current);
                        overlay.ShowTarget(elem.Box, elem.Name, guideMode: false, animate: true, hideAfterMs: 1200);
                        await overlay.GlideCursorAsync(elem.Center, elem.Name, guideMode: false, ripple: true, token);
                        await current.ClickPointDirectAsync(elem.Center, () => token.ThrowIfCancellationRequested(), token);
                        lastAgentCursor = new Native.Pixel((int)Math.Round(elem.Center.X), (int)Math.Round(elem.Center.Y));
                        lastClickBucket = bucket;
                        clickedBuckets.Add(bucket);
                        consecutiveScrolls = 0;
                        hitScrollEdges.Clear();
                        await Task.Delay(350, token);
                        var clickDiff = ScreenVerify.Compare(beforeClick, ScreenVerify.Capture(current.Refresh() ?? current));
                        string clickVerdict = clickDiff.ScreenChanged ? $"[changed {clickDiff.PixelDiffPercent}%]" : "[no visual change]";
                        trace.Add($"clicked #{elemId} ({elem.Name}) {clickVerdict}");
                        if (clickDiff.ScreenChanged)
                        {
                            consecutiveNoChange = 0;
                            if (!multiStepGoal)
                                return new AgentLoopResult(true, zhGoal ? $"已點擊 {elem.Name}。" : $"Clicked {elem.Name}.", step, trace);
                        }
                        else if (++consecutiveNoChange >= 3)
                        {
                            return new AgentLoopResult(false, zhGoal
                                ? "畫面沒有再變化，可能有必選項目未完成。要選哪一項？"
                                : "No visual change detected. Which remaining option would you like to select?", step, trace, IsQuestion: true);
                        }
                        break;
                    }

                    case "type":
                    {
                        if (current == null || string.IsNullOrEmpty(action.Text))
                        {
                            trace.Add($"step {step}: type skipped");
                            continue;
                        }
                        if (guideMode)
                            return new AgentLoopResult(true, $"Guide mode: type “{action.Text}”.", step - 1, trace);
                        progress("Typing…");
                        current = await FrontWindow.ActivateWindowAsync(current.Handle, token);
                        await current.TypeDirectAsync(action.Text, () => token.ThrowIfCancellationRequested(), token);
                        if (action.Submit)
                            await current.SendShortcutAsync(KeyShortcut.Parse("Enter"), () => token.ThrowIfCancellationRequested(), token);
                        trace.Add($"step {step}: typed text" + (action.Submit ? " + Enter" : ""));
                        await Task.Delay(300, token);
                        break;
                    }

                    case "shortcut":
                    {
                        if (current == null || string.IsNullOrWhiteSpace(action.Keys))
                        {
                            trace.Add($"step {step}: shortcut skipped");
                            continue;
                        }
                        if (guideMode)
                            return new AgentLoopResult(true, $"Guide mode: press {action.Keys}.", step - 1, trace);
                        progress($"Pressing {action.Keys}…");
                        current = await FrontWindow.ActivateWindowAsync(current.Handle, token);
                        var shortcut = KeyShortcut.Parse(action.Keys);
                        await current.SendShortcutAsync(shortcut, () => token.ThrowIfCancellationRequested(), token);
                        trace.Add($"step {step}: pressed {shortcut.Label}");
                        await Task.Delay(300, token);
                        break;
                    }

                    case "scroll":
                    {
                        if (current == null) { trace.Add("scroll skipped"); continue; }
                        string dir = action.Direction == "up" ? "up" : "down";
                        if (hitScrollEdges.Contains(dir) || consecutiveScrolls >= 4)
                            return new AgentLoopResult(false, zhGoal
                                ? "已捲動到頁面邊界，仍找不到對應選項。請告訴我你要選哪一項？"
                                : "Reached the page boundary without finding the requested option. Which option should I pick?", step - 1, trace, IsQuestion: true);
                        int amount = Math.Clamp(action.Amount ?? 5, 1, 12);
                        if (guideMode)
                            return new AgentLoopResult(true, $"Guide mode: scroll {dir}.", step - 1, trace);
                        progress(dir == "up" ? "Scrolling up…" : "Scrolling down…");
                        current = await FrontWindow.ActivateWindowAsync(current.Handle, token);
                        var beforeScroll = ScreenVerify.Capture(current);
                        Rect scrollRect = ScreenVerify.VisibleRectFor(current);
                        if (scrollRect.IsEmpty) scrollRect = current.Bounds;
                        var center = new Point(Math.Round(scrollRect.X + scrollRect.Width / 2.0), Math.Round(scrollRect.Y + scrollRect.Height / 2.0));
                        await current.PointAsync(center, dir, token, () => { token.ThrowIfCancellationRequested(); return Task.CompletedTask; }, wheelDelta: amount * 150);
                        lastAgentCursor = new Native.Pixel((int)center.X, (int)center.Y);
                        consecutiveScrolls++;
                        lastClickBucket = null;
                        await Task.Delay(320, token);
                        var scrollDiff = ScreenVerify.Compare(beforeScroll, ScreenVerify.Capture(current.Refresh() ?? current));
                        string scrollVerdict = scrollDiff.ScreenChanged ? $"[changed {scrollDiff.PixelDiffPercent}%]" : "[no visual change — page edge]";
                        trace.Add($"scrolled {dir} x{amount} {scrollVerdict}");
                        if (!scrollDiff.ScreenChanged)
                        {
                            hitScrollEdges.Add(dir);
                            trace.Add($"[SYSTEM] Reached {(dir == "down" ? "bottom" : "top")} edge. Do NOT scroll {dir} again.");
                        }
                        else
                        {
                            consecutiveNoChange = 0;
                        }
                        break;
                    }

                    case "wait":
                    {
                        int ms = Math.Clamp(action.Ms ?? 600, 150, 3000);
                        progress("Waiting…");
                        await Task.Delay(ms, token);
                        trace.Add($"step {step}: waited {ms}ms");
                        break;
                    }
                }
            }

            return new AgentLoopResult(false, $"Stopped after {maxSteps} steps.", maxSteps, trace);
        }
        finally
        {
            if (!guideMode) overlay.HideAll();
        }
    }

    internal static DesktopAgentAction ParseAction(string raw)
    {
        string text = GroundingSkill.ExtractJsonObject(raw);
        int start = text.IndexOf('{');
        int end = text.LastIndexOf('}');
        if (start < 0 || end <= start)
        {
            // Smaller/conversational models sometimes answer greetings directly in prose instead of JSON.
            if (!string.IsNullOrWhiteSpace(text))
                return new DesktopAgentAction("reply", null, null, null, text, false, null, null, null, null, null, null, null);
            throw new InvalidOperationException("Agent returned an empty response.");
        }
        text = text[start..(end + 1)];

        using var doc = JsonDocument.Parse(text);
        var root = doc.RootElement;
        string rawAction = GroundingSkill.ReadStringFlexible(root, "action", "tool", "type") ?? "";
        string action = GroundingSkill.NormalizeDesktopActionName(rawAction);
        if (action is not ("reply" or "launch_app" or "open_url" or "focus_window" or "click" or "type" or "shortcut" or "scroll" or "wait" or "done" or "ask"))
            throw new InvalidOperationException($"Unsupported agent action: {action}");

        bool submit = root.TryGetProperty("submit", out var sb) &&
            (sb.ValueKind == JsonValueKind.True ||
             (sb.ValueKind == JsonValueKind.String && bool.TryParse(sb.GetString(), out bool parsedBool) && parsedBool));

        return new DesktopAgentAction(
            Action: action,
            App: GroundingSkill.ReadStringFlexible(root, "app", "application", "window"),
            Url: GroundingSkill.ReadStringFlexible(root, "url", "href"),
            Id: GroundingSkill.ReadIntFlexible(root, "id", "element_id", "target_id", "elementId"),
            Text: root.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String ? t.GetString() : null,
            Submit: submit,
            Keys: GroundingSkill.ReadStringFlexible(root, "keys", "key", "shortcut"),
            Direction: GroundingSkill.ReadStringFlexible(root, "direction", "dir")?.ToLowerInvariant(),
            Amount: GroundingSkill.ReadIntFlexible(root, "amount"),
            Ms: GroundingSkill.ReadIntFlexible(root, "ms", "duration"),
            Summary: GroundingSkill.ReadStringFlexible(root, "summary", "message"),
            Question: GroundingSkill.ReadStringFlexible(root, "question"),
            Reason: GroundingSkill.ReadStringFlexible(root, "reason"));
    }

    // MARK: - General Compositional Offline Multi-Clause Pipeline (Zero Hardcoding)

    internal static List<LocalCompositionalStep>? TryParseCompositionalPlan(string raw)
    {
        string trimmed = raw.Trim();
        if (trimmed.Length == 0) return null;

        // Explicit literal typing commands must never be split into multi-step actions.
        if (Regex.IsMatch(trimmed, @"^(?:please[,\s]+)?(?:type|enter|write|input|输入|輸入|打字)\s+",
                RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
            return null;

        // "open chatgpt.com in chrome" / "用 Chrome 打开 chatgpt.com"
        if (TryParseUrlInBrowser(trimmed, out string browserApp, out string browserUrl))
            return [new(LocalStepKind.LaunchApp, browserApp, browserUrl)];

        var clauses = SplitClauses(trimmed);
        if (clauses.Count < 2) return null;

        var steps = new List<LocalCompositionalStep>();
        bool hasDesktopLaunch = false;

        foreach (string clause in clauses)
        {
            string stripped = StripLeadingActionVerb(clause);
            if (Command.NormalizeUrl(stripped) is { } url)
            {
                if (steps.Count > 0 && steps[^1].Kind == LocalStepKind.LaunchApp && steps[^1].Url == null)
                    steps[^1] = steps[^1] with { Url = url };
                else
                    steps.Add(new(LocalStepKind.OpenUrl, url));
                hasDesktopLaunch = true;
            }
            else if (TryExtractAppLaunch(clause, out string appName))
            {
                steps.Add(new(LocalStepKind.LaunchApp, appName));
                hasDesktopLaunch = true;
            }
            else
            {
                steps.Add(new(LocalStepKind.CommandText, clause));
            }
        }

        return hasDesktopLaunch ? steps : null;
    }

    internal static string? TrySearchQuery(string clause)
    {
        var match = Regex.Match(
            clause.Trim(),
            @"^(?:please[,\s]+)?(?:search(?:\s+for)?|look\s+up|find|查找|搜索|搜尋|搜一下|搜)\s*(.+)$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        if (!match.Success) return null;
        string query = match.Groups[1].Value.Trim().TrimEnd('.', '!', '?', '。', '！', '？', '"', '\'');
        return query.Length == 0 ? null : query;
    }

    internal static List<string> SplitClauses(string raw)
    {
        string[] parts = Regex.Split(
            raw.Trim(),
            @"(?:\s*,?\s+(?:and\s+then|then|and)\s+|\s*[，,]\s*|\s*(?:然后|然後|接着|接著|再去|并且|並且|并|並)\s*)",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        return parts.Select(p => p.Trim()).Where(p => p.Length > 0).ToList();
    }

    private static bool TryParseUrlInBrowser(string raw, out string app, out string url)
    {
        app = "";
        url = "";
        var en = Regex.Match(raw, @"^(?:please[,\s]+)?(?:open|visit|go to|load)\s+(\S+)\s+(?:in|with|on|using)\s+(.+)$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        if (en.Success &&
            Command.NormalizeUrl(en.Groups[1].Value) is { } enUrl &&
            AppLauncher.CanResolveOrRunning(en.Groups[2].Value))
        {
            app = en.Groups[2].Value.Trim();
            url = enUrl;
            return true;
        }
        var zh = Regex.Match(raw, @"^(?:请|請)?(?:用|在)\s*(.+?)\s*(?:打开|打開|访问|訪問|浏览|瀏覽)\s*(\S+)$");
        if (zh.Success &&
            Command.NormalizeUrl(zh.Groups[2].Value) is { } zhUrl &&
            AppLauncher.CanResolveOrRunning(zh.Groups[1].Value))
        {
            app = zh.Groups[1].Value.Trim();
            url = zhUrl;
            return true;
        }
        return false;
    }

    private static bool TryExtractAppLaunch(string clause, out string appName)
    {
        appName = "";
        string stripped = StripLeadingActionVerb(clause);
        if (stripped.Length == 0) return false;
        if (!AppLauncher.CanResolveOrRunning(stripped)) return false;
        appName = stripped;
        return true;
    }

    private static string StripLeadingActionVerb(string clause) =>
        Regex.Replace(
            clause.Trim(),
            @"^(?:please[,\s]+)?(?:(?:open|go to|switch to|launch|start|run|focus|visit|navigate to|load)\s+|(?:打开|打開|启动|啟動|切换到|切換到|访问|訪問|去|进入|進入|开启|開啟)\s*)",
            "",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant).Trim();

    internal static bool ContainsCjk(string text) =>
        text.Any(c => (c >= '\u4E00' && c <= '\u9FFF') || (c >= '\u3400' && c <= '\u4DBF'));

    internal static bool IsGreetingOrIdentityQuery(string raw)
    {
        string trimmed = raw.Trim().TrimEnd('.', '!', '?', '。', '！', '？', '~', '～');
        if (trimmed.Length == 0) return false;
        string lower = trimmed.ToLowerInvariant();
        if (lower is "hi" or "hello" or "hey" or "yo" or "hiya" or "sup" or "greetings"
            or "good morning" or "good afternoon" or "good evening" or "good night"
            or "how are you" or "how's it going" or "what's up" or "whats up"
            or "thanks" or "thank you" or "thx" or "ok" or "okay" or "bye" or "goodbye"
            or "who are you" or "what are you" or "what can you do" or "help" or "test" or "testing")
            return true;
        if (Regex.IsMatch(lower, @"^(?:hi|hello|hey)(?:[\s,!]+(?:blinkdive|there|assistant|ai))?$"))
            return true;
        string compact = Regex.Replace(trimmed, @"\s+", "");
        return compact is "你好" or "您好" or "哈囉" or "哈啰" or "嗨" or "早安" or "早上好" or "午安" or "下午好"
            or "晚安" or "晚上好" or "在嗎" or "在吗" or "謝謝" or "谢谢" or "感謝" or "感谢"
            or "你是誰" or "你是谁" or "你是什麼" or "你是什么" or "你能做什麼" or "你能做什么"
            or "你能幹嘛" or "你能干嘛" or "你會什麼" or "你会什么" or "幫助" or "帮助" or "測試" or "测试";
    }

    internal static bool IsNaturalQuestionOrSentence(string raw)
    {
        string trimmed = raw.Trim();
        if (trimmed.Length == 0) return false;
        if (trimmed.EndsWith('?') || trimmed.EndsWith('？')) return true;
        if (Regex.IsMatch(trimmed, @"^(?:what|why|how|when|where|who|which|can you|could you|would you|will you|do you|are you|is there|tell me|explain|describe|summarize|translate|write|draft|help me|i want|i need)\b", RegexOptions.IgnoreCase))
            return true;
        if (Regex.IsMatch(trimmed, @"^(?:什麼|什么|為什麼|为什么|怎麼|怎么|怎樣|怎样|哪裡|哪里|誰|谁|幫我|帮我|請幫|请帮|告訴我|告诉我|解釋|解释|翻譯|翻译|總結|总结|寫一|写一|請問|请问|可以幫|可以帮|能不能)"))
            return true;
        // 4+ words without explicit click/open/scroll/type verb is almost always conversational/task intent, not a button label.
        if (trimmed.Split(' ', StringSplitOptions.RemoveEmptyEntries).Length >= 4) return true;
        if (ContainsCjk(trimmed) && trimmed.Length >= 6) return true;
        return false;
    }

    internal static string BuildOfflineAssistantReply(string raw)
    {
        bool zh = ContainsCjk(raw);
        if (IsGreetingOrIdentityQuery(raw))
        {
            return zh
                ? "你好！我是 BlinkDive 桌面 AI 助手。\n目前離線狀態已支援打開任意 App／網站、滾動、點擊與輸入；點擊右側「Connect AI model」登入 ChatGPT 或連接任意 AI 模型後，就能直接自然對話並全自動幫你操作整台電腦。"
                : "Hi! I’m BlinkDive, your desktop AI assistant.\nOffline I can launch any app or website, scroll, click, and type right away. Click “Connect AI model” to sign in with ChatGPT or connect any of 300+ providers for full natural conversation and autonomous computer control.";
        }
        return zh
            ? "目前尚未連接 AI 模型。點擊右側「Connect AI model」登入 ChatGPT 或連接任意提供商後，即可直接自然對話、看懂螢幕並全自動跨視窗操作電腦。"
            : "No AI model is connected yet. Click “Connect AI model” to sign in with ChatGPT or connect any provider so BlinkDive can chat naturally, see your screen, and control apps autonomously.";
    }

    private static Task<bool> CheckPointerTakeover(Native.Pixel? lastAgentCursor, Action<string> progress, CancellationToken token) =>
        UserTakeover.PauseIfUserMovedAsync(lastAgentCursor, token, progress);
}
