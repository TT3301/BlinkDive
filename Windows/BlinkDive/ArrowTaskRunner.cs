namespace BlinkDive;

// Modules describe a visible state and can propose only one arrow at a time.
// Focus, cancellation, pacing and input ownership always stay with the runner.
internal interface IArrowTask<T> where T : class
{
    string Name { get; }
    T? Observe(Vision.Frame frame);
    string? Completion(T state);
    bool Advanced(T before, string key, T after);
    string? Decide(T state, string? preference, CancellationToken token);
}

internal static class ArrowTaskRunner
{
    internal static async Task<AgentLoopResult> RunAsync<T>(IArrowTask<T> task, FrontWindow window,
        LayaModel planner, string goal, bool guide, Action<string> progress, List<string> trace,
        string? firstArrow, int? stepLimit, CancellationToken token) where T : class
    {
        int moves = 0, retries = 0;
        T? previous = null;
        string lastKey = "";
        bool approved = false;
        string title = window.Title;
        AgentLoopResult Stop(string reason) => new(false, reason, moves, trace);
        bool InGame() => window.SameWindow(FrontWindow.Current()) && window.Title == title;
        if (!guide && FrontWindow.Current() == null)
            await FrontWindow.ActivateWindowAsync(window.Handle, token);
        while (!stepLimit.HasValue || moves < stepLimit.Value)
        {
            token.ThrowIfCancellationRequested();
            await UserTakeover.WaitWhilePausedAsync(token);
            using var interval = UserTakeover.PlanningInterval(token);
            if (UserTakeover.ConsumeResume() || UserTakeover.ActivityLog.Count > 0)
            {
                VisionAgentLoop.ConsumePausedHandoff(trace, progress);
                approved = false;
                previous = null;
                retries = 0;
            }
            if (!InGame()) return Stop("The game window changed. Stopped playing.");
            T? state = task.Observe(Vision.Capture(window, token));
            // A terminal screen can omit the normal post-move spawn.
            if (state != null && task.Completion(state) is { } message)
                return new(true, message, moves, trace);
            if (state == null && task is TileBoard && previous is int[] before &&
                TileBoard.ProjectedWin(before, lastKey))
            {
                // Some game-over overlays obscure the coloured board. Require
                // both a verified projected winning move AND visible win text.
                try
                {
                    var labels = await window.ReadControlsSnapshotAsync(token);
                    if (!labels.Any(t => TileBoard.WinLabel(t.Name)))
                        labels.AddRange(await Vision.WordsAsync(window, new Command(Operation.Find, "You win"), token));
                    if (InGame() && labels.Any(t => TileBoard.WinLabel(t.Name)))
                        return new(true, "You won! Reached 2048.", moves, trace);
                }
                catch (InvalidOperationException) { /* board remains unverified */ }
            }
            if (state == null || (previous != null && !task.Advanced(previous, lastKey, state)))
            {
                if (++retries >= 10) return Stop("Unable to verify the board. Stopped playing.");
                await Task.Delay(55, token);
                continue;
            }
            retries = 0;
            try
            {
                if (!approved && !guide)
                {
                    progress("Laya…");
                    approved = await planner.ChooseContinuousPlayAsync(goal, window.ProcessName,
                        trace.TakeLast(6).ToArray(), interval.Token, task.Name);
                    interval.Token.ThrowIfCancellationRequested();
                    if (!approved) return Stop("Continuous play wasn't confirmed.");
                    continue; // The board may have changed during the network request.
                }

                string? key = await Task.Run(() => task.Decide(state, moves == 0 ? firstArrow : null,
                    interval.Token), interval.Token);
                interval.Token.ThrowIfCancellationRequested();
                if (key == null) return new(true, "Game over. No moves left.", moves, trace);
                if (key is not ("left" or "right" or "up" or "down")) return Stop("Unsupported direction.");
                if (guide) return new(true, $"Try the {key} arrow.", moves, trace);
                if (!InGame()) return Stop("The game window changed. Stopped playing.");
                progress($"Playing {task.Name} · {key} · {moves + 1}");
                await window.SendShortcutAsync(Command.Parse("Press " + key).Shortcut!, () =>
                {
                    interval.Token.ThrowIfCancellationRequested();
                    if (!InGame()) throw new InvalidOperationException("The game window changed.");
                }, interval.Token);
                previous = state;
                lastKey = key;
                moves++;
                await Task.Delay(155, token);
            }
            catch (OperationCanceledException) when (!token.IsCancellationRequested && interval.IsCancellationRequested)
            {
                approved = false;
                previous = null;
            }
        }
        return Stop("Move limit reached.");
    }
}
