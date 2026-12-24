using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;

namespace BlinkDive;

internal sealed record WindowSummary(
    long Hwnd,
    uint Pid,
    string Process,
    string Title,
    Rect Bounds,
    bool Minimized,
    bool Active);

internal sealed record FrontWindow(nint Handle, uint Pid, Rect Bounds)
{
    private static readonly NativeObservationLane Reads = new();
    private const int DwmwaCloaked = 14;
    private const int GwlExStyle = -20;
    private const long WsExToolWindow = 0x00000080;
    private const int SwRestore = 9;

    // Replacing a running app host can make Windows report its backup name.
    internal static bool IsBlinkDiveHost(string name) =>
        name.Equals("BlinkDive", StringComparison.OrdinalIgnoreCase) ||
        name.Equals("BlinkDive.Tests", StringComparison.OrdinalIgnoreCase) ||
        name.Equals("BlinkDive.exe.bak", StringComparison.OrdinalIgnoreCase) ||
        name.EndsWith("-BlinkDive.exe.bak", StringComparison.OrdinalIgnoreCase);

    internal static bool IsBlinkDiveProcess(uint pid)
    {
        if (pid == 0 || pid == (uint)Environment.ProcessId) return true;
        try
        {
            using var proc = Process.GetProcessById((int)pid);
            return IsBlinkDiveHost(proc.ProcessName);
        }
        catch (Exception)
        {
            return false;
        }
    }

    internal static string ReadTitle(nint handle)
    {
        if (handle == 0) return "";
        int length = Native.GetWindowTextLengthW(handle);
        if (length <= 0) return "";
        var buffer = new StringBuilder(Math.Min(length + 1, 512));
        int copied = Native.GetWindowTextW(handle, buffer, buffer.Capacity);
        return copied > 0 ? buffer.ToString(0, copied).Trim() : "";
    }

    internal static string ReadProcessName(uint pid)
    {
        try
        {
            using var proc = Process.GetProcessById((int)pid);
            return proc.ProcessName;
        }
        catch (Exception)
        {
            return "";
        }
    }

    internal static bool IsCloaked(nint handle)
    {
        try
        {
            int cloaked = 0;
            return Native.DwmGetWindowAttribute(handle, DwmwaCloaked, out cloaked, sizeof(int)) == 0 && cloaked != 0;
        }
        catch (Exception)
        {
            return false;
        }
    }

    public string Title => ReadTitle(Handle);
    public string ProcessName => ReadProcessName(Pid);

    private static bool IsTrayWindow(nint handle)
    {
        var name = new StringBuilder(80);
        Native.GetClassNameW(handle, name, name.Capacity);
        return name.ToString() is "Shell_TrayWnd" or "Shell_SecondaryTrayWnd"
            or "NotifyIconOverflowWindow" or "TopLevelWindowForOverflowXamlIsland";
    }

    public bool SameWindow(FrontWindow? other) =>
        other != null && Handle != 0 && Handle == other.Handle && Pid == other.Pid;

    public FrontWindow? Refresh() => Read(Handle);

    public static FrontWindow? Read(nint handle)
    {
        if (handle == 0 || !Native.IsWindow(handle) || !Native.IsWindowVisible(handle) || Native.IsIconic(handle) ||
            IsCloaked(handle) || !Native.GetWindowRect(handle, out var r) || r.Right <= r.Left || r.Bottom <= r.Top)
            return null;
        Native.GetWindowThreadProcessId(handle, out uint pid);
        if (pid == 0 || handle == Native.GetShellWindow() || IsTrayWindow(handle) || IsBlinkDiveProcess(pid)) return null;
        return new(handle, pid, new Rect(r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top));
    }

    public static FrontWindow? ReadAllowMinimized(nint handle)
    {
        if (handle == 0 || !Native.IsWindow(handle) || !Native.IsWindowVisible(handle) || IsCloaked(handle))
            return null;
        Native.GetWindowThreadProcessId(handle, out uint pid);
        if (pid == 0 || handle == Native.GetShellWindow() || IsBlinkDiveProcess(pid)) return null;
        Native.GetWindowRect(handle, out var r);
        var bounds = r.Right > r.Left && r.Bottom > r.Top
            ? new Rect(r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top)
            : Rect.Empty;
        return new(handle, pid, bounds);
    }

    public static List<WindowSummary> ListWindows(string? filter = null)
    {
        var results = new List<WindowSummary>();
        nint foreground = Native.GetForegroundWindow();
        nint shell = Native.GetShellWindow();
        Native.EnumWindows((hwnd, _) =>
        {
            if (hwnd == 0 || hwnd == shell || !Native.IsWindowVisible(hwnd) || IsCloaked(hwnd)) return true;
            long exStyle = Native.GetWindowLongPtrW(hwnd, GwlExStyle).ToInt64();
            if ((exStyle & WsExToolWindow) != 0 || IsTrayWindow(hwnd)) return true;
            Native.GetWindowThreadProcessId(hwnd, out uint pid);
            string process = ReadProcessName(pid);
            if (IsBlinkDiveHost(process)) return true;
            string title = ReadTitle(hwnd);
            if (title.Length == 0) return true;
            bool minimized = Native.IsIconic(hwnd);
            if (!minimized && (!Native.GetWindowRect(hwnd, out var r) || r.Right - r.Left < 40 || r.Bottom - r.Top < 40))
                return true;
            if (!string.IsNullOrWhiteSpace(filter) &&
                !title.Contains(filter, StringComparison.OrdinalIgnoreCase) &&
                !process.Contains(filter, StringComparison.OrdinalIgnoreCase))
                return true;
            Native.GetWindowRect(hwnd, out var rect);
            var bounds = rect.Right > rect.Left && rect.Bottom > rect.Top
                ? new Rect(rect.Left, rect.Top, rect.Right - rect.Left, rect.Bottom - rect.Top)
                : Rect.Empty;
            results.Add(new WindowSummary(hwnd.ToInt64(), pid, process, title, bounds, minimized, hwnd == foreground));
            return true;
        }, 0);
        return results;
    }

