using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Security.Cryptography;
using PixelFormat = System.Drawing.Imaging.PixelFormat;

namespace BlinkDive;

internal sealed record FrameSnapshot(
    Rect Bounds,
    int Width,
    int Height,
    string Title,
    string Hash,
    byte[] Sample,
    int SampleWidth,
    int SampleHeight);

internal sealed record FrameDiff(
    bool ScreenChanged,
    double PixelDiffPercent,
    bool TitleChanged,
    string TitleBefore,
    string TitleAfter,
    string BeforeHash,
    string AfterHash);

internal static class ScreenVerify
{
    private const int DefaultSampleWidth = 96;
    private const int DefaultSampleHeight = 54;
    private const int ChannelDeltaThreshold = 9;

    internal static Rect VisibleRectFor(FrontWindow window)
    {
        var live = window.Refresh() ?? window;
        Rect rect = DisplayLayout.VisibleBounds(live.Bounds);
        return rect.IsEmpty || rect.Width < 4 || rect.Height < 4 ? Rect.Empty : rect;
    }

    internal static System.Windows.Point Norm1000ToScreenPoint(Rect captureRect, int normX, int normY)
    {
        if (captureRect.IsEmpty || captureRect.Width < 1 || captureRect.Height < 1)
            return new System.Windows.Point(0, 0);
        int cx = Math.Clamp(normX, 0, 1000);
        int cy = Math.Clamp(normY, 0, 1000);
        double px = captureRect.X + captureRect.Width * (cx / 1000.0);
        double py = captureRect.Y + captureRect.Height * (cy / 1000.0);
        px = Math.Clamp(px, captureRect.Left + 2, Math.Max(captureRect.Left + 2, captureRect.Right - 2));
        py = Math.Clamp(py, captureRect.Top + 2, Math.Max(captureRect.Top + 2, captureRect.Bottom - 2));
        return new System.Windows.Point(Math.Round(px), Math.Round(py));
    }

    internal static (int X, int Y) ScreenPointToNorm1000(Rect captureRect, System.Windows.Point screenPoint)
    {
        if (captureRect.IsEmpty || captureRect.Width < 1 || captureRect.Height < 1)
            return (0, 0);
        int x = Math.Clamp((int)Math.Round((screenPoint.X - captureRect.X) * 1000.0 / captureRect.Width), 0, 1000);
        int y = Math.Clamp((int)Math.Round((screenPoint.Y - captureRect.Y) * 1000.0 / captureRect.Height), 0, 1000);
        return (x, y);
    }

    internal static FrameSnapshot? Capture(FrontWindow window)
    {
        try
        {
            var live = window.Refresh() ?? window;
            Rect rect = VisibleRectFor(live);
            if (rect.IsEmpty || rect.Width * rect.Height > 32_000_000)
                return null;
            using var bitmap = new Bitmap((int)Math.Round(rect.Width), (int)Math.Round(rect.Height), PixelFormat.Format32bppArgb);
            using (var graphics = Graphics.FromImage(bitmap))
                graphics.CopyFromScreen((int)Math.Round(rect.X), (int)Math.Round(rect.Y), 0, 0, bitmap.Size);
            byte[] sample = SampleBitmap(bitmap, DefaultSampleWidth, DefaultSampleHeight);
            string hash = Convert.ToHexString(SHA256.HashData(sample)).ToLowerInvariant()[..16];
            return new FrameSnapshot(rect, bitmap.Width, bitmap.Height, live.Title, hash, sample, DefaultSampleWidth, DefaultSampleHeight);
        }
        catch (Exception)
        {
            return null;
        }
    }

    internal static string HashBitmap(Bitmap bitmap)
    {
        byte[] sample = SampleBitmap(bitmap, DefaultSampleWidth, DefaultSampleHeight);
        return Convert.ToHexString(SHA256.HashData(sample)).ToLowerInvariant()[..16];
    }

