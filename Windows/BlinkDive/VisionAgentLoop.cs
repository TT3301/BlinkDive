namespace BlinkDive;

internal sealed record AgentLoopResult(bool Succeeded, string Message, int StepsExecuted, IReadOnlyList<string> Trace, bool IsReply = false, bool IsQuestion = false);

/// <summary>
/// Multimodal Observe -> Ground (#N Set-of-Mark + VLM) -> Smooth Glide -> Act -> Adaptive Verify loop.
/// Stops immediately on cancellation, password fields, Guide mode, or physical pointer takeover.
/// </summary>
internal static class VisionAgentLoop
{
    internal static string? SpokenArrow(string text) => text.Trim().TrimEnd('.', '!', '。', '！').ToLowerInvariant() switch
    {
        "left" or "go left" or "left arrow" or "press left" or "左" or "向左" => "left",
        "right" or "go right" or "right arrow" or "press right" or "右" or "向右" => "right",
        "up" or "go up" or "up arrow" or "press up" or "上" or "向上" => "up",
        "down" or "go down" or "down arrow" or "press down" or "下" or "向下" => "down",
        _ => null
    };

    internal static string? RequestedFirstArrow(string goal)
    {
        var match = System.Text.RegularExpressions.Regex.Match(goal,
            @"(?i)^\s*play\b[^\r\n]*?\barrow keys[,.]?\s+start(?:ing)? with (left|right|up|down)(?: arrow)?[.!]?$");
        return match.Success ? SpokenArrow(match.Groups[1].Value) : null;
    }

