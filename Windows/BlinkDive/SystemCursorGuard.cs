using System.Runtime.InteropServices;

namespace BlinkDive;

/// <summary>
/// Safely hides the user's real Windows OS cursor globally while BlinkDive's rounded
/// AI cursor is actively driving the screen, and ALWAYS restores the user's cursor
/// scheme via SPI_SETCURSORS on pause, exit, cancel, dispose, or process crash.
/// </summary>
internal static class SystemCursorGuard
{
    private static readonly uint[] StandardCursorIds =
    [
        32512, // OCR_NORMAL
        32513, // OCR_IBEAM
        32514, // OCR_WAIT
        32515, // OCR_CROSS
        32649, // OCR_HAND
        32650, // OCR_APPSTARTING
        32642, // OCR_SIZENWSE
        32643, // OCR_SIZENESW
        32644, // OCR_SIZEWE
        32645, // OCR_SIZENS
        32646  // OCR_SIZEALL
    ];

    private const uint SpiSetCursors = 0x0057;
    private static readonly object Gate = new();
    private static bool hidden;
    private static bool hooksRegistered;
    private static Process? watchdog;
    private static EventWaitHandle? cleanExit;

    internal static int RunWatchdog(int parentPid, string eventId)
    {
        if (!Guid.TryParseExact(eventId, "N", out _)) return 1;
        try
        {
            using var signal = EventWaitHandle.OpenExisting(@"Local\BlinkDive.Cursor." + eventId);
            using var parent = Process.GetProcessById(parentPid);
            parent.WaitForExit();
            if (signal.WaitOne(0)) return 0;
        }
        catch (Exception) { /* Parent might have died before the watchdog started. */ }
        return SystemParametersInfo(SpiSetCursors, 0, 0, 0) ? 0 : 1;
    }

    internal static bool IsHidden
    {
        get { lock (Gate) return hidden; }
    }

    internal static void Hide()
    {
        if (Preferences.Read("HideUserCursorWhileControlling", 1) == 0) return;
        lock (Gate)
        {
            if (hidden) return;
            EnsureSafetyHooks();
            try
            {
                if (!EnsureWatchdog()) return;
                foreach (uint id in StandardCursorIds)
                {
                    nint blank = CreateBlankCursor();
                    if (blank == 0) continue;
                    // SetSystemCursor destroys the passed cursor handle upon success.
                    if (SetSystemCursor(blank, id))
                        hidden = true;
                    else
                        DestroyCursor(blank);
                }
            }
            catch (Exception)
            {
                RestoreLocked();
            }
        }
    }

    internal static void Restore()
    {
        lock (Gate)
        {
            RestoreLocked();
        }
    }

    private static void RestoreLocked()
    {
        if (!hidden) return;
        try
        {
            hidden = !SystemParametersInfo(SpiSetCursors, 0, 0, 0);
        }
        catch (Exception) { }
    }

    private static void EnsureSafetyHooks()
    {
        if (hooksRegistered) return;
        hooksRegistered = true;
        AppDomain.CurrentDomain.ProcessExit += (_, _) => { Restore(); MarkCleanExit(); };
        AppDomain.CurrentDomain.UnhandledException += (_, _) => { Restore(); MarkCleanExit(); };
    }

    private static void MarkCleanExit()
    {
        lock (Gate)
        {
            if (!hidden) cleanExit?.Set();
        }
    }

    private static bool EnsureWatchdog()
    {
        if (watchdog is { HasExited: false }) return true;
        watchdog?.Dispose();
        cleanExit?.Dispose();
        string? exe = Environment.ProcessPath;
        if (string.IsNullOrWhiteSpace(exe)) return false;
        string eventId = Guid.NewGuid().ToString("N");
        cleanExit = new EventWaitHandle(false, EventResetMode.ManualReset, @"Local\BlinkDive.Cursor." + eventId);
        var psi = new ProcessStartInfo
        {
            FileName = exe,
            UseShellExecute = false,
            CreateNoWindow = true,
            WindowStyle = ProcessWindowStyle.Hidden
        };
        if (Path.GetFileNameWithoutExtension(exe).Equals("dotnet", StringComparison.OrdinalIgnoreCase))
            psi.ArgumentList.Add(typeof(SystemCursorGuard).Assembly.Location);
        psi.ArgumentList.Add("--cursor-watchdog");
        psi.ArgumentList.Add(Environment.ProcessId.ToString());
        psi.ArgumentList.Add(eventId);
        watchdog = Process.Start(psi);
        return watchdog != null;
    }

    private static nint CreateBlankCursor()
    {
        // 32x32 monochrome 1bpp transparent cursor: AND mask = all 0xFF, XOR mask = all 0x00.
        const int bytes = 32 * 32 / 8;
        byte[] andMask = new byte[bytes];
        Array.Fill(andMask, (byte)0xFF);
        byte[] xorMask = new byte[bytes];
        return CreateCursor(0, 0, 0, 32, 32, andMask, xorMask);
    }

    [DllImport("user32.dll")]
    private static extern nint CreateCursor(nint hInst, int xHotSpot, int yHotSpot, int nWidth, int nHeight, byte[] pvANDPlane, byte[] pvXORPlane);

    [DllImport("user32.dll")]
    private static extern bool DestroyCursor(nint hCursor);

    [DllImport("user32.dll")]
    private static extern bool SetSystemCursor(nint hcur, uint id);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SystemParametersInfo(uint uiAction, uint uiParam, nint pvParam, uint fWinIni);
}