    public static WindowSummary? FindWindow(long? hwnd, string? match, long? preferredHwnd = null)
    {
        var windows = ListWindows();
        if (hwnd is > 0)
            return windows.FirstOrDefault(w => w.Hwnd == hwnd.Value);
        if (string.IsNullOrWhiteSpace(match)) return null;
        return MatchWindow(windows, match, preferredHwnd);
    }

    internal static WindowSummary? MatchWindow(IEnumerable<WindowSummary> windows, string match, long? preferredHwnd = null)
    {
        string needle = match.Trim();
        if (AppLauncher.TryBrowserRequest(needle, out var browser))
        {
            // A page or document named "Browser" must not intercept an app request.
            return windows.Where(w => browser == null ? AppLauncher.IsBrowser(w.Process)
                    : w.Process.Equals(browser, StringComparison.OrdinalIgnoreCase))
                .OrderByDescending(w => w.Hwnd == preferredHwnd)
                .ThenByDescending(w => w.Active)
                .ThenBy(w => w.Minimized)
                .FirstOrDefault();
        }
        return windows.FirstOrDefault(w => w.Title.Equals(needle, StringComparison.OrdinalIgnoreCase))
            ?? windows.FirstOrDefault(w => w.Process.Equals(needle, StringComparison.OrdinalIgnoreCase))
            ?? windows.FirstOrDefault(w => w.Title.Contains(needle, StringComparison.OrdinalIgnoreCase) ||
                                           w.Process.Contains(needle, StringComparison.OrdinalIgnoreCase));
    }

    public static async Task<FrontWindow> ActivateWindowAsync(nint handle, CancellationToken token)
    {
        await UserTakeover.WaitWhilePausedAsync(token);
        if (handle == 0 || !Native.IsWindow(handle))
            throw new InvalidOperationException("Target window no longer exists.");
        Native.GetWindowThreadProcessId(handle, out uint pid);
        if (IsBlinkDiveProcess(pid))
            throw new InvalidOperationException("BlinkDive cannot target its own window.");
        if (Native.IsIconic(handle))
        {
            Native.ShowWindow(handle, SwRestore);
            await Task.Delay(80, token);
        }
        await UserTakeover.WaitWhilePausedAsync(token);
        TryForceForeground(handle);
        for (int attempt = 0; attempt < 15; attempt++)
        {
            token.ThrowIfCancellationRequested();
            if (Native.GetForegroundWindow() == handle && Read(handle) is { } ready)
                return ready;
            await UserTakeover.WaitWhilePausedAsync(token);
            if (attempt is 3 or 7 or 11) TryForceForeground(handle);
            await Task.Delay(25, token);
        }
        var current = Read(handle);
        if (current != null && Native.GetForegroundWindow() == handle) return current;
        throw new InvalidOperationException($"Could not bring window “{ReadTitle(handle)}” to the foreground.");
    }

    private static void TryForceForeground(nint target)
    {
        if (UserTakeover.Paused) return;
        nint front = Native.GetForegroundWindow();
        uint currentThread = Native.GetCurrentThreadId();
        uint frontThread = front != 0 ? Native.GetWindowThreadProcessId(front, out _) : 0;
        uint targetThread = Native.GetWindowThreadProcessId(target, out _);
        bool attachedFront = false;
        bool attachedTarget = false;
        try
        {
            if (frontThread != 0 && frontThread != currentThread)
                attachedFront = Native.AttachThreadInput(currentThread, frontThread, true);
            if (targetThread != 0 && targetThread != currentThread && targetThread != frontThread)
                attachedTarget = Native.AttachThreadInput(currentThread, targetThread, true);
            Native.BringWindowToTop(target);
            Native.SetForegroundWindow(target);
        }
        finally
        {
            if (attachedTarget) Native.AttachThreadInput(currentThread, targetThread, false);
            if (attachedFront) Native.AttachThreadInput(currentThread, frontThread, false);
        }
    }

    public static FrontWindow? Current() => Read(Native.GetForegroundWindow());

    /// Returns the topmost visible external application window, even when BlinkDive's own Bar
    /// or the Windows taskbar/tray currently holds foreground focus.
    public static FrontWindow? TopExternal()
    {
        var current = Current();
        if (current != null && current.Title.Length > 0) return current;
        foreach (var summary in ListWindows())
        {
            if (summary.Minimized) continue;
            if (Read((nint)summary.Hwnd) is { } live) return live;
        }
        return current;
    }

    public bool CurrentOrPanel(nint panel)
    {
        nint front = Native.GetForegroundWindow();
        var live = Read(Handle);
        if (live == null) return false;
        return SameWindow(Read(front)) || front == panel;
    }