    internal static (string Base64Png, int Width, int Height, string Hash, Rect CaptureRect)? CapturePngBase64(FrontWindow window, int maxWidth = 1280)
    {
        var live = window.Refresh() ?? window;
        Rect rect = VisibleRectFor(live);
        if (rect.IsEmpty || rect.Width * rect.Height > 32_000_000)
            return null;
        int clampedMax = Math.Clamp(maxWidth, 320, 2560);
        using var full = new Bitmap((int)Math.Round(rect.Width), (int)Math.Round(rect.Height), PixelFormat.Format32bppArgb);
        try
        {
            using var graphics = Graphics.FromImage(full);
            graphics.CopyFromScreen((int)Math.Round(rect.X), (int)Math.Round(rect.Y), 0, 0, full.Size);
        }
        catch (System.ComponentModel.Win32Exception) { return null; }
        catch (System.Runtime.InteropServices.ExternalException) { return null; }
        byte[] sample = SampleBitmap(full, DefaultSampleWidth, DefaultSampleHeight);
        string hash = Convert.ToHexString(SHA256.HashData(sample)).ToLowerInvariant()[..16];

        Bitmap output = full;
        Bitmap? resized = null;
        try
        {
            int longest = Math.Max(full.Width, full.Height);
            if (longest > clampedMax)
            {
                int targetW = Math.Max(1, (int)Math.Round(full.Width * (clampedMax / (double)longest)));
                int targetH = Math.Max(1, (int)Math.Round(full.Height * (clampedMax / (double)longest)));
                resized = new Bitmap(targetW, targetH, PixelFormat.Format32bppArgb);
                using var g = Graphics.FromImage(resized);
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(full, 0, 0, targetW, targetH);
                output = resized;
            }
            using var stream = new MemoryStream();
            output.Save(stream, ImageFormat.Png);
            return (Convert.ToBase64String(stream.ToArray()), output.Width, output.Height, hash, rect);
        }
        finally
        {
            resized?.Dispose();
        }
    }

    internal static FrameDiff Compare(FrameSnapshot? before, FrameSnapshot? after)
    {
        string titleBefore = before?.Title ?? "";
        string titleAfter = after?.Title ?? "";
        bool titleChanged = !string.Equals(titleBefore, titleAfter, StringComparison.Ordinal);
        if (before == null || after == null)
        {
            return new FrameDiff(titleChanged, 0, titleChanged, titleBefore, titleAfter,
                before?.Hash ?? "", after?.Hash ?? "");
        }
        double diffPercent = ComputeDiffPercent(before.Sample, after.Sample);
        bool changed = titleChanged || diffPercent >= 0.06;
        return new FrameDiff(changed, Math.Round(diffPercent, 2), titleChanged, titleBefore, titleAfter,
            before.Hash, after.Hash);
    }

    internal static double ComputeDiffPercent(byte[] before, byte[] after)
    {
        int pixels = Math.Min(before.Length, after.Length) / 3;
        if (pixels == 0) return 0;
        int changed = 0;
        for (int i = 0; i < pixels; i++)
        {
            int offset = i * 3;
            int dr = Math.Abs(before[offset] - after[offset]);
            int dg = Math.Abs(before[offset + 1] - after[offset + 1]);
            int db = Math.Abs(before[offset + 2] - after[offset + 2]);
            if (dr + dg + db >= ChannelDeltaThreshold) changed++;
        }
        return changed * 100.0 / pixels;
    }

    private static byte[] SampleBitmap(Bitmap source, int width, int height)
    {
        using var scaled = new Bitmap(width, height, PixelFormat.Format24bppRgb);
        using (var g = Graphics.FromImage(scaled))
        {
            g.InterpolationMode = InterpolationMode.Bilinear;
            g.DrawImage(source, 0, 0, width, height);
        }
        var sample = new byte[width * height * 3];
        var data = scaled.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            for (int y = 0; y < height; y++)
            {
                System.Runtime.InteropServices.Marshal.Copy(
                    IntPtr.Add(data.Scan0, y * data.Stride), sample, y * width * 3, width * 3);
            }
        }
        finally
        {
            scaled.UnlockBits(data);
        }
        return sample;
    }
}
