namespace BlinkDive;

/// <summary>
/// Lightweight background observer that watches the user's active window and visual
/// screen changes strictly while AI control is PAUSED, so BlinkDive seamlessly
/// understands what the user did when control resumes — without asking.
/// Never reads password/secure input fields and never uploads anything while paused.
/// </summary>
internal static class TakeoverObserver
{
    private static readonly object Gate = new();
    private static CancellationTokenSource? cts;
    private static FrameSnapshot? lastSnapshot;

    internal static void Start()
    {
        if (Preferences.Read("ObserveScreenWhilePaused", 1) == 0) return;
        lock (Gate)
        {
            if (cts != null) return;
            cts = new CancellationTokenSource();
            var token = cts.Token;
            _ = WatchLoopAsync(token);
        }
    }

    internal static void Stop()
    {
        CancellationTokenSource? old;
        lock (Gate)
        {
            old = cts;
            cts = null;
            lastSnapshot = null;
        }
        try { old?.Cancel(); old?.Dispose(); } catch (Exception) { }
    }

    private static async Task WatchLoopAsync(CancellationToken token)
    {
        try
        {
            // Seed baseline right when the user pauses so only subsequent actions are logged.
            var initialWin = FrontWindow.Current() ?? FrontWindow.TopExternal();
            if (initialWin != null)
            {
                lastSnapshot = ScreenVerify.Capture(initialWin);
                var seedTokens = await ReadVisibleTokensSafelyAsync(initialWin, token);
                UserTakeover.ActivityLog.SeedInitialWindow(initialWin.ProcessName, initialWin.Title, seedTokens);
            }

            while (!token.IsCancellationRequested && UserTakeover.Paused)
            {
                await Task.Delay(1800, token).ConfigureAwait(false);
                if (token.IsCancellationRequested || !UserTakeover.Paused) break;

                var win = FrontWindow.Current();
                if (win == null || Native.IsIconic(win.Handle)) continue;

                var snap = ScreenVerify.Capture(win);
                double diffPct = 0;
                if (snap != null && lastSnapshot != null)
                {
                    var diff = ScreenVerify.Compare(lastSnapshot, snap);
                    diffPct = diff.PixelDiffPercent;
                }

                string[]? tokens = null;
                bool titleChanged = lastSnapshot == null || !string.Equals(lastSnapshot.Title, win.Title, StringComparison.Ordinal);
                if (titleChanged || diffPct >= 6.0)
                {
                    tokens = await ReadVisibleTokensSafelyAsync(win, token);
                }

                UserTakeover.ActivityLog.RecordWindowAndScreen(win.ProcessName, win.Title, diffPct, tokens);
                if (snap != null) lastSnapshot = snap;
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception err)
        {
            StartupLog.Write("takeover_observer", err);
        }
    }

    private static async Task<string[]?> ReadVisibleTokensSafelyAsync(FrontWindow win, CancellationToken token)
    {
        try
        {
            using var quick = CancellationTokenSource.CreateLinkedTokenSource(token);
            quick.CancelAfter(TimeSpan.FromMilliseconds(900));
            var controls = await win.ReadControlsSnapshotAsync(quick.Token).ConfigureAwait(false);
            return controls
                .Where(c => !string.IsNullOrWhiteSpace(c.Name) && !LooksSensitiveLabel(c.Name))
                .Select(c => c.Name)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .Take(32)
                .ToArray();
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static bool LooksSensitiveLabel(string text)
    {
        string lower = text.ToLowerInvariant();
        return lower.Contains("password") || lower.Contains("passcode") || lower.Contains("secret") || lower.Contains("密碼") || lower.Contains("密码");
    }
}
