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
                bool anyReplaced = false;
                foreach (uint id in StandardCursorIds)
                {
                    nint blank = CreateBlankCursor();
                    if (blank == 0) continue;
                    // SetSystemCursor destroys the passed cursor handle upon success.
                    if (SetSystemCursor(blank, id))
                        anyReplaced = true;
                    else
                        DestroyCursor(blank);
                }
                hidden = anyReplaced;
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
        hidden = false;
        try
        {
            SystemParametersInfo(SpiSetCursors, 0, 0, 0);
        }
        catch (Exception) { }
    }

    private static void EnsureSafetyHooks()
    {
        if (hooksRegistered) return;
        hooksRegistered = true;
        AppDomain.CurrentDomain.ProcessExit += (_, _) => Restore();
        AppDomain.CurrentDomain.UnhandledException += (_, _) => Restore();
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