    public static async Task<AgentLoopResult> RunAsync(
        string goal,
        IDesktopPlanner planner,
        AgentOverlay overlay,
        bool guideMode,
        Func<FrontWindow?> getTargetWindow,
        Action<FrontWindow> setTargetWindow,
        Action<string> progress,
        CancellationToken token,
        int? stepLimit = null,
        IReadOnlyList<string>? priorHistory = null,
        string? firstArrow = null)
    {
        int maxSteps = stepLimit ?? (planner is LayaModel ? 20 : 8);
        var trace = new List<string>();
        if (priorHistory != null)
            trace.AddRange(priorHistory.TakeLast(6));
        FrontWindow? current = FrontWindow.Current() ?? getTargetWindow() ?? FrontWindow.TopExternal();
        var gameWindow = planner is LayaModel && current != null && LayaModel.IsArrowGame(goal, current.ProcessName)
            ? current : null;
        int antiPromiseRetries = 0;
        int duplicateClickGuards = 0;
        int consecutiveNoChange = 0;
        int consecutiveScrolls = 0;
        string? lastClickBucket = null;
        string? lastNoChangeAction = null;
        var clickedBuckets = new HashSet<string>(StringComparer.Ordinal);
        var hitScrollEdges = new HashSet<string>(StringComparer.Ordinal);
        bool multiStepGoal = GroundingSkill.IsMultiStepGoal(goal);
        bool zhGoal = DesktopAgent.ContainsCjk(goal);

        try
        {
            if (gameWindow != null && planner is LayaModel laya && TileBoard.Requested(goal) &&
                gameWindow.Title.StartsWith("2048", StringComparison.OrdinalIgnoreCase))
            {
                setTargetWindow(gameWindow);
                return await ArrowTaskRunner.RunAsync(new TileBoard(), gameWindow, laya, goal, guideMode, progress, trace,
                    firstArrow ?? RequestedFirstArrow(goal), stepLimit, token);
            }
            for (int step = 1; step <= maxSteps; step++)
            {
                token.ThrowIfCancellationRequested();
                await UserTakeover.WaitWhilePausedAsync(token);
                using var interval = UserTakeover.PlanningInterval(token);
                ConsumePausedHandoff(trace, progress);
                progress("Working…");

                // Keep synced to the real foreground external window when user switches tabs/apps
                if (gameWindow != null)
                {
                    current = gameWindow.Refresh();
                    if (current == null || (FrontWindow.Current() is { } active && !gameWindow.SameWindow(active)))
                        return new AgentLoopResult(false, zhGoal ? "請切回遊戲視窗再繼續。" : "Return to the game window to continue.", step - 1, trace);
                }
                else if (FrontWindow.Current() is { } liveFg)
                {
                    current = liveFg;
                    setTargetWindow(liveFg);
                }
                else if (current == null)
                {
                    current = FrontWindow.TopExternal();
                }

                ElementSnapshot snapshot;
                string pngBase64;
                Rect captureRect = Rect.Empty;
                int imgWidth = 0;
                int imgHeight = 0;
                string procName = current?.ProcessName ?? "Desktop";
                string title = current?.Title ?? "";

                if (current != null && !Native.IsIconic(current.Handle) && current.Refresh() is { } live)
                {
                    current = live;
                    procName = live.ProcessName;
                    title = live.Title;
                    captureRect = ScreenVerify.VisibleRectFor(live);
                    if (captureRect.IsEmpty) captureRect = live.Bounds;
                    var targets = new List<Target>();
                    try { targets.AddRange(await live.ReadControlsSnapshotAsync(interval.Token)); }
                    catch (Exception) when (!token.IsCancellationRequested) { }
                    if (interval.IsCancellationRequested) { step--; continue; }
                    int contentControls = targets.Count(t => (t.Box.Top - captureRect.Top) >= 90);
                    bool needsOcr = gameWindow != null || contentControls < 12 || (GroundingSkill.MentionsVisualColor(goal) &&
                        GroundingSkill.RankCandidates(goal, ElementSnapshot.Build(live.Handle.ToInt64(), "", targets, maxElements: 140).Elements, captureRect, 3).Count == 0);
                    if (needsOcr)
                    {
                        try { targets.AddRange(await Vision.WordsAsync(live, new Command(Operation.Find, ""), interval.Token)); }
                        catch (Exception) when (!token.IsCancellationRequested) { }
                    }
                    if (interval.IsCancellationRequested) { step--; continue; }
                    snapshot = ElementSnapshot.Build(live.Handle.ToInt64(), "", targets, maxElements: 140, captureRect: captureRect);
                    var img = !planner.NeedsImage ? null : snapshot.Elements.Count > 0
                        ? SetOfMark.CaptureAnnotatedPngBase64(live, snapshot, maxWidth: 1600)
                        : ScreenVerify.CapturePngBase64(live, maxWidth: 1600);
                    pngBase64 = img?.Base64Png ?? "";
                    if (img != null)
                    {
                        imgWidth = img.Value.Width;
                        imgHeight = img.Value.Height;
                        captureRect = img.Value.CaptureRect;
                        snapshot = new ElementSnapshot(live.Handle.ToInt64(), img.Value.Hash, snapshot.Elements, captureRect);
                    }
                }
                else
                {
                    snapshot = new ElementSnapshot(0, "", []);
                    pngBase64 = "";
                }

                if (planner.NeedsImage && pngBase64.Length == 0)
                {
                    using var blank = new System.Drawing.Bitmap(64, 64);
                    using var stream = new MemoryStream();
                    blank.Save(stream, System.Drawing.Imaging.ImageFormat.Png);
                    pngBase64 = Convert.ToBase64String(stream.ToArray());
                }

                progress(planner is LayaModel ? "Laya…" : "Thinking…");
                string custom = Preferences.ReadString("CustomInstructions");
                string plannerGoal = string.IsNullOrWhiteSpace(custom)
                    ? goal
                    : $"{goal}\n\n[User preferences: {custom.Trim()}]";
                var action = gameWindow != null && step == 1 && (firstArrow ?? RequestedFirstArrow(goal)) is { } arrow
                    ? new VisionAction("press", Key: arrow)
                    : await UserTakeover.PlanAsync(interval, token,
                        ct => planner.NextActionAsync(plannerGoal, procName, title, snapshot.Elements, pngBase64, trace, ct, captureRect, imgWidth, imgHeight));
                if (action == null)
                {
                    step--;
                    continue;
                }

                if (action.Action == "reply")
                {
                    string replyText = string.IsNullOrWhiteSpace(action.Text) ? (action.Summary ?? "Hi! How can I help you?") : action.Text!.Trim();
                    if (antiPromiseRetries < 2 && GroundingSkill.IsActionGoal(goal) && GroundingSkill.IsVerbalPromise(replyText))
                    {
                        antiPromiseRetries++;
                        var topCands = GroundingSkill.RankCandidates(goal, snapshot.Elements, captureRect, 4);
                        var vpHint = GroundingSkill.BuildViewportHint(goal, snapshot.Elements, topCands);
                        trace.Add(GroundingSkill.BuildAntiPromiseCorrection(goal, topCands, vpHint));
                        continue;
                    }
                    return new AgentLoopResult(true, replyText, step - 1, trace, IsReply: true);
                }
                if (action.Action == "open_url")
                {
                    string? url = Command.NormalizeUrl(action.Text ?? "");
                    if (url != null)
                    {
                        if (guideMode)
                            return new AgentLoopResult(true, $"Guide mode: would open {url}.", step - 1, trace);
                        progress($"Opening {url}…");
                        AppLauncher.OpenUrlDefault(url);
                        await Task.Delay(500, token);
                        if (FrontWindow.TopExternal() is { } browserWin) { current = browserWin; setTargetWindow(browserWin); }
                        trace.Add($"open_url({url})");
                        continue;
                    }
                }
                if (action.Action == "done")
                {
                    string summary = string.IsNullOrWhiteSpace(action.Summary) ? "Done." : action.Summary!;
                    return new AgentLoopResult(true, summary, step - 1, trace);
                }
                if (action.Action == "ask")
                {
                    string question = string.IsNullOrWhiteSpace(action.Question) ? "Need clarification before continuing." : action.Question!;
                    return new AgentLoopResult(false, question, step - 1, trace, IsQuestion: true);
                }

                if (action.Action == "launch")
                {
                    if (guideMode)
                        return new AgentLoopResult(true, $"Guide mode: would open {action.App}.", step - 1, trace);
                    if (planner is LayaModel && trace.LastOrDefault()?.StartsWith($"launch({action.App}) ->", StringComparison.Ordinal) == true)
                        return new AgentLoopResult(false, zhGoal ? "應用程式已開啟，下一步要做什麼？" :
                            "The app is already open. What should I do next?", step - 1, trace, IsQuestion: true);
                    progress($"Opening {action.App}…");
                    var (opened, launched) = await AppLauncher.LaunchOrSwitchAsync(
                        action.App!, url: null, newWindow: false, TimeSpan.FromSeconds(18), token, current?.Handle.ToInt64());
                    current = opened;
                    setTargetWindow(opened);
                    lastClickBucket = null;
                    clickedBuckets.Clear();
                    hitScrollEdges.Clear();
                    consecutiveScrolls = 0;
                    consecutiveNoChange = 0;
                    trace.Add($"launch({action.App}) -> {(launched ? "launched" : "focused")} {opened.Title}");
                    await Task.Delay(350, token);
                    continue;
                }

                if (current == null)
                    return new AgentLoopResult(false, "No target window active. Say which app to open first.", step - 1, trace);

                if (gameWindow != null && FrontWindow.Current() is { } foreground && !gameWindow.SameWindow(foreground))
                    return new AgentLoopResult(false, zhGoal ? "請切回遊戲視窗再繼續。" : "Return to the game window to continue.", step - 1, trace);
                current = await FrontWindow.ActivateWindowAsync(current.Handle, token);
                setTargetWindow(current);

                var command = VisionPlanner.ToCommand(action);
                if (guideMode)
                {
                    if (action.ElementId is { } guideId && snapshot.Resolve(guideId, current.Handle.ToInt64()) is { } guideTarget)
                    {
                        overlay.ShowTarget(guideTarget.Box, $"Guide · #{guideId} {guideTarget.Name}", guideMode: true, animate: true, hideAfterMs: 3200);
                        await overlay.GlideCursorAsync(guideTarget.Center, $"#{guideId} {guideTarget.Name}", guideMode: true, ripple: true, token);
                    }
                    else if (action.X is { } gx && action.Y is { } gy)
                    {
                        Rect mapRect = !snapshot.CaptureRect.IsEmpty ? snapshot.CaptureRect : ScreenVerify.VisibleRectFor(current);
                        if (mapRect.IsEmpty) mapRect = current.Bounds;
                        var pt = ScreenVerify.Norm1000ToScreenPoint(mapRect, gx, gy);
                        overlay.ShowTarget(new Rect(pt.X - 18, pt.Y - 18, 36, 36), $"Guide · {action.Label ?? action.Reason}", guideMode: true, animate: true, hideAfterMs: 3200);
                        await overlay.GlideCursorAsync(pt, action.Label ?? "Guide", guideMode: true, ripple: true, token);
                    }
                    return new AgentLoopResult(true, $"Guide mode: next step is {command.Summary}.", step - 1, trace);
                }

                var before = ScreenVerify.Capture(current);
                string actionKey;

                if (action.ElementId is { } elemId)
                {
                    var target = snapshot.Resolve(elemId, current.Handle.ToInt64());
                    if (target == null)
                    {
                        string validRange = snapshot.Elements.Count > 0 ? $"1..{snapshot.Elements.Count}" : "none";
                        trace.Add($"[SYSTEM] Element #{elemId} not found (valid ids: {validRange}). Pick a valid id or scroll.");
                        continue;
                    }
                    if (planner is LayaModel && ActionReview.Required(target.Name))
                        return new AgentLoopResult(false, zhGoal ? $"請手動確認「{target.Name}」。" :
                            $"Please confirm “{target.Name}” manually.", step - 1, trace);
                    string bucket = GroundingSkill.ClickElementBucket(target.Name, captureRect, target.Center);
                    if (target.Checked == true || bucket == lastClickBucket || clickedBuckets.Contains(bucket))
                    {
                        if (!multiStepGoal)
                            return new AgentLoopResult(true, zhGoal ? $"已選擇 {target.Name}。" : $"Selected {target.Name}.", step - 1, trace);
                        duplicateClickGuards++;
                        if (duplicateClickGuards >= 2)
                            return new AgentLoopResult(false, zhGoal
                                ? "頁面上還有必選項目尚未決定，請告訴我你想選哪些選項（例如以舊換新、電信商、AppleCare）？"
                                : "Some required options still need your choice before continuing. Which options would you like?", step - 1, trace, IsQuestion: true);
                        trace.Add($"[SYSTEM] \"{target.Name}\" is already selected or clicked. Do NOT click it again. Move to the next unselected option, scroll, or ask the user.");
                        continue;
                    }
                    string label = string.IsNullOrWhiteSpace(action.Reason) ? target.Name : target.Name;
                    progress($"Clicking {target.Name}…");
                    overlay.ShowTarget(target.Box, label, guideMode: false, animate: true, hideAfterMs: 1200);
                    await overlay.GlideCursorAsync(target.Center, label, guideMode: false, ripple: true, token);
                    await current.ClickPointDirectAsync(target.Center, () => token.ThrowIfCancellationRequested(), token);
                    lastClickBucket = bucket;
                    clickedBuckets.Add(bucket);
                    consecutiveScrolls = 0;
                    hitScrollEdges.Clear();
                    actionKey = bucket;
                    trace.Add($"click(#{elemId}:{target.Name})");
                }
                else if (command.PointX.HasValue && command.PointY.HasValue)
                {
                    string bucket = GroundingSkill.ClickPointBucket(command.PointX.Value, command.PointY.Value);
                    if (bucket == lastClickBucket || clickedBuckets.Contains(bucket))
                    {
                        if (!multiStepGoal)
                            return new AgentLoopResult(true, zhGoal ? "已完成點選。" : "Selection completed.", step - 1, trace);
                        duplicateClickGuards++;
                        if (duplicateClickGuards >= 2)
                            return new AgentLoopResult(false, zhGoal
                                ? "這個位置已經點過了，頁面上可能有尚未選擇的必選項目。請告訴我接下來要選什麼？"
                                : "That target was already clicked and the page did not advance. Which remaining option would you like to choose?", step - 1, trace, IsQuestion: true);
                        trace.Add($"[SYSTEM] Point ({command.PointX},{command.PointY}) was already clicked. Do NOT click it again. Pick a different unselected option, scroll, or ask the user.");
                        continue;
                    }
                    Rect crop = !snapshot.CaptureRect.IsEmpty ? snapshot.CaptureRect : ScreenVerify.VisibleRectFor(current);
                    if (crop.IsEmpty) crop = current.Bounds;
                    var pt = ScreenVerify.Norm1000ToScreenPoint(crop, command.PointX.Value, command.PointY.Value);
                    progress($"Clicking {command.Text}…");
                    overlay.ShowTarget(new Rect(pt.X - 14, pt.Y - 14, 28, 28), command.Text, guideMode: false, animate: true, hideAfterMs: 1200);
                    await overlay.GlideCursorAsync(pt, command.Text, guideMode: false, ripple: true, token);
                    await current.ClickPointDirectAsync(pt, () => token.ThrowIfCancellationRequested(), token);
                    lastClickBucket = bucket;
                    clickedBuckets.Add(bucket);
                    consecutiveScrolls = 0;
                    hitScrollEdges.Clear();
                    actionKey = bucket;
                    trace.Add($"click_point({command.PointX},{command.PointY})");
                }
                else if (command.Kind == Operation.Type)
                {
                    progress("Typing…");
                    await current.TypeDirectAsync(command.Text, () => token.ThrowIfCancellationRequested(), token);
                    lastClickBucket = null;
                    consecutiveScrolls = 0;
                    actionKey = $"type:{command.Text}";
                    trace.Add($"type({command.Text})");
                }
                else if (command.Kind == Operation.Press && command.Shortcut != null)
                {
                    progress($"Pressing {command.Shortcut.Label}…");
                    await current.SendShortcutAsync(command.Shortcut, () => token.ThrowIfCancellationRequested(), token);
                    lastClickBucket = null;
                    consecutiveScrolls = 0;
                    actionKey = $"press:{command.Shortcut.Label}";
                    trace.Add($"press({command.Shortcut.Label})");
                }
                else if (command.Kind == Operation.Scroll)
                {
                    string dir = command.Text == "up" ? "up" : "down";
                    if (hitScrollEdges.Contains(dir) || consecutiveScrolls >= 4)
                    {
                        return new AgentLoopResult(false, zhGoal
                            ? "已經捲動到頁面邊界，仍找不到對應選項。請告訴我你要選哪一項或先捲到該區塊？"
                            : "Reached the page boundary without finding the requested option. Which visible option would you like me to select?", step - 1, trace, IsQuestion: true);
                    }
                    progress(dir == "up" ? "Scrolling up…" : "Scrolling down…");
                    Rect scrollRect = !snapshot.CaptureRect.IsEmpty ? snapshot.CaptureRect : ScreenVerify.VisibleRectFor(current);
                    if (scrollRect.IsEmpty) scrollRect = current.Bounds;
                    var center = new Point(Math.Round(scrollRect.X + scrollRect.Width / 2.0), Math.Round(scrollRect.Y + scrollRect.Height / 2.0));
                    await overlay.GlideCursorAsync(center, $"Scroll {dir}", guideMode: false, ripple: false, token);
                    await current.PointAsync(center, dir, token, () => { token.ThrowIfCancellationRequested(); return Task.CompletedTask; });
                    consecutiveScrolls++;
                    lastClickBucket = null;
                    actionKey = $"scroll:{dir}";
                    trace.Add($"scroll({dir})");
                }
                else
                {
                    actionKey = action.Action;
                }

                // Adaptive settle: wait until the frame visibly changes and stops animating, up to 1.4s.
                var diff = await WaitForSettleAsync(current, before, TimeSpan.FromMilliseconds(1400), token);
                trace[^1] += diff.ScreenChanged ? $" [changed {diff.PixelDiffPercent}%]" : " [no visual change]";

                if (diff.TitleChanged)
                {
                    clickedBuckets.Clear();
                    hitScrollEdges.Clear();
                    lastClickBucket = null;
                }

                if (diff.ScreenChanged)
                {
                    consecutiveNoChange = 0;
                    lastNoChangeAction = null;
                    if (!multiStepGoal && (action.ElementId.HasValue || command.PointX.HasValue))
                        return new AgentLoopResult(true, zhGoal ? "已完成點擊。" : "Done.", step, trace);
                }
                else
                {
                    consecutiveNoChange++;
                    if (command.Kind == Operation.Scroll)
                    {
                        string dir = command.Text == "up" ? "up" : "down";
                        hitScrollEdges.Add(dir);
                        trace.Add($"[SYSTEM] Reached {(dir == "down" ? "bottom" : "top")} edge of page. Do NOT scroll {dir} again.");
                    }
                    else
                    {
                        trace.Add("[SYSTEM] Previous action produced no visual change. Do NOT repeat the exact same click.");
                    }
                    if (actionKey == lastNoChangeAction || consecutiveNoChange >= 3)
                    {
                        if (gameWindow != null)
                            return new AgentLoopResult(false, zhGoal ? "棋盤沒有變化。換哪個方向？" :
                                "The board hasn't changed. Which direction should I try?", step, trace, IsQuestion: true);
                        return new AgentLoopResult(false, zhGoal
                            ? "畫面沒有再變化，可能有未填的必選項目或該按鈕目前無法點擊。要我幫你選哪一個？"
                            : "The page stopped changing—some required options may still be unselected or the target is disabled. How would you like to proceed?", step, trace, IsQuestion: true);
                    }
                    lastNoChangeAction = actionKey;
                }
            }

            return new AgentLoopResult(false, zhGoal
                ? "已暫停以避免重複操作。請告訴我接下來要選哪個項目？"
                : "Paused to avoid looping. What would you like me to select next?", maxSteps, trace, IsQuestion: true);
        }
        finally
        {
            if (!guideMode) overlay.HideAll();
        }
    }

