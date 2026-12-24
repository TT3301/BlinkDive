using System.Runtime.InteropServices;

namespace BlinkDive;

/// <summary>
/// OpenAI Computer Use-style takeover controller for Windows:
/// - While Active: hides user's real OS cursor (unless guide mode or opted out).
/// - Moving the physical mouse during Active does NOT abort or steal control;
///   instead it surfaces a floating hint showing the single-press Pause key and Esc exit.
/// - Pressing the Pause key (default Space; single key, no chord!) immediately pauses AI,
///   restores the user's real OS cursor, and starts background screen observation.
/// - Pressing Resume returns control to AI with the observed activity summary injected
///   directly into the planner context so it never asks "what did you do?".
/// - Pressing Esc exits active AI control cleanly and restores the OS cursor.
/// </summary>
internal static class UserTakeover
{
    private const int WhMouseLl = 14;
    private const int WhKeyboardLl = 13;
    private const int WmKeyDown = 0x0100;
    private const int WmKeyUp = 0x0101;
    private const int WmSysKeyDown = 0x0104;
    private const int WmSysKeyUp = 0x0105;

    private static readonly HookProc MouseCallback = MouseHook;
    private static readonly HookProc KeyboardCallback = KeyboardHook;
    private static nint mouseHook;
    private static nint keyboardHook;
    private static long lastMoveHintTick;
    private static bool resumed;
    private static int pauseKey;
    private static CancellationTokenSource? planning;
    private static volatile ControlSessionState state;
    private static int stopRequested;
    internal static bool StopRequested => Volatile.Read(ref stopRequested)!=0;
    internal static void ThrowIfStopRequested(){ if(StopRequested) throw new OperationCanceledException("Stopped by user."); }

    internal static PauseActivityLog ActivityLog { get; } = new();
    internal static ControlSessionState State => state;
    internal static bool Paused => State == ControlSessionState.Paused;
    internal static bool Armed => State != ControlSessionState.Idle;
    internal static bool AgentClicking { get; set; }
    internal static bool ButtonHeld => PhysicalButtonDown();

    internal static Action<ControlSessionState>? StateChanged { get; set; }
    internal static Action? UserMovedWhileActive { get; set; }
    internal static Action? ExitRequested { get; set; }

    internal static PauseKeyOption CurrentPauseKey() =>
        PauseKeyConfig.Parse(Preferences.Read("PauseControlKey", 0));

    private static void Install()
    {
        nint mod = GetModuleHandle(null);
        mouseHook = SetWindowsHookEx(WhMouseLl, MouseCallback, mod, 0);
        keyboardHook = SetWindowsHookEx(WhKeyboardLl, KeyboardCallback, mod, 0);
        if (mouseHook == 0 || keyboardHook == 0)
        {
            Uninstall();
            throw new InvalidOperationException("Cannot lock input safely. Control was not started.");
        }
    }

    private static void Uninstall()
    {
        if (mouseHook != 0) UnhookWindowsHookEx(mouseHook);
        if (keyboardHook != 0) UnhookWindowsHookEx(keyboardHook);
        mouseHook = keyboardHook = 0;
    }

    internal static void Begin(bool isGuideMode = false)
    {
        // A local sequence may hand off to an autonomous planner in the same run.
        if (Armed) { ThrowIfStopRequested(); return; }
        Interlocked.Exchange(ref stopRequested,0);
        ActivityLog.Reset();
        if (isGuideMode) return;
        pauseKey = PauseKeyConfig.VirtualKey(CurrentPauseKey());
        Install();
        planning = new();
        state = ControlSessionState.Active;
        lastMoveHintTick = 0;
        SystemCursorGuard.Hide();
        StateChanged?.Invoke(State);
    }

    internal static void End()
    {
        if (!Armed) return;
        state = ControlSessionState.Idle;
        Uninstall();
        SystemCursorGuard.Restore();
        TakeoverObserver.Stop();
        planning?.Dispose();
        planning = null;
        resumed = false;
        ActivityLog.Reset();
        StateChanged?.Invoke(State);
    }

    // Associate the snapshot and the request with one active interval. A pause
    // invalidates both, even when the user resumes before the response arrives.
    internal static CancellationTokenSource PlanningInterval(CancellationToken token) =>
        CancellationTokenSource.CreateLinkedTokenSource(token, planning?.Token ?? default);

