using System.Runtime.InteropServices;

namespace BlinkDive;

/// <summary>
/// Physical mouse movement or a held button pauses the current action.
/// The action resumes after the user stops, unless Esc cancels it.
/// Injected agent input is ignored so BlinkDive's own clicks do not pause.
/// </summary>
internal static class UserTakeover
{
    private const int WhMouseLl = 14;
    private const int WmMouseMove = 0x0200;
    private const int WmLButtonDown = 0x0201;
    private const int WmLButtonUp = 0x0202;
    private const int WmRButtonDown = 0x0204;
    private const int WmRButtonUp = 0x0205;
    private const int WmMButtonDown = 0x0207;
    private const int WmMButtonUp = 0x0208;
    private const uint LlmhfInjected = 0x00000001;

    private static readonly HookProc Callback = Hook;
    private static nint hook;
    private static Native.Pixel lastPhysical;
    private static Native.Pixel lastPoll;
    private static bool havePoll;
    private static Native.Pixel? agentCursor;
    private static bool havePhysical;
    private static long quietSince;
    private static int buttonsDown;
    private static bool resumed;
    private static CancellationTokenSource? poll;

    internal static bool Paused { get; private set; }
    internal static bool Armed { get; set; }
    internal static bool AgentClicking { get; set; }
    internal static Action<string>? Progress { get; set; }

    internal static bool ButtonHeld => buttonsDown > 0 || PhysicalButtonDown();

    internal static void NoteAgentCursor()
    {
        if (Native.GetCursorPos(out var point)) agentCursor = point;
    }

    internal static void Install()
    {
        if (hook != 0) return;
        hook = SetWindowsHookEx(WhMouseLl, Callback, GetModuleHandle(null), 0);
    }

    internal static void Uninstall()
    {
        if (hook == 0) return;
        UnhookWindowsHookEx(hook);
        hook = 0;
        Reset();
    }

    internal static void Begin()
    {
        Install();
        Reset();
        Armed = true;
        poll = new CancellationTokenSource();
        _ = PollAsync(poll.Token);
    }

    internal static void End()
    {
        Armed = false;
        poll?.Cancel();
        poll = null;
        Reset();
    }

    internal static void Reset()
    {
        Paused = false;
        resumed = false;
        buttonsDown = 0;
        havePhysical = false;
        havePoll = false;
        agentCursor = null;
        AgentClicking = false;
        quietSince = Environment.TickCount64;
    }

    internal static bool ConsumeResume()
    {
        bool value = resumed;
        resumed = false;
        return value;
    }

    internal static void BeginPause()
    {
        if (Paused) return;
        Paused = true;
        Progress?.Invoke("Paused");
    }

    internal static async Task WaitWhilePausedAsync(CancellationToken token, Action<string>? progress = null)
    {
        progress ??= Progress;
        if (ButtonHeld) BeginPause();
        while (Paused || ButtonHeld)
        {
            token.ThrowIfCancellationRequested();
            progress?.Invoke("Paused");
            await Task.Delay(40, token);
            if (ButtonHeld)
            {
                Paused = true;
                quietSince = Environment.TickCount64;
                continue;
            }
            if (Environment.TickCount64 - quietSince >= 800)
            {
                Paused = false;
                resumed = true;
            }
        }
    }

    internal static async Task<bool> PauseIfUserMovedAsync(Native.Pixel? agentCursor, CancellationToken token, Action<string>? progress = null)
    {
        bool moved = false;
        if (agentCursor is { } agent && Native.GetCursorPos(out var now))
            moved = Math.Abs(now.X - agent.X) + Math.Abs(now.Y - agent.Y) > 80;
        if (!moved && !ButtonHeld && !Paused) return false;
        BeginPause();
        await WaitWhilePausedAsync(token, progress);
        return true;
    }

    private static nint Hook(int code, nint wParam, nint lParam)
    {
        if (code >= 0 && Armed)
        {
            var info = Marshal.PtrToStructure<MouseLlHook>(lParam);
            if ((info.Flags & LlmhfInjected) == 0)
            {
                int msg = (int)wParam;
                bool ownWindow = OverOwnWindow(info.Point);
                // A drag can start on another app and end on the HUD or command bar.
                // Count that release even when the pointer is over BlinkDive, or the
                // pause stays latched after the user lets go.
                if (msg is WmLButtonUp or WmRButtonUp or WmMButtonUp)
                {
                    if (buttonsDown > 0)
                    {
                        buttonsDown--;
                        quietSince = Environment.TickCount64;
                    }
                    if (!ownWindow) NotePhysical(info.Point);
                }
                else if (!ownWindow)
                {

                    if (msg is WmLButtonDown or WmRButtonDown or WmMButtonDown)
                    {
                        buttonsDown++;
                        NotePhysical(info.Point);
                    }
                    else if (msg == WmMouseMove)
                    {
                        if (!havePhysical ||
                            Math.Abs(info.Point.X - lastPhysical.X) > 2 ||
                            Math.Abs(info.Point.Y - lastPhysical.Y) > 2)
                            NotePhysical(info.Point);
                    }
                }
            }
        }
        return CallNextHookEx(hook, code, wParam, lParam);
    }

    private static async Task PollAsync(CancellationToken token)
    {
        try
        {
            while (!token.IsCancellationRequested && Armed)
            {
                if (Native.GetCursorPos(out var now))
                {
                    bool jumped = havePoll &&
                        (Math.Abs(now.X - lastPoll.X) > 2 || Math.Abs(now.Y - lastPoll.Y) > 2);
                    bool awayFromAgent = agentCursor is not { } agent ||
                        Math.Abs(now.X - agent.X) > 6 || Math.Abs(now.Y - agent.Y) > 6;
                    lastPoll = now;
                    havePoll = true;
                    // Stay paused only while the user keeps moving or holding a button.
                    // A cursor left away from the agent position must not block resume.
                    if (!OverOwnWindow(now) && ((jumped && awayFromAgent) || (PhysicalButtonDown() && !AgentClicking)))
                        NotePhysical(now);
                }
                await Task.Delay(30, token);
            }
        }
        catch (OperationCanceledException) { }
    }

    private static bool PhysicalButtonDown() =>
        !AgentClicking && (Native.GetAsyncKeyState(1) < 0 || Native.GetAsyncKeyState(2) < 0 || Native.GetAsyncKeyState(4) < 0);

    private static bool OverOwnWindow(Native.Pixel point)
    {
        nint hwnd = Native.WindowFromPoint(point);
        if (hwnd == 0) return false;
        Native.GetWindowThreadProcessId(hwnd, out uint pid);
        return pid == (uint)Environment.ProcessId;
    }

    private static void NotePhysical(Native.Pixel point)
    {
        lastPhysical = point;
        havePhysical = true;
        quietSince = Environment.TickCount64;
        if (!Paused)
        {
            Paused = true;
            Progress?.Invoke("Paused");
        }
    }

    private delegate nint HookProc(int code, nint wParam, nint lParam);

    [StructLayout(LayoutKind.Sequential)]
    private struct MouseLlHook
    {
        public Native.Pixel Point;
        public uint MouseData;
        public uint Flags;
        public uint Time;
        public nint ExtraInfo;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern nint SetWindowsHookEx(int idHook, HookProc lpfn, nint hMod, uint dwThreadId);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnhookWindowsHookEx(nint hhk);

    [DllImport("user32.dll")]
    private static extern nint CallNextHookEx(nint hhk, int nCode, nint wParam, nint lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern nint GetModuleHandle(string? lpModuleName);
}