    public void RequireFront()
    {
        if (SameWindow(Current())) return;
        // If BlinkDive's own floating Bar or transient overlay momentarily has focus,
        // politely restore the target window instead of failing with "Window changed."
        nint front = Native.GetForegroundWindow();
        uint frontPid = 0;
        if (front != 0) Native.GetWindowThreadProcessId(front, out frontPid);
        if ((front == 0 || IsBlinkDiveProcess(frontPid)) && Read(Handle) != null)
        {
            TryForceForeground(Handle);
            if (SameWindow(Current())) return;
        }
        if (Read(Handle) == null)
            throw new InvalidOperationException("Target window is no longer visible.");
        // A different external foreground window indicates user takeover or
        // a stale observation. Explicit activation is a separate operation.
        throw new InvalidOperationException("The foreground window changed. Try again.");
    }

    public bool Visible(Point center)
    {
        var point = new Native.Pixel((int)Math.Round(center.X), (int)Math.Round(center.Y));
        return Bounds.Contains(center) && DisplayLayout.Contains(center) &&
            Native.GetAncestor(Native.WindowFromPoint(point), 2) == Handle;
    }

    private static string? ElementKeyAt(Point center)
    {
        try
        {
            var element = AutomationElement.FromPoint(new System.Windows.Point(center.X, center.Y));
            return element == null ? null : string.Join(".", element.GetRuntimeId());
        }
        catch (ElementNotAvailableException)
        {
            return null;
        }
    }

    public bool VisibleOrUncover(Point center)
    {
        if (Visible(center)) return true;
        var point = new Native.Pixel((int)Math.Round(center.X), (int)Math.Round(center.Y));
        DesktopHud.Active?.Uncover(point);
        return Visible(center);
    }

    public async Task<List<Target>> ObserveAsync(Command command, CancellationToken token)
    {
        await UserTakeover.WaitWhilePausedAsync(token);
        RequireFront();
        if (command.Kind == Operation.Follow && Vision.IsSquare(command.Text))
            return await Vision.SquaresAsync(this, command.Text, token);
        LocalTiming.Mark(TimingStage.UiaStart);
        observeName = command.Text;
        List<Target> controls;
        try { controls = await Reads.ReadAsync(Pid, Controls, TimeSpan.FromSeconds(4), token); }
        finally { observeName = null; }
        LocalTiming.Mark(TimingStage.UiaEnd);
        await UserTakeover.WaitWhilePausedAsync(token);
        RequireFront();
        if (command.Kind == Operation.Follow) return controls.Where(t => t.Role != "Text").ToList();
        if (command.Kind == Operation.Task || command.Steps != null ||
            Target.Resolve(command.Text, controls, command.Kind == Operation.Find, false) == null)
        {
            LocalTiming.Mark(TimingStage.OcrStart);
            AddWords(command, controls, await Vision.WordsAsync(this, command, token));
            LocalTiming.Mark(TimingStage.OcrEnd);
        }
        await UserTakeover.WaitWhilePausedAsync(token);
        RequireFront();
        return controls;
    }

    internal static void AddWords(Command command, List<Target> controls, IEnumerable<Target> words)
    {
        var hint = FindHint.For(command);
        foreach (var word in words)
        {
            // A row or static caption cannot satisfy a role-specific Find.
            var blockers = hint?.Accepts(word) == true
                ? controls.Where(t => t.Role is not ("Text" or "ListItem" or "TreeItem"))
                : controls;
            if (!blockers.Any(t => t.Box.Contains(word.Center) ||
                (Target.Key(t.Name) == Target.Key(word.Name) && word.Box.Contains(t.Center))))
                controls.Add(word);
        }
    }

    public async Task<List<Target>> SpeechLabelsAsync(CancellationToken token)
    {
        try
        {
            var labels = await Reads.ReadAsync(Pid, Controls, TimeSpan.FromMilliseconds(100), token);
            token.ThrowIfCancellationRequested();
            return labels;
        }
        catch (Exception) when (!token.IsCancellationRequested)
        {
            // Dictation doesn't wait for a slow native provider's hints.
            return [];
        }
    }

    // Element proxies captured by the most recent read. They are never reused
    // across reads for targeting decisions: semantic dispatch re-verifies the
    // live element before invoking and falls back to physical input otherwise.
    private List<(AutomationElement Element, Target Target)>? elements;
    private string? observeName;