    internal static void ConsumePausedHandoff(List<string> trace, Action<string> progress)
    {
        if (UserTakeover.Paused || UserTakeover.ActivityLog.Count == 0) return;
        string pausedDelta = UserTakeover.ConsumePausedContext(out int observedCount);
        if (string.IsNullOrEmpty(pausedDelta)) return;
        trace.Add(pausedDelta);
        progress(PauseKeyConfig.ResumedStatus(Preferences.Read("AppLanguage", 1), observedCount));
    }

    private static async Task<FrameDiff> WaitForSettleAsync(FrontWindow window, FrameSnapshot? before, TimeSpan maxWait, CancellationToken token)
    {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        FrameSnapshot? previous = before;
        FrameDiff lastDiff = ScreenVerify.Compare(before, before);
        bool sawChange = false;
        while (clock.Elapsed < maxWait)
        {
            await Task.Delay(220, token);
            var snap = ScreenVerify.Capture(window.Refresh() ?? window);
            if (snap == null) continue;
            lastDiff = ScreenVerify.Compare(before, snap);
            var stepDiff = ScreenVerify.Compare(previous, snap);
            if (lastDiff.ScreenChanged) sawChange = true;
            if (sawChange && !stepDiff.ScreenChanged) return lastDiff;
            previous = snap;
        }
        return lastDiff;
    }
}
