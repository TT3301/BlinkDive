using System.Windows.Automation;

namespace BlinkDive;

internal static class TakeoverObserver
{
    private static readonly object Gate = new();
    private static readonly NativeObservationLane Reads = new();
    private static CancellationTokenSource? cts;

    internal static void Start()
    {
        if (Preferences.Read("ObserveScreenWhilePaused", 1) == 0) return;
        lock (Gate)
        {
            if (cts != null) return;
            cts = new CancellationTokenSource();
            var token = cts.Token;
            _ = Task.Run(() => WatchLoopAsync(token), token);
        }
    }

    internal static void Stop()
    {
        CancellationTokenSource? old;
        lock (Gate)
        {
            old = cts;
            cts = null;
        }
        old?.Cancel();
        old?.Dispose();
    }

    private static async Task WatchLoopAsync(CancellationToken token)
    {
        try
        {
            bool baseline = true;
            var windows = new Dictionary<nint, int>();
            while (!token.IsCancellationRequested)
            {
                var win = FrontWindow.Current();
                if (win != null)
                {
                    // Distinguish two windows even when they have the same title.
                    // Never send raw titles, which can contain typed search terms.
                    if (!windows.TryGetValue(win.Handle, out int id))
                        windows[win.Handle] = id = windows.Count + 1;
                    string process = win.ProcessName;
                    string window = $"window {id}";
                    var tokens = await ReadVisibleTokensSafelyAsync(win, token);
                    lock (Gate)
                    {
                        if (cts?.Token != token || !UserTakeover.Paused) return;
                        if (baseline)
                            UserTakeover.ActivityLog.SeedInitialWindow(process, window, tokens);
                        else
                            UserTakeover.ActivityLog.RecordWindowAndScreen(process, window, 0, tokens);
                        baseline = false;
                    }
                }
                await Task.Delay(400, token);
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception err) { StartupLog.Write("takeover_observer", err); }
    }

    // Do not capture pixels, editable content, or document text while paused.
    // Filter by role and password metadata before even asking UIA for a label.
    private static async Task<string[]?> ReadVisibleTokensSafelyAsync(FrontWindow win, CancellationToken token)
    {
        try
        {
            return await Reads.ReadAsync(win.Pid, ct =>
            {
                var root = AutomationElement.FromHandle(win.Handle);
                var roles = new[] { ControlType.Button, ControlType.MenuItem, ControlType.CheckBox, ControlType.RadioButton };
                var filter = new AndCondition(
                    new PropertyCondition(AutomationElement.IsPasswordProperty, false),
                    new PropertyCondition(AutomationElement.IsOffscreenProperty, false),
                    new OrCondition(roles.Select(role => new PropertyCondition(AutomationElement.ControlTypeProperty, role)).ToArray()));
                var labels = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (AutomationElement element in root.FindAll(TreeScope.Descendants, filter))
                {
                    ct.ThrowIfCancellationRequested();
                    string label = element.Current.Name;
                    if (PauseActivityLog.IsSafeLabel(label)) labels.Add(label);
                    if (labels.Count >= 32) break;
                }
                return labels.ToArray();
            }, TimeSpan.FromMilliseconds(450), token);
        }
        catch (Exception) when (!token.IsCancellationRequested) { return null; }
    }
}