    private List<Target> Controls(CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (!SameWindow(Read(Handle))) throw new InvalidOperationException("Target window is no longer visible.");
        var pairs = new List<(AutomationElement, Target)>();
        var root = AutomationElement.FromHandle(Handle);
        var cache = new CacheRequest();
        foreach (var property in new[] { AutomationElement.NameProperty, AutomationElement.BoundingRectangleProperty,
            AutomationElement.IsEnabledProperty, AutomationElement.IsOffscreenProperty, AutomationElement.IsPasswordProperty,
            AutomationElement.ControlTypeProperty, AutomationElement.AutomationIdProperty,
            TogglePattern.ToggleStateProperty, SelectionItemPattern.IsSelectedProperty })
            cache.Add(property);
        var types = new[] { ControlType.Button, ControlType.Hyperlink, ControlType.TabItem, ControlType.CheckBox,
            ControlType.RadioButton, ControlType.Edit, ControlType.MenuItem, ControlType.ListItem, ControlType.Text,
            ControlType.ComboBox, ControlType.TreeItem, ControlType.SplitButton, ControlType.Image };
        var condition = new OrCondition(types.Select(t => new PropertyCondition(AutomationElement.ControlTypeProperty, t)).ToArray());
        AutomationElementCollection all;
        using (cache.Activate()) all = root.FindAll(TreeScope.Descendants, condition);
        token.ThrowIfCancellationRequested();
        var targets = new List<Target>();
        var rows = new Dictionary<AutomationElement, Target>();
        foreach (AutomationElement item in all)
        {
            token.ThrowIfCancellationRequested();
            var info = item.Cached;
            if (info.IsOffscreen || info.IsPassword || !info.IsEnabled || string.IsNullOrWhiteSpace(info.Name))
                continue;
            string role = info.ControlType.ProgrammaticName.Split('.').Last();
            if (info.Name.Length > (role == "Text" ? 4096 : 240)) continue;
            string cleanName = System.Text.RegularExpressions.Regex.Replace(info.Name.Trim(), @"\s+", " ");
            if (role != "Text" && cleanName.Length > 110) cleanName = cleanName[..110] + "…";
            if (role == "Image" && cleanName.Length < 2) continue;
            var box = Rect.Intersect(info.BoundingRectangle, Bounds);
            if (box.Width < 2 || box.Height < 2) continue;
            bool? check = item.GetCachedPropertyValue(TogglePattern.ToggleStateProperty, true) switch
            {
                ToggleState.On => true, ToggleState.Off => false, _ => null
            };
            if (check == null && item.GetCachedPropertyValue(SelectionItemPattern.IsSelectedProperty, true) is bool selected)
                check = selected;
            var target = new Target(cleanName, box, role, check, info.AutomationId);
            bool wanted = observeName != null &&
                (Target.Key(cleanName) == Target.Key(observeName) ||
                 cleanName.Contains(observeName, StringComparison.OrdinalIgnoreCase));
            if (!(wanted ? VisibleOrUncover(target.Center) : Visible(target.Center))) continue;
            if (target.Role == "Text" && targets.Any(t => t.Box.Contains(target.Center) && Target.Key(t.Name) == Target.Key(target.Name)))
                continue;
            // UIA enumerates parents before children. Only exempt a row from
            // overlap checks when the actual UIA ancestry confirms containment.
            if (target.Role != "Text" && rows.Values.Any(row => row.Box.Contains(target.Center)))
            {
                var parent = TreeWalker.RawViewWalker.GetParent(item);
                while (parent != null && !parent.Equals(root))
                {
                    token.ThrowIfCancellationRequested();
                    if (rows.TryGetValue(parent, out var row))
                    {
                        target = target with { ParentRow = row };
                        break;
                    }
                    parent = TreeWalker.RawViewWalker.GetParent(parent);
                }
            }
            if (target.Role is "ListItem" or "TreeItem") rows[item] = target;
            targets.Add(target);
            pairs.Add((item, target));
            if (targets.Count >= 700) break;
        }
        elements = pairs;
        return targets;
    }

    /// Dispatch a click through the control's own UI Automation pattern when it
    /// exposes one. This skips the physical pointer entirely: no hover side
    /// effects, no pointer race and no motion latency. The target still has to
    /// pass the same identity, state, front-window and occlusion checks as a
    /// physical click, and anything unusual falls back to the pointer path.
    public async Task<bool> TryInvokeAsync(Target target, Action admit, CancellationToken token)
    {
        if (target.Role is not ("Button" or "Hyperlink" or "MenuItem" or "SplitButton" or "CheckBox")) return false;
        var captured = elements;
        if (captured == null) return false;
        var pair = captured.FirstOrDefault(p => ReferenceEquals(p.Target, target) || p.Target.Matches(target));
        if (pair.Element == null) return false;
        try
        {
            return await Reads.ReadAsync(Pid, ct =>
            {
                ct.ThrowIfCancellationRequested();
                RequireFront();
                var current = pair.Element.Current;
                if (current.IsOffscreen || !current.IsEnabled || current.Name.Trim() != target.Name) return false;
                var box = Rect.Intersect(current.BoundingRectangle, Bounds);
                if (box.Width < 2 || box.Height < 2 ||
                    Math.Abs(box.Left - target.Box.Left) > 3 || Math.Abs(box.Top - target.Box.Top) > 3 ||
                    Math.Abs(box.Right - target.Box.Right) > 3 || Math.Abs(box.Bottom - target.Box.Bottom) > 3)
                    return false;
                var center = new Point(box.X + box.Width / 2, box.Y + box.Height / 2);
                if (!VisibleOrUncover(center)) return false;
                if (target.Role == "CheckBox")
                {
                    if (!pair.Element.TryGetCurrentPattern(TogglePattern.Pattern, out var toggle)) return false;
                    bool? state = ((TogglePattern)toggle).Current.ToggleState switch
                    {
                        ToggleState.On => true, ToggleState.Off => false, _ => null
                    };
                    if (state != target.Checked)
                        throw new InvalidOperationException("The checkbox state changed. Preview again.");
                    ct.ThrowIfCancellationRequested();
                    admit();
                    ((TogglePattern)toggle).Toggle();
                }
                else
                {
                    if (!pair.Element.TryGetCurrentPattern(InvokePattern.Pattern, out var invoke)) return false;
                    ct.ThrowIfCancellationRequested();
                    admit();
                    ((InvokePattern)invoke).Invoke();
                }
                LocalTiming.Mark(TimingStage.InputSent);
                return true;
            }, TimeSpan.FromSeconds(2), token);
        }
        catch (Exception error) when (error is ElementNotAvailableException or COMException)
        {
            // A vanished or misbehaving control leaves the physical path to
            // re-read the window and report precisely what changed. State
            // changes, window changes, lane timeouts and cancellation must
            // stop the run rather than fall back to a stale physical click.
            return false;
        }
    }

