namespace BlinkDive;

// A proposal owns the window snapshot and can be consumed once, even on failure.
internal sealed class Review(Command command, FrontWindow window, Target? initial, Target? editor,
                             TimeProvider? time = null)
{
    private readonly long created = (time ?? TimeProvider.System).GetTimestamp();
    private int consumed;
    public Command Command => command;
    public FrontWindow Window => window;
    public Target? Initial => initial;
    public Target? Editor => editor;
    public Rect? TargetBounds => (initial ?? editor)?.Box;
    public int RemainingSeconds =>
        Math.Max(0, (int)Math.Ceiling(12 - (time ?? TimeProvider.System).GetElapsedTime(created).TotalSeconds));
    public bool Expired => RemainingSeconds == 0;
    public bool SpeechRecovered { get; init; }

    public static async Task<Review> PrepareAsync(Command command, FrontWindow window, ModelClient? model, CancellationToken token, bool allowSpeechRecovery = false)
    {
        window.RequireFront();
        if (command.Kind == Operation.Type) return new(command, window, null, await window.FocusedEditorAsync(token));
        if (command.Kind is Operation.Scroll or Operation.Press or Operation.Open) return new(command, window, null, null);
        if (command.PointX.HasValue && command.PointY.HasValue)
        {
            var live = window.Refresh() ?? window;
            var captureRect = ScreenVerify.VisibleRectFor(live);
            if (captureRect.IsEmpty) captureRect = live.Bounds;
            var pt = ScreenVerify.Norm1000ToScreenPoint(captureRect, command.PointX.Value, command.PointY.Value);
            var pointTarget = new Target(command.Text, new Rect(pt.X - 6, pt.Y - 6, 12, 12), "Point");
            return new(command, live, pointTarget, null);
        }
        await UserTakeover.WaitWhilePausedAsync(token);
        using var interval = UserTakeover.PlanningInterval(token);
        var labels = await window.ObserveAsync(command, token);
        if (command.Kind == Operation.Task)
        {
            var local = LocalPlan(command.Text, labels, model?.SingleButton == true);
            if (local != null) return new(local, window, First(local, labels), null);
            if (model == null) throw new InvalidOperationException("Connect a model to plan this task.");
            // Only actionable names go to the model. Never include pixels or edit values.
            var names = labels.Where(Actionable)
                .Select(t => t.Name).Where(n => !n.Any(char.IsControl)).Distinct(StringComparer.Ordinal).Take(150).ToArray();
            var plan = await UserTakeover.PlanAsync(interval, token, ct => model.PlanAsync(command.Text, names, ct));
            if (plan == null)
            {
                await UserTakeover.WaitWhilePausedAsync(token);
                return await PrepareAsync(command, window, model, token);
            }
            command = plan;
            _ = First(command, labels);
            labels = await window.ObserveAsync(command, token);
            _ = First(command, labels);
        }
        token.ThrowIfCancellationRequested();
        window.RequireFront();
        try { return new(command, window, First(command, labels), null); }
        catch (InvalidOperationException error) when (error.Data.Contains("BlinkDive.NoMatch") &&
            command.Kind is Operation.Click or Operation.Find)
        {
            // Retry observation only. Never replay a planner request or an action.
            await Task.Delay(160, token);
            // ObserveAsync waits for resume before checking the foreground window.
            labels = await window.ObserveAsync(command, token);
            token.ThrowIfCancellationRequested();
            window.RequireFront();
            try { return new(command, window, First(command, labels), null); }
            catch (InvalidOperationException retry) when (retry.Data.Contains("BlinkDive.NoMatch") &&
                allowSpeechRecovery && command.Kind == Operation.Click && command.Steps == null &&
                SpeechTargetRecovery.Candidate(command.Text, labels) is { } recovered)
            {
                var corrected = new Command(Operation.Click, recovered.Name);
                return new(corrected, window, recovered, null) { SpeechRecovered = true };
            }
        }
    }

    private static bool Actionable(Target target) =>
        target.Role is "Button" or "Hyperlink" or "TabItem" or "CheckBox" or "RadioButton" or "MenuItem" or "SplitButton";

    internal static Command? LocalPlan(string goal, List<Target> labels, bool singleButton = false)
    {
        Command direct;
        try { direct = Command.Parse(goal); }
        catch (InvalidOperationException)
        {
            // A free-form Task need not conform to the direct command grammar.
            return null;
        }
        if (direct.Steps != null) return null;
        if (direct.Kind == Operation.Click && ExactPlan(direct, labels) is { } exact) return exact;
        var intent = TaskIntent.Parse(goal);
        if (intent == null) return null;
        if (intent.Resolve(labels) is { } target)
            return Command.Sequence([target.Name], null) with { LocalGoal = goal };
        // A workflow can reveal a hidden destination. A one-button plan would have to guess.
        if (singleButton) throw NoMatch();
        return null;
    }

    internal static string LocalizedNoMatchMessage(string? label = null)
    {
        int language = Preferences.Read("AppLanguage", 1);
        bool hasLabel = !string.IsNullOrWhiteSpace(label);
        string english = hasLabel
            ? $"I couldn't find “{label}” in the front window. Copy the exact label shown on screen, then try again."
            : "I couldn't find that control in the front window. Copy the exact label shown on screen, then try again.";
        string traditional = hasLabel
            ? $"在目前的視窗中找不到「{label}」。請複製畫面上顯示的完整文字，再試一次。"
            : "在目前的視窗中找不到這個控制項。請複製畫面上顯示的完整文字，再試一次。";
        string simplified = hasLabel
            ? $"在当前窗口中找不到“{label}”。请复制屏幕上显示的完整文字，再试一次。"
            : "在当前窗口中找不到这个控件。请复制屏幕上显示的完整文字，再试一次。";
        return AppUiLocale.T(language, english, traditional, simplified);
    }

    internal static InvalidOperationException NoMatch(string? label = null)
    {
        var error = new InvalidOperationException(LocalizedNoMatchMessage(label));
        error.Data["BlinkDive.NoMatch"] = true;
        return error;
    }

    private static Command? ExactPlan(Command direct, List<Target> labels)
    {
        var phrase = Target.Key(direct.Text);
        var target = Target.Resolve(direct.Text, labels);
        if (target == null && phrase.EndsWith(" BUTTON", StringComparison.Ordinal))
        {
            // "Focus" and "The" can be part of a button's actual name.
            var name = phrase[..^" BUTTON".Length];
            foreach (var button in labels.Where(t => t.Role == "Button"))
            {
                var key = Target.Key(button.Name);
                if (name != key && name != $"THE {key}") continue;
                if (target != null) throw new InvalidOperationException("Several matches. Specify a unique label.");
                target = button;
            }
            if (target == null || Target.Resolve(target.Name, labels) != target) return null;
        }
        else if (target == null || !Actionable(target)) return null;
        return Command.Sequence([target.Name], null);
    }

    internal static Target First(Command command, List<Target> labels)
    {
        var match = Target.Resolve(command.Text, labels, command.Kind == Operation.Find,
            command.Steps != null || command.Kind == Operation.Follow)
            ?? throw NoMatch(command.Text);
        if (command.LocalGoal != null && LocalPlan(command.LocalGoal, labels)?.Text != match.Name)
            throw new InvalidOperationException("Target changed. Preview again.");
        if (command.Steps != null)
        {
            foreach (string later in command.Steps.Skip(1).Append(command.Evidence).OfType<string>())
                RequireAbsent(later, labels);
        }
        return match;
    }

    private static void RequireAbsent(string name, List<Target> labels)
    {
        if (Target.Resolve(name, labels) != null)
            throw new InvalidOperationException($"“{name}” was already visible. Stopped.");
    }

    private void CheckPreview()
    {
        if (Expired) throw new InvalidOperationException("Preview expired.");
    }

    internal LocalTiming.Round? Timing { get; set; }
    internal bool ListenForCorrection { get; set; }
    internal Func<bool> AllowDispatch { get; set; } = static () => true;

    private void Admit()
    {
        if (!AllowDispatch()) throw new OperationCanceledException();
    }

    internal static void CheckHover(Target expected, Target? observed)
    {
        if (observed == null || !expected.Matches(observed) || !observed.Box.Contains(expected.Center))
            throw new InvalidOperationException("Target changed under the pointer. Preview again.");
    }

    // A pause may move the control. Keep the original name, role, id, and checked state.
    private static Target SameControl(Target expected, Target? observed)
    {
        if (observed == null || !expected.SameControl(observed))
            throw new InvalidOperationException("Target changed. Preview again.");
        return observed;
    }

    public async Task<string> RunAsync(Action<string> progress, CancellationToken token, AgentOverlay? overlay = null)
    {
        if (Interlocked.Exchange(ref consumed, 1) != 0 || Expired || command.Kind == Operation.Find)
            throw new InvalidOperationException("Preview expired.");
        // Voice and a plain Enter are not holding Ctrl. Wait only while it is down.
        for (int attempt = 0; attempt < 8 && Native.GetAsyncKeyState(0x11) < 0; attempt++)
            await Task.Delay(8, token);
        await UserTakeover.WaitWhilePausedAsync(token);
        CheckPreview();
        window.RequireFront();
        Admit();
        if (editor != null)
        {
            await window.TypeAsync(command.Text, editor, CheckPreview, token);
            return "Text sent.";
        }
        if (command.Kind == Operation.Scroll)
        {
            var live = window.Refresh() ?? window;
            var center = new Point(live.Bounds.X + live.Bounds.Width / 2, live.Bounds.Y + live.Bounds.Height / 2);
            if (overlay != null)
                await overlay.GlideCursorAsync(center, command.Summary, false, false, token);
            await live.PointAsync(center, command.Text, token, () =>
            {
                CheckPreview();
                Admit();
                return Task.CompletedTask;
            }, wheelDelta: command.SlowScroll ? 360 : 600, pacedScroll: command.SlowScroll);
            return "Scroll sent.";
        }
        if (command.Kind == Operation.Press && command.Shortcut != null)
        {
            var live = window.Refresh() ?? window;
            await live.SendShortcutAsync(command.Shortcut, () => { CheckPreview(); Admit(); }, token);
            return $"Pressed {command.Shortcut.Label}.";
        }
        if (command.Kind == Operation.Open)
        {
            Admit();
            AppLauncher.OpenUrlDefault(command.Text);
            return $"Opened {command.Text}.";
        }
        if (command.PointX.HasValue && command.PointY.HasValue && initial != null)
        {
            var live = window.Refresh() ?? window;
            if (overlay != null)
                await overlay.GlideCursorAsync(initial.Center, initial.Name, false, true, token);
            await live.ClickPointDirectAsync(initial.Center, () => { CheckPreview(); Admit(); }, token);
            return $"Clicked {command.Text}.";
        }
        var labels = await window.ObserveAsync(command, token);
        var current = First(command, labels);
        if (Expired || initial == null || !initial.Matches(current))
            throw new InvalidOperationException("Target changed. Preview again.");
        if (command.Kind == Operation.Follow) return await FollowAsync(current, progress, token);

        var steps = command.Steps ?? [command.Text];
        for (int i = 0; i < steps.Length; i++)
        {
            string? next = i + 1 < steps.Length ? steps[i + 1] : command.Evidence;
            // All later milestones must be new, not merely the immediate next step.
            var future = steps.Skip(i + 1).Append(command.Evidence).OfType<string>().ToArray();
            foreach (string milestone in future) RequireAbsent(milestone, labels);
            await UserTakeover.WaitWhilePausedAsync(token);
            if (UserTakeover.ConsumeResume() || UserTakeover.Paused)
            {
                labels = await window.ObserveAsync(command, token);
                current = SameControl(current, i == 0 ? First(command, labels) : Target.Resolve(steps[i], labels));
            }
            progress($"Step {i + 1} of {steps.Length}   ·   {current.Name}");
            Admit();
            // Physical pointer motion lets Slow pointer walk to the control and
            // lets a later observation catch a target that moved during a pause.
            if (i == 0) CheckPreview();
            bool clicked = false;
            for (int attempt = 0; attempt < 3 && !clicked; attempt++)
            {
                try
                {
                    // Repeating the control label in the overlay creates a second OCR match.
                    if (overlay != null)
                        await overlay.GlideCursorAsync(current.Center, "BlinkDive", false, true, token);
                    await window.PointAsync(current.Center, null, token, async () =>
                    {
                        var hovered = await window.ObserveAsync(command, token);
                        var live = i == 0 ? First(command, hovered) : Target.Resolve(steps[i], hovered);
                        if (live == null || !current.SameControl(live))
                            throw new InvalidOperationException("Target changed. Preview again.");
                        if (Math.Abs(live.Center.X - current.Center.X) > 3 || Math.Abs(live.Center.Y - current.Center.Y) > 3)
                            throw new InvalidOperationException("Paused. Re-check the target.");
                        // Compare against the pre-hover target. Copying live over current
                        // first would make CheckHover accept a checkbox that changed state.
                        CheckHover(current, live);
                        current = live;
                        foreach (string milestone in future) RequireAbsent(milestone, hovered);
                        if (i == 0) CheckPreview();
                        Admit();
                    });
                    clicked = true;
                }
                catch (InvalidOperationException error) when (error.Message == "Paused. Re-check the target." && attempt < 2)
                {
                    labels = await window.ObserveAsync(command, token);
                    current = SameControl(current, i == 0 ? First(command, labels) : Target.Resolve(steps[i], labels));
                }
            }
            if (!clicked) throw new InvalidOperationException("Target changed. Preview again.");
            if (next == null) return $"Sent {steps.Length} click{(steps.Length == 1 ? "" : "s")}.";
            progress($"Checking for “{next}”…");
            (current, labels) = await WaitForAsync(next, i == steps.Length - 1, future.Skip(1).ToArray(), token);
        }
        LocalTiming.Mark(TimingStage.ResultVerified);
        return $"Verified “{command.Evidence}”.";
    }

    private async Task<(Target, List<Target>)> WaitForAsync(string next, bool final,
        string[] notYetExpected, CancellationToken token)
    {
        var timer = Stopwatch.StartNew();
        var deadline = TimeSpan.FromSeconds(4);
        Target? candidate = null;
        while (timer.Elapsed < deadline)
        {
            if (UserTakeover.Paused)
            {
                await UserTakeover.WaitWhilePausedAsync(token);
                candidate = null;
                timer.Restart();
            }
            var started = timer.Elapsed;
            if (started >= deadline) break;
            using var interval = UserTakeover.PlanningInterval(token);
            using var budget = CancellationTokenSource.CreateLinkedTokenSource(interval.Token);
            budget.CancelAfter(deadline - started);
            try
            {
                var labels = await window.ObserveAsync(command, budget.Token);
                budget.Token.ThrowIfCancellationRequested();
                if (timer.Elapsed >= deadline) break;
                foreach (string milestone in notYetExpected) RequireAbsent(milestone, labels);
                Target? fresh;
                try { fresh = Target.Resolve(next, labels); }
                catch (InvalidOperationException) when (final)
                {
                    final = false;
                    fresh = null;
                }
                if (fresh != null && candidate?.Matches(fresh) == true) return (fresh, labels);
                candidate = fresh;
                var wait = TransitionCadence.WaitAfter(started, timer.Elapsed, deadline);
                if (wait > TimeSpan.Zero) await Task.Delay(wait, budget.Token);
            }
            catch (OperationCanceledException) when (!token.IsCancellationRequested && budget.IsCancellationRequested)
            {
                if (!interval.IsCancellationRequested) break;
                // Never count the user's time against verification or treat
                // observations spanning a pause as two matching samples.
                candidate = null;
                await UserTakeover.WaitWhilePausedAsync(token);
                timer.Restart();
            }
        }
        throw new InvalidOperationException($"Could not verify “{next}”. Check the window.");
    }

    private async Task<string> FollowAsync(Target last, Action<string> progress, CancellationToken token)
    {
        var clock = new Stopwatch();
        var duration = TimeSpan.FromSeconds(command.Seconds);
        async Task ClickAsync(Target target, bool first)
        {
            Admit();
            for (int attempt = 0; attempt < 3; attempt++)
            {
                await UserTakeover.WaitWhilePausedAsync(token);
                var refreshed = await window.ObserveAsync(command, token);
                target = SameControl(target, Target.Resolve(command.Text, refreshed));
                try
                {
                    await window.PointAsync(target.Center, null, token, async () =>
                    {
                        var hovered = await window.ObserveAsync(command, token);
                        var live = Target.Resolve(command.Text, hovered);
                        if (live == null || !target.SameControl(live))
                            throw new InvalidOperationException("Target changed. Preview again.");
                        if (Math.Abs(live.Center.X - target.Center.X) > 3 || Math.Abs(live.Center.Y - target.Center.Y) > 3)
                            throw new InvalidOperationException("Paused. Re-check the target.");
                        CheckHover(target, live);
                        if (first) CheckPreview();
                        else if (clock.Elapsed >= duration) throw new InvalidOperationException("Tracking time elapsed.");
                        Admit();
                    });
                    return;
                }
                catch (InvalidOperationException error) when (error.Message == "Paused. Re-check the target." && attempt < 2)
                {
                }
            }
            throw new InvalidOperationException("Target changed. Preview again.");
        }
        await ClickAsync(last, true);
        clock.Start();
        int count = 1;
        progress("1 click sent");
        Target? pending = null;
        while (clock.Elapsed < duration)
        {
            await UserTakeover.WaitWhilePausedAsync(token);
            await Task.Delay(16, token);
            var labels = await window.ObserveAsync(command, token);
            if (clock.Elapsed >= duration) break;
            var next = Target.Resolve(command.Text, labels);
            if (next == null || Rect.Intersect(last.Box, next.Box) is { Width: > 0, Height: > 0 })
            {
                pending = null;
                continue;
            }
            if (next.Role != initial!.Role || Math.Abs(next.Box.Width - initial.Box.Width) > Math.Max(3, initial.Box.Width * .1) ||
                Math.Abs(next.Box.Height - initial.Box.Height) > Math.Max(3, initial.Box.Height * .1))
                throw new InvalidOperationException("Target changed. Tracking stopped.");
            if (pending?.Matches(next) == true)
            {
                await ClickAsync(next, false);
                last = next;
                pending = null;
                progress($"{++count} clicks sent");
            }
            else pending = next;
        }
        return $"Sent {count} clicks.";
    }
}
