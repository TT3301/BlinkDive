using System.Runtime.InteropServices;
using System.Windows.Automation;

namespace BlinkDive;

internal sealed record FrontWindow(nint Handle, uint Pid, Rect Bounds)
{
    private static readonly NativeObservationLane Reads = new();
    public static FrontWindow? Read(nint handle)
    {
        if (handle == 0 || !Native.IsWindowVisible(handle) || Native.IsIconic(handle) ||
            !Native.GetWindowRect(handle, out var r) || r.Right <= r.Left || r.Bottom <= r.Top) return null;
        Native.GetWindowThreadProcessId(handle, out uint pid);
        if (pid == Environment.ProcessId || pid == 0 || handle == Native.GetShellWindow()) return null;
        return new(handle, pid, new Rect(r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top));
    }

    public static FrontWindow? Current() => Read(Native.GetForegroundWindow());

    public bool CurrentOrPanel(nint panel)
    {
        nint front = Native.GetForegroundWindow();
        return (front == Handle || front == panel) && this == Read(Handle);
    }

    public void RequireFront()
    {
        if (Current() != this) throw new InvalidOperationException("Window changed. Preview again.");
    }

    public bool Visible(Point center)
    {
        var point = new Native.Pixel((int)center.X, (int)center.Y);
        return Bounds.Contains(center) && Native.GetAncestor(Native.WindowFromPoint(point), 2) == Handle;
    }