    public Task<Target> FocusedEditorAsync(CancellationToken token) =>
        Reads.ReadAsync(Pid, FocusedEditor, TimeSpan.FromSeconds(2), token);

    private Target FocusedEditor(CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        RequireFront();
        var element = AutomationElement.FocusedElement;
        if (element == null || element.Current.IsPassword ||
            !element.Current.IsEnabled || element.Current.IsOffscreen || element.Current.ProcessId != Pid ||
            (element.Current.ControlType != ControlType.Edit && element.Current.ControlType != ControlType.Document))
            throw new InvalidOperationException("Focus an editable, non-password field first.");
        bool writable = false;
        if (element.TryGetCurrentPattern(ValuePattern.Pattern, out var value))
            writable = !((ValuePattern)value).Current.IsReadOnly;
        else if (element.TryGetCurrentPattern(TextPattern.Pattern, out var text))
            writable = ((TextPattern)text).DocumentRange.GetAttributeValue(TextPattern.IsReadOnlyAttribute) is false;
        if (!writable)
            throw new InvalidOperationException("The focused editor is not verified writable.");
        var box = element.Current.BoundingRectangle;
        if (box.IsEmpty || !Visible(new Point(box.X + box.Width / 2, box.Y + box.Height / 2)))
            throw new InvalidOperationException("The field is covered.");
        string id = string.Join(".", element.GetRuntimeId());
        token.ThrowIfCancellationRequested();
        RequireFront();
        return new Target("", box, "Edit", Id: id);
    }

    // Chrome/Edge/Firefox address editor must belong to the outer browser
    // chrome. A web document can spoof its name but not its ancestry.
    private bool IsBrowserAddressEditor(AutomationElement edit, bool focused)
    {
        var info = edit.Current;
        var box = info.BoundingRectangle;
        if (info.ControlType != ControlType.Edit || info.IsPassword || !info.IsEnabled ||
            info.IsOffscreen || info.ProcessId != Pid || box.IsEmpty ||
            box.Top < Bounds.Top || box.Top > Bounds.Top + 130 ||
            focused && !info.HasKeyboardFocus ||
            !System.Text.RegularExpressions.Regex.IsMatch(info.Name,
                @"(?i)^(?:address(?: and search)? bar|search or enter (?:web )?address|search or enter (?:a )?url|网址和搜索栏|地址栏|地址列|地址與搜尋列|搜索或输入网址|搜尋或輸入網址)$")) return false;
        bool reachedWindow = false;
        var walker = TreeWalker.RawViewWalker;
        for (AutomationElement? node = edit; node != null; node = walker.GetParent(node))
        {
            if (node.Current.ControlType == ControlType.Document) return false;
            if (node.Current.NativeWindowHandle == Handle.ToInt64()) { reachedWindow = true; break; }
        }
        return reachedWindow && edit.TryGetCurrentPattern(ValuePattern.Pattern, out var pattern) &&
            !((ValuePattern)pattern).Current.IsReadOnly;
    }