    internal static async Task<T?> PlanAsync<T>(CancellationTokenSource interval, CancellationToken run,
        Func<CancellationToken, Task<T>> request) where T : class
    {
        try
        {
            interval.Token.ThrowIfCancellationRequested();
            var result = await request(interval.Token);
            interval.Token.ThrowIfCancellationRequested();
            return result;
        }
        catch (OperationCanceledException) when (!run.IsCancellationRequested && interval.IsCancellationRequested)
        {
            return null;
        }
    }

    internal static bool ConsumeResume()
    {
        bool value = resumed;
        resumed = false;
        return value;
    }

    internal static string ConsumePausedContext(out int observedCount) =>
        ActivityLog.ConsumeForPlannerPrompt(out observedCount);

    internal static void BeginPause()
    {
        if (!Armed || State == ControlSessionState.Paused) return;
        state = ControlSessionState.Paused;
        if (planning != null) _ = planning.CancelAsync();
        SystemCursorGuard.Restore();
        TakeoverObserver.Start();
        StateChanged?.Invoke(ControlSessionState.Paused);
    }

    internal static void ResumeFromUser()
    {
        if (!Armed || State != ControlSessionState.Paused) return;
        TakeoverObserver.Stop();
        planning?.Dispose();
        planning = new();
        resumed = true;
        state = ControlSessionState.Active;
        lastMoveHintTick = 0;
        SystemCursorGuard.Hide();
        StateChanged?.Invoke(State);
    }

    internal static async Task WaitWhilePausedAsync(CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        ThrowIfStopRequested();
        while (Paused) { ThrowIfStopRequested(); await Task.Delay(50, token); }
        token.ThrowIfCancellationRequested();
        ThrowIfStopRequested();
    }

    private static nint MouseHook(int code, nint wParam, nint lParam)
    {
        if (code >= 0 && State == ControlSessionState.Active &&
            Marshal.PtrToStructure<MouseLlHook>(lParam).ExtraInfo != Native.Input.ExtraTag)
        {
            // Consume the event itself. Repositioning here creates a second
            // untagged move and can race the agent's own pointer placement.
            EmitMoveHintThrottled();
            return 1;
        }
        return CallNextHookEx(mouseHook, code, wParam, lParam);
    }

    private static nint KeyboardHook(int code, nint wParam, nint lParam)
    {
        if (code >= 0 && State == ControlSessionState.Active)
        {
            var info = Marshal.PtrToStructure<KbdLlHook>(lParam);
            if (info.ExtraInfo != Native.Input.ExtraTag)
            {
                int vk = (int)info.VkCode;
                if ((int)wParam is WmKeyDown or WmSysKeyDown)
                {
                    if (vk == pauseKey) BeginPause();
                    else if (vk == PauseKeyConfig.VkEscape)
                    {
                        // Set the dispatch fence synchronously in the hook.
                        // Dispatcher cleanup can run later, but another wheel
                        // pulse or keystroke must not slip through in between.
                        Interlocked.Exchange(ref stopRequested,1);
                        if (planning != null) _ = planning.CancelAsync();
                        ExitRequested?.Invoke();
                    }
                    return 1;
                }
                // Let Windows release keys held before control (e.g. Ctrl+Enter).
                if ((int)wParam is WmKeyUp or WmSysKeyUp && Native.GetAsyncKeyState(vk) >= 0)
                    return 1;
            }
        }
        return CallNextHookEx(keyboardHook, code, wParam, lParam);
    }

    private static void EmitMoveHintThrottled()
    {
        long now = Environment.TickCount64;
        if (lastMoveHintTick != 0 && now - lastMoveHintTick < 450) return;
        lastMoveHintTick = now;
        UserMovedWhileActive?.Invoke();
    }

    private static bool PhysicalButtonDown() =>
        !AgentClicking && (Native.GetAsyncKeyState(1) < 0 || Native.GetAsyncKeyState(2) < 0 || Native.GetAsyncKeyState(4) < 0);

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

    [StructLayout(LayoutKind.Sequential)]
    private struct KbdLlHook
    {
        public uint VkCode;
        public uint ScanCode;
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
