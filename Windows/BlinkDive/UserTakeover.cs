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
    private const int WmMouseMove = 0x0200;
    private const int WmLButtonDown = 0x0201;
    private const int WmLButtonUp = 0x0202;
    private const int WmRButtonDown = 0x0204;
    private const int WmRButtonUp = 0x0205;
    private const int WmMButtonDown = 0x0207;
    private const int WmMButtonUp = 0x0208;
    private const int WmKeyDown = 0x0100;
    private const int WmSysKeyDown = 0x0104;
    private const uint LlmhfInjected = 0x00000001;
    private const uint LlkhfInjected = 0x00000010;

    private static readonly HookProc MouseCallback = MouseHook;
    private static readonly HookProc KeyboardCallback = KeyboardHook;
    private static nint mouseHook;
    private static nint keyboardHook;
    private static Native.Pixel lastPhysical;
    private static Native.Pixel? agentCursor;
    private static bool havePhysical;
    private static long lastMoveHintTick;
    private static int buttonsDown;
    private static bool resumed;
    private static bool hideCursorForRun = true;

    internal static PauseActivityLog ActivityLog { get; } = new();
    internal static ControlSessionState State { get; private set; } = ControlSessionState.Idle;
    internal static bool Paused => State == ControlSessionState.Paused;
    internal static bool Armed { get; set; }
    internal static bool AgentClicking { get; set; }
    internal static bool ButtonHeld => buttonsDown > 0 || PhysicalButtonDown();

    internal static Action<string>? Progress { get; set; }
    internal static Action<ControlSessionState>? StateChanged { get; set; }
    internal static Action? UserMovedWhileActive { get; set; }
    internal static Action? ExitRequested { get; set; }

    internal static PauseKeyOption CurrentPauseKey() =>
        PauseKeyConfig.Parse(Preferences.Read("PauseControlKey", 0));

    internal static void NoteAgentCursor()
    {
        if (Native.GetCursorPos(out var point)) agentCursor = point;
    }

    internal static void Install()
    {
        nint mod = GetModuleHandle(null);
        if (mouseHook == 0)
            mouseHook = SetWindowsHookEx(WhMouseLl, MouseCallback, mod, 0);
        if (keyboardHook == 0)
            keyboardHook = SetWindowsHookEx(WhKeyboardLl, KeyboardCallback, mod, 0);
    }

    internal static void Uninstall()
    {
        SystemCursorGuard.Restore();
        TakeoverObserver.Stop();
        if (mouseHook != 0)
        {
            UnhookWindowsHookEx(mouseHook);
            mouseHook = 0;
        }
        if (keyboardHook != 0)
        {
            UnhookWindowsHookEx(keyboardHook);
            keyboardHook = 0;
        }
        Reset();
    }

    internal static void Begin(bool isGuideMode = false)
    {
        Install();
        Reset();
        ActivityLog.Reset();
        Armed = true;
        State = ControlSessionState.Active;
        hideCursorForRun = !isGuideMode;
        if (hideCursorForRun) SystemCursorGuard.Hide();
        StateChanged?.Invoke(ControlSessionState.Active);
    }

    internal static void End()
    {
        Armed = false;
        TakeoverObserver.Stop();
        SystemCursorGuard.Restore();
        bool wasActive = State != ControlSessionState.Idle;
        Reset();
        if (wasActive) StateChanged?.Invoke(ControlSessionState.Idle);
    }

    internal static void Reset()
    {
        State = ControlSessionState.Idle;
        resumed = false;
        buttonsDown = 0;
        havePhysical = false;
        agentCursor = null;
        AgentClicking = false;
        lastMoveHintTick = 0;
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
        State = ControlSessionState.Paused;
        SystemCursorGuard.Restore();
        TakeoverObserver.Start();
        StateChanged?.Invoke(ControlSessionState.Paused);
        Progress?.Invoke("Paused");
    }

    internal static void ResumeFromUser()
    {
        if (!Armed || State != ControlSessionState.Paused) return;
        TakeoverObserver.Stop();
        resumed = true;
        State = ControlSessionState.Active;
        lastMoveHintTick = 0;
        if (hideCursorForRun) SystemCursorGuard.Hide();
        StateChanged?.Invoke(ControlSessionState.Active);
    }

    internal static async Task WaitWhilePausedAsync(CancellationToken token, Action<string>? progress = null)
    {
        progress ??= Progress;
        while (Paused)
        {
            token.ThrowIfCancellationRequested();
            progress?.Invoke("Paused");
            await Task.Delay(50, token).ConfigureAwait(false);
        }
    }

    internal static async Task<bool> PauseIfUserMovedAsync(Native.Pixel? agentCursor, CancellationToken token, Action<string>? progress = null)
    {
        // Under the new OpenAI Computer Use control model, mouse movement alone only surfaces
        // the hint banner ("AI is controlling · Press Space to pause · Esc to exit").
        // Pause happens only when the user presses the Pause key (or clicks Pause on the HUD).
        if (!Paused) return false;
        await WaitWhilePausedAsync(token, progress).ConfigureAwait(false);
        return true;
    }

    private static nint MouseHook(int code, nint wParam, nint lParam)
    {
        if (code >= 0 && Armed)
        {
            var info = Marshal.PtrToStructure<MouseLlHook>(lParam);
            if ((info.Flags & LlmhfInjected) == 0)
            {
                int msg = (int)wParam;
                bool ownWindow = OverOwnWindow(info.Point);
                if (msg is WmLButtonUp or WmRButtonUp or WmMButtonUp)
                {
                    if (buttonsDown > 0) buttonsDown--;
                }
                else if (msg is WmLButtonDown or WmRButtonDown or WmMButtonDown)
                {
                    if (!ownWindow)
                    {
                        buttonsDown++;
                        if (State == ControlSessionState.Active)
                            EmitMoveHintThrottled();
                    }
                }
                else if (msg == WmMouseMove && !ownWindow && State == ControlSessionState.Active)
                {
                    if (!havePhysical)
                    {
                        lastPhysical = info.Point;
                        havePhysical = true;
                    }
                    else
                    {
                        int delta = Math.Abs(info.Point.X - lastPhysical.X) + Math.Abs(info.Point.Y - lastPhysical.Y);
                        if (delta >= 18)
                        {
                            lastPhysical = info.Point;
                            EmitMoveHintThrottled();
                        }
                    }
                }
            }
        }
        return CallNextHookEx(mouseHook, code, wParam, lParam);
    }

    private static nint KeyboardHook(int code, nint wParam, nint lParam)
    {
        if (code >= 0 && Armed && State == ControlSessionState.Active)
        {
            int msg = (int)wParam;
            if (msg is WmKeyDown or WmSysKeyDown)
            {
                var info = Marshal.PtrToStructure<KbdLlHook>(lParam);
                if ((info.Flags & LlkhfInjected) == 0)
                {
                    int vk = (int)info.VkCode;
                    int pauseVk = PauseKeyConfig.VirtualKey(CurrentPauseKey());
                    // Single-press Pause key (default Space) immediately pauses and hands back cursor.
                    if (vk == pauseVk)
                    {
                        BeginPause();
                        return 1; // Swallow key so Space doesn't click a focused button in the target app.
                    }
                    // Single-press Esc exits AI control cleanly.
                    if (vk == PauseKeyConfig.VkEscape)
                    {
                        ExitRequested?.Invoke();
                        return 1;
                    }
                }
            }
        }
        return CallNextHookEx(keyboardHook, code, wParam, lParam);
    }

    private static void EmitMoveHintThrottled()
    {
        long now = Environment.TickCount64;
        if (now - lastMoveHintTick < 450) return;
        lastMoveHintTick = now;
        UserMovedWhileActive?.Invoke();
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