    internal Task<string?> ReadBrowserAddressAsync(bool requireFocused, CancellationToken token, bool requireFront = true) =>
        Reads.ReadAsync(Pid, ct =>
        {
            ct.ThrowIfCancellationRequested();
            if (requireFront) RequireFront();
            else if (Refresh() is not { } live || !SameWindow(live)) return null;
            if (!AppLauncher.IsBrowser(ProcessName)) return null;
            var root = AutomationElement.FromHandle(Handle);
            var edits = requireFocused
                ? new[] { AutomationElement.FocusedElement }
                : root.FindAll(TreeScope.Descendants,
                    new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit)).Cast<AutomationElement>();
            var candidates = new List<string>();
            foreach (AutomationElement edit in edits)
            {
                ct.ThrowIfCancellationRequested();
                try
                {
                    if (edit != null && IsBrowserAddressEditor(edit,requireFocused) &&
                        edit.TryGetCurrentPattern(ValuePattern.Pattern, out var value))
                        candidates.Add(((ValuePattern)value).Current.Value);
                }
                catch (ElementNotAvailableException) { }
            }
            if (requireFront) RequireFront();
            else if (Refresh() is not { } refreshed || !SameWindow(refreshed)) return null;
            return candidates.Count == 1 ? candidates[0] : null;
        }, TimeSpan.FromSeconds(3), token);

    // Keyboard-only: a verified address field can be focused even if
    // BlinkDive's own status bar overlaps its midpoint. Never click through
    // overlays or relax the generic editor's visibility check.
    internal async Task TypeBrowserAddressAsync(string text, CancellationToken token)
    {
        foreach (char c in text)
        {
            do
            {
                await UserTakeover.WaitWhilePausedAsync(token);
                if (await ReadBrowserAddressAsync(true, token) == null)
                    throw new InvalidOperationException("The browser address field changed. Navigation stopped.");
            } while (UserTakeover.Paused);
            token.ThrowIfCancellationRequested();
            RequireReady();
            UserTakeover.ThrowIfStopRequested();
            Native.Send(Native.Input.Unicode(c, false), Native.Input.Unicode(c, true));
            await Task.Delay(4, token);
        }
    }

    public Task<List<Target>> ReadControlsSnapshotAsync(CancellationToken token) =>
        Reads.ReadAsync(Pid, Controls, TimeSpan.FromSeconds(4), token);

    public async Task<bool> FocusedIsPasswordAsync(CancellationToken token)
    {
        try
        {
            return await Reads.ReadAsync(Pid, ct =>
            {
                ct.ThrowIfCancellationRequested();
                var element = AutomationElement.FocusedElement;
                return element != null && element.Current.IsPassword;
            }, TimeSpan.FromSeconds(1), token);
        }
        catch (Exception) when (!token.IsCancellationRequested)
        {
            return false;
        }
    }

    private async Task CheckKeyboardTargetAsync(CancellationToken token)
    {
        do
        {
            await UserTakeover.WaitWhilePausedAsync(token);
            if (await FocusedIsPasswordAsync(token))
                throw new InvalidOperationException("Typing into password fields is blocked.");
            token.ThrowIfCancellationRequested();
        } while (UserTakeover.Paused);
        RequireReady();
    }

    public async Task SendShortcutAsync(KeyShortcut shortcut, Action admit, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        await UserTakeover.WaitWhilePausedAsync(token);
        RequireReady();
        await CheckKeyboardTargetAsync(token);
        admit();
        var downModifiers = new List<ushort>();
        try
        {
            foreach (ushort mod in shortcut.Modifiers)
            {
                Native.Send(Native.Input.VirtualKey(mod, up: false));
                downModifiers.Add(mod);
            }
            Native.Send(Native.Input.VirtualKey(shortcut.VirtualKey, up: false, shortcut.Extended));
            try { await Task.Delay(12, token); }
            finally { Native.Send(Native.Input.VirtualKey(shortcut.VirtualKey, up: true, shortcut.Extended)); }
            LocalTiming.Mark(TimingStage.InputSent);
        }
        finally
        {
            for (int i = downModifiers.Count - 1; i >= 0; i--)
            {
                try { Native.Send(Native.Input.VirtualKey(downModifiers[i], up: true)); }
                catch (InvalidOperationException) { /* Best-effort modifier release. */ }
            }
        }
    }

    public async Task ClickPointDirectAsync(Point point, Action admit, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        await UserTakeover.WaitWhilePausedAsync(token);
        RequireReady();
        int px = (int)Math.Round(point.X);
        int py = (int)Math.Round(point.Y);
        if (!VisibleOrUncover(point) || !await PlacePointerAsync(px, py, token))
            throw new InvalidOperationException("The target point is covered or outside the window.");
        string? targetKey = ElementKeyAt(point);
        LocalTiming.Mark(TimingStage.PointerPlaced);
        await Task.Delay(16, token);
        await UserTakeover.WaitWhilePausedAsync(token);
        RequireReady();
        if (!VisibleOrUncover(point) || !Native.GetCursorPos(out var cursor) ||
            Math.Abs(cursor.X - px) > 2 || Math.Abs(cursor.Y - py) > 2)
        {
            await UserTakeover.WaitWhilePausedAsync(token);
            token.ThrowIfCancellationRequested();
            RequireReady();
            if (!VisibleOrUncover(point) || !await PlacePointerAsync(px, py, token))
                throw new InvalidOperationException("The target point is covered or outside the window.");
            if (!Native.GetCursorPos(out cursor) || Math.Abs(cursor.X - px) > 2 || Math.Abs(cursor.Y - py) > 2)
                throw new InvalidOperationException("Pointer moved. Stopped.");
            if (targetKey == null || ElementKeyAt(point) != targetKey)
                throw new InvalidOperationException("Target changed. Preview again.");
        }
        // Revalidate even when the pointer did not move: hover can replace
        // a target in place while retaining the same coordinates.
        if (targetKey == null || ElementKeyAt(point) != targetKey)
            throw new InvalidOperationException("Target changed. Preview again.");
        admit();
        UserTakeover.AgentClicking = true;
        try
        {
            Native.Send(Native.Input.Mouse(2));
            LocalTiming.Mark(TimingStage.InputSent);
            await Task.Delay(10, token);
        }
        finally
        {
            try { Native.Send(Native.Input.Mouse(4)); }
            finally { UserTakeover.AgentClicking = false; }
        }
    }

    private Task<string?> ReadFocusedEditorValueAsync(Target editor, CancellationToken token) =>
        Reads.ReadAsync(Pid, ct =>
        {
            if (FocusedEditor(ct) != editor) return null;
            var element = AutomationElement.FocusedElement;
            if (element == null || element.Current.IsPassword) return null;
            string? result = null;
            if (element.TryGetCurrentPattern(ValuePattern.Pattern, out var value))
                result = ((ValuePattern)value).Current.Value;
            else if (element.TryGetCurrentPattern(TextPattern.Pattern, out var text))
                result = ((TextPattern)text).DocumentRange.GetText(4097);
            ct.ThrowIfCancellationRequested();
            if (FocusedEditor(ct) != editor || result == null || result.Length > 4096) return null;
            return result;
        }, TimeSpan.FromSeconds(2), token);

    public async Task TypeAsync(string text, Target editor, Action checkPreview, CancellationToken token)
    {
        var before = await ReadFocusedEditorValueAsync(editor, token);
        bool started = false;
        foreach (char c in text)
        {
            token.ThrowIfCancellationRequested();
            do
            {
                await UserTakeover.WaitWhilePausedAsync(token);
                if (editor != await FocusedEditorAsync(token)) throw new InvalidOperationException("The input field changed.");
            } while (UserTakeover.Paused);
            token.ThrowIfCancellationRequested();
            RequireReady();
            if (!started) checkPreview();
            started = true;
            UserTakeover.ThrowIfStopRequested();
            Native.Send(Native.Input.Unicode(c, false), Native.Input.Unicode(c, true));
            await Task.Delay(8, token);
        }
        // Read back the very same visible non-password editor. Do not
        // retransmit the text when acknowledgement is delayed or unavailable.
        for (int attempt=0;attempt<3;attempt++)
        {
            token.ThrowIfCancellationRequested();
            if (attempt>0) await Task.Delay(120,token);
            if (UserTakeover.Paused) throw new OperationCanceledException("Typing interrupted.");
            var after=await ReadFocusedEditorValueAsync(editor,token);
            if (DesktopExecutionGuard.VerifiedTextInsertion(before,after,text)) return;
        }
        throw new InvalidOperationException("Text was dispatched once, but the field value could not be verified. Check the field before repeating.");
    }

    public async Task TypeDirectAsync(string text, Action admit, CancellationToken token)
    {
        var editor = await FocusedEditorAsync(token);
        await TypeAsync(text, editor, admit, token);
    }

    internal static int ResolveActionSpeed()
    {
        int speed = Preferences.Read("ActionSpeed", -1);
        if (speed is >= 0 and <= 2) return speed;
        return Preferences.Read("SlowPointer", 0) == 1 ? 1 : 0;
    }

    static async Task<bool> PlacePointerAsync(int px, int py, CancellationToken token)
    {
        int speed = ResolveActionSpeed();
        if (speed == 2)
        {
            // Fast: jump directly to target
            return Native.MovePointer(px, py);
        }
        int maxSteps = speed == 1 ? 28 : 10;
        double lerp = speed == 1 ? 0.25 : 0.45;
        int delayMs = speed == 1 ? 15 : 8;
        for (int step = 0; step < maxSteps; step++)
        {
            token.ThrowIfCancellationRequested();
            await UserTakeover.WaitWhilePausedAsync(token);
            if (!Native.GetCursorPos(out var now)) return Native.MovePointer(px, py);
            if (Math.Abs(now.X - px) <= 1 && Math.Abs(now.Y - py) <= 1)
            {
                return true;
            }
            int x = now.X + (int)Math.Round((px - now.X) * lerp);
            int y = now.Y + (int)Math.Round((py - now.Y) * lerp);
            if (x == now.X) x = px;
            if (y == now.Y) y = py;
            if (!Native.MovePointer(x, y)) return false;
            await Task.Delay(delayMs, token);
        }
        await UserTakeover.WaitWhilePausedAsync(token);
        return Native.MovePointer(px, py);
    }

    internal void RequireReady()
    {
        UserTakeover.ThrowIfStopRequested();
        RequireFront();
        if (new[] { 0x10, 0x11, 0x12, 0x5B, 0x5C }.Any(key => Native.GetAsyncKeyState(key) < 0))
            throw new InvalidOperationException("Release the mouse and modifier keys, then try again.");
    }

    public async Task PointAsync(Point point, string? scroll, CancellationToken token,
                                 Func<Task> validateAfterHover, int wheelDelta = 600, bool pacedScroll = false)
    {
        token.ThrowIfCancellationRequested();
        await UserTakeover.WaitWhilePausedAsync(token);
        RequireReady();
        int px = (int)Math.Round(point.X);
        int py = (int)Math.Round(point.Y);
        if (!VisibleOrUncover(point) || !await PlacePointerAsync(px, py, token))
            throw new InvalidOperationException("The target is covered.");
        LocalTiming.Mark(TimingStage.PointerPlaced);
        await Task.Delay(16, token);
        await validateAfterHover();
        token.ThrowIfCancellationRequested();
        await UserTakeover.WaitWhilePausedAsync(token);
        // A hold can outlast the preview or move the control after the first hover read.
        if (UserTakeover.ConsumeResume())
            await validateAfterHover();
        RequireReady();
        if (!VisibleOrUncover(point) || !Native.GetCursorPos(out var cursor) || Math.Abs(cursor.X - px) > 1 || Math.Abs(cursor.Y - py) > 1)
        {
            await UserTakeover.WaitWhilePausedAsync(token);
            throw new InvalidOperationException("Paused. Re-check the target.");
        }
        // A hold can start during the hover read and end with the pointer still
        // on the target. Recheck identity and deadlines before the click.
        await validateAfterHover();
        token.ThrowIfCancellationRequested();
        if (UserTakeover.Paused || UserTakeover.ButtonHeld ||
            !VisibleOrUncover(point) || !Native.GetCursorPos(out cursor) ||
            Math.Abs(cursor.X - px) > 1 || Math.Abs(cursor.Y - py) > 1)
        {
            await UserTakeover.WaitWhilePausedAsync(token);
            token.ThrowIfCancellationRequested();
            await validateAfterHover();
            await UserTakeover.WaitWhilePausedAsync(token);
            if (!VisibleOrUncover(point) || !Native.GetCursorPos(out cursor) ||
                Math.Abs(cursor.X - px) > 1 || Math.Abs(cursor.Y - py) > 1)
                throw new InvalidOperationException("Paused. Re-check the target.");
        }
        RequireReady();
        if (scroll != null)
        {
            var pulses = DesktopExecutionGuard.WheelPulses(wheelDelta, scroll == "up", pacedScroll);
            for (int i = 0; i < pulses.Length; i++)
            {
                if (i > 0) await Task.Delay(DesktopExecutionGuard.SlowWheelIntervalMs, token);
                token.ThrowIfCancellationRequested();
                if (UserTakeover.Paused || UserTakeover.ButtonHeld)
                    throw new OperationCanceledException("Scroll superseded by user input.");
                await validateAfterHover();
                token.ThrowIfCancellationRequested();
                RequireReady();
                if (UserTakeover.Paused || UserTakeover.ButtonHeld ||
                    !VisibleOrUncover(point) || !Native.GetCursorPos(out cursor) ||
                    Math.Abs(cursor.X - px) > 1 || Math.Abs(cursor.Y - py) > 1)
                    throw new InvalidOperationException("Scroll target changed. Stopped.");
                UserTakeover.ThrowIfStopRequested();
                Native.Send(Native.Input.Mouse(0x800, pulses[i]));
                LocalTiming.Mark(TimingStage.InputSent);
            }
        }
        else
        {
            token.ThrowIfCancellationRequested();
            UserTakeover.AgentClicking = true;
            try
            {
                Native.Send(Native.Input.Mouse(2));
                LocalTiming.Mark(TimingStage.InputSent);
                await Task.Delay(6, token);
            }
            finally
            {
                try { Native.Send(Native.Input.Mouse(4)); }
                finally { UserTakeover.AgentClicking = false; }
            }
        }
    }
}

