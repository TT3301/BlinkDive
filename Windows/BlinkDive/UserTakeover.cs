namespace BlinkDive;

/// <summary>
/// Physical mouse movement or a held button pauses the current action.
/// The action resumes after the user stops, unless Esc cancels it.
/// </summary>
internal static class UserTakeover
{
    internal static bool Paused { get; private set; }

    internal static bool ButtonHeld =>
        Native.GetAsyncKeyState(1) < 0 || Native.GetAsyncKeyState(2) < 0 || Native.GetAsyncKeyState(4) < 0;

    internal static void BeginPause() => Paused = true;

    internal static async Task WaitWhilePausedAsync(CancellationToken token, Action<string>? progress = null)
    {
        if (ButtonHeld) Paused = true;
        Native.Pixel? anchor = Native.GetCursorPos(out var start) ? start : null;
        long quietSince = Environment.TickCount64;
        while (Paused || ButtonHeld)
        {
            token.ThrowIfCancellationRequested();
            progress?.Invoke("Paused");
            await Task.Delay(40, token);
            if (ButtonHeld || !Native.GetCursorPos(out var now))
            {
                Paused = true;
                quietSince = Environment.TickCount64;
                if (Native.GetCursorPos(out var held)) anchor = held;
                continue;
            }
            if (anchor is { } previous &&
                (Math.Abs(now.X - previous.X) > 2 || Math.Abs(now.Y - previous.Y) > 2))
            {
                anchor = now;
                quietSince = Environment.TickCount64;
                continue;
            }
            anchor = now;
            if (Environment.TickCount64 - quietSince >= 800) Paused = false;
        }
    }

    internal static async Task<bool> PauseIfUserMovedAsync(Native.Pixel? agentCursor, CancellationToken token, Action<string>? progress = null)
    {
        bool moved = false;
        if (agentCursor is { } agent && Native.GetCursorPos(out var now))
            moved = Math.Abs(now.X - agent.X) + Math.Abs(now.Y - agent.Y) > 80;
        if (!moved && !ButtonHeld && !Paused) return false;
        Paused = true;
        await WaitWhilePausedAsync(token, progress);
        return true;
    }
}