    public async Task<List<Target>> ObserveAsync(Command command, CancellationToken token)
    {
        RequireFront();
        if (command.Kind == Operation.Follow && Vision.IsSquare(command.Text))
            return await Vision.SquaresAsync(this, command.Text, token);
        LocalTiming.Mark(TimingStage.UiaStart);
        var controls = await Reads.ReadAsync(Pid, Controls, TimeSpan.FromSeconds(4), token);
        LocalTiming.Mark(TimingStage.UiaEnd);
        token.ThrowIfCancellationRequested();
        RequireFront();
        if (command.Kind == Operation.Follow) return controls.Where(t => t.Role != "Text").ToList();
        if (command.Kind == Operation.Task || command.Steps != null ||
            Target.Resolve(command.Text, controls, command.Kind == Operation.Find, false) == null)
        {
            LocalTiming.Mark(TimingStage.OcrStart);
            AddWords(command, controls, await Vision.WordsAsync(this, command, token));
            LocalTiming.Mark(TimingStage.OcrEnd);
        }
        token.ThrowIfCancellationRequested();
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

    private List<Target> Controls(CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (this != Read(Handle)) throw new InvalidOperationException("Window changed. Preview again.");
        var pairs = new List<(AutomationElement, Target)>();
        var root = AutomationElement.FromHandle(Handle);
        var cache = new CacheRequest();
        foreach (var property in new[] { AutomationElement.NameProperty, AutomationElement.BoundingRectangleProperty,
            AutomationElement.IsEnabledProperty, AutomationElement.IsOffscreenProperty, AutomationElement.IsPasswordProperty,
            AutomationElement.ControlTypeProperty, AutomationElement.AutomationIdProperty, TogglePattern.ToggleStateProperty })
            cache.Add(property);
        var types = new[] { ControlType.Button, ControlType.Hyperlink, ControlType.TabItem, ControlType.CheckBox,
            ControlType.RadioButton, ControlType.Edit, ControlType.MenuItem, ControlType.ListItem, ControlType.Text,
            ControlType.ComboBox, ControlType.TreeItem, ControlType.SplitButton };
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
            if (info.IsOffscreen || info.IsPassword || !info.IsEnabled || string.IsNullOrWhiteSpace(info.Name) || info.Name.Length > 120)
                continue;
            var box = Rect.Intersect(info.BoundingRectangle, Bounds);
            if (box.Width < 2 || box.Height < 2) continue;
            bool? check = item.GetCachedPropertyValue(TogglePattern.ToggleStateProperty, true) switch
            {
                ToggleState.On => true, ToggleState.Off => false, _ => null
            };
            var target = new Target(info.Name.Trim(), box, info.ControlType.ProgrammaticName.Split('.').Last(), check, info.AutomationId);
            if (!Visible(target.Center)) continue;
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
            if (targets.Count == 700) throw new InvalidOperationException("Too many controls. Narrow the window first.");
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
                if (!Visible(center)) return false;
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
        if (element == null || element.Current.IsPassword || element.Current.ControlType != ControlType.Edit ||
            !element.Current.IsEnabled || element.Current.IsOffscreen ||
            !element.TryGetCurrentPattern(ValuePattern.Pattern, out var pattern) || ((ValuePattern)pattern).Current.IsReadOnly)
            throw new InvalidOperationException("Focus an editable, non-password field first.");
        var box = element.Current.BoundingRectangle;
        if (box.IsEmpty || !Visible(new Point(box.X + box.Width / 2, box.Y + box.Height / 2)))
            throw new InvalidOperationException("The field is covered.");
        string id = string.Join(".", element.GetRuntimeId());
        token.ThrowIfCancellationRequested();
        RequireFront();
        return new Target("", box, "Edit", Id: id);
    }

    public async Task TypeAsync(string text, Target editor, Action checkPreview, CancellationToken token)
    {
        bool started = false;
        foreach (char c in text)
        {
            token.ThrowIfCancellationRequested();
            if (editor != await FocusedEditorAsync(token)) throw new InvalidOperationException("The input field changed.");
            token.ThrowIfCancellationRequested();
            RequireReady();
            if (!started) checkPreview();
            started = true;
            Native.Send(Native.Input.Unicode(c, false), Native.Input.Unicode(c, true));
            await Task.Delay(8, token);
        }
    }

    private void RequireReady()
    {
        RequireFront();
        if (new[] { 0x10, 0x11, 0x12, 0x5B, 0x5C, 1, 2 }.Any(key => Native.GetAsyncKeyState(key) < 0))
            throw new InvalidOperationException("Release the mouse and modifier keys, then try again.");
    }

    public async Task PointAsync(Point point, string? scroll, CancellationToken token,
                                 Func<Task> validateAfterHover)
    {
        token.ThrowIfCancellationRequested();
        RequireReady();
        if (!Visible(point) || !Native.SetCursorPos((int)point.X, (int)point.Y))
            throw new InvalidOperationException("The target is covered.");
        LocalTiming.Mark(TimingStage.PointerPlaced);
        await Task.Delay(16, token);
        await validateAfterHover();
        token.ThrowIfCancellationRequested();
        RequireReady();
        if (!Visible(point) || !Native.GetCursorPos(out var cursor) || cursor.X != (int)point.X || cursor.Y != (int)point.Y)
            throw new InvalidOperationException("Pointer moved. Stopped.");
        if (scroll != null)
        {
            Native.Send(Native.Input.Mouse(0x800, scroll == "up" ? 600 : -600));
            LocalTiming.Mark(TimingStage.InputSent);
        }
        else
        {
            token.ThrowIfCancellationRequested();
            Native.Send(Native.Input.Mouse(2));
            LocalTiming.Mark(TimingStage.InputSent);
            try { await Task.Delay(6, token); }
            finally { Native.Send(Native.Input.Mouse(4)); }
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
            [FieldOffset(24)] public nint extra;
            [FieldOffset(2)] public ushort scanCode;
            [FieldOffset(4)] public uint keyboardFlags;
        }

        public static Input Mouse(uint flags, int amount = 0) =>
            new() { data = new Payload { mouseFlags = flags, mouseData = amount } };
        public static Input Unicode(char c, bool up) =>
            new() { kind = 1, data = new Payload { scanCode = c, keyboardFlags = up ? 6u : 4u } };
    }

    public static void Send(params Input[] events)
    {
        if (SendInput((uint)events.Length, events, Marshal.SizeOf<Input>()) != events.Length)
            throw new InvalidOperationException("Windows could not deliver the input.");
    }

    [DllImport("user32.dll")] private static extern uint SendInput(uint count, Input[] events, int size);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(nint window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(nint window, int id);
    [DllImport("user32.dll")] public static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] public static extern nint GetShellWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(nint handle);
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