internal static class Native
{
    [StructLayout(LayoutKind.Sequential)]
    internal readonly record struct Pixel(int X, int Y);
    [StructLayout(LayoutKind.Sequential)]
    internal struct Bounds { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    internal struct Input
    {
        internal const nint ExtraTag = 0x626C6E6B;
        private uint kind;
        private Payload data;

        // INPUT contains a union aligned to the native pointer size.
        [StructLayout(LayoutKind.Explicit)]
        private struct Payload
        {
            [FieldOffset(0)] public int x;
            [FieldOffset(4)] public int y;
            [FieldOffset(8)] public int mouseData;
            [FieldOffset(12)] public uint mouseFlags;
            [FieldOffset(16)] public uint time;
            [FieldOffset(16)] public nint keyboardExtra;
            [FieldOffset(24)] public nint extra;
            [FieldOffset(0)] public ushort virtualKey;
            [FieldOffset(2)] public ushort scanCode;
            [FieldOffset(4)] public uint keyboardFlags;
        }

        public static Input Move(int x, int y) =>
            new() { data = new Payload { x = x, y = y, mouseFlags = 0xC001, extra = ExtraTag } }; // ABSOLUTE | VIRTUALDESK | MOVE

        public static Input Mouse(uint flags, int amount = 0) =>
            new() { data = new Payload { mouseFlags = flags, mouseData = amount, extra = ExtraTag } };
        public static Input Unicode(char c, bool up) =>
            new() { kind = 1, data = new Payload { scanCode = c, keyboardFlags = up ? 6u : 4u, keyboardExtra = ExtraTag } };
        public static Input VirtualKey(ushort vk, bool up, bool extended = false) =>
            new()
            {
                kind = 1,
                data = new Payload
                {
                    virtualKey = vk,
                    scanCode = (ushort)Native.MapVirtualKeyW(vk, 0),
                    keyboardFlags = (up ? 2u : 0u) | (extended ? 1u : 0u),
                    keyboardExtra = ExtraTag
                }
            };
    }

    // Tag motion just like clicks. Use pixel centers to avoid edge rounding
    // across displays with different DPI and negative virtual origins.
    public static bool MovePointer(int x, int y)
    {
        if (!UserTakeover.Armed) return SetCursorPos(x, y);
        int width = GetSystemMetrics(78), height = GetSystemMetrics(79);
        if (width <= 0 || height <= 0) return false;
        int nx = (int)((x - GetSystemMetrics(76) + .5) * 65536 / width);
        int ny = (int)((y - GetSystemMetrics(77) + .5) * 65536 / height);
        if (nx is < 0 or > 65535 || ny is < 0 or > 65535) return false;
        Send(Input.Move(nx, ny));
        return true;
    }

    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);

    public static void Send(params Input[] events)
    {
        if (SendInput((uint)events.Length, events, Marshal.SizeOf<Input>()) != events.Length)
            throw new InvalidOperationException("Windows could not deliver the input.");
    }

    internal delegate bool EnumWindowsProc(nint hwnd, nint lParam);

    [DllImport("user32.dll")] private static extern uint SendInput(uint count, Input[] events, int size);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(nint window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(nint window, int id);
    [DllImport("user32.dll")] public static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] public static extern nint GetShellWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(nint handle);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(nint handle);
    [DllImport("user32.dll")] public static extern bool ShowWindow(nint handle, int cmdShow);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool attach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc callback, nint lParam);
    [DllImport("user32.dll")] public static extern bool IsWindow(nint handle);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(nint handle, StringBuilder text, int maxCount);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(nint handle, StringBuilder text, int maxCount);
    [DllImport("user32.dll")] public static extern int GetWindowTextLengthW(nint handle);
    [DllImport("user32.dll")] public static extern uint MapVirtualKeyW(uint code, uint mapType);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(nint hwnd, int attribute, out int value, int size);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(nint handle, out Bounds bounds);
    [DllImport("user32.dll")] public static extern bool IsIconic(nint handle);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(nint handle);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(nint handle, out uint pid);
    [DllImport("user32.dll")] public static extern nint GetAncestor(nint handle, uint flags);
    [DllImport("user32.dll")] public static extern nint WindowFromPoint(Pixel point);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out Pixel point);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] public static extern nint SetWindowLongPtrW(nint handle, int index, nint value);
    [DllImport("user32.dll")] public static extern nint GetWindowLongPtrW(nint handle, int index);
}
