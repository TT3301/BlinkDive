using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using PixelFormat = System.Drawing.Imaging.PixelFormat;

namespace BlinkDive;

internal sealed record IndexedElement(int Index, Target Target)
{
    public string Role => Target.Role;
    public string Name => Target.Name;
    public Rect Box => Target.Box;
}

/// <summary>
/// Assigns snapshot-scoped #1..#N IDs to actionable UIA and OCR targets and
/// renders a crisp Set-of-Mark screenshot so a vision model can select exact
/// elements without coordinate drift.
/// </summary>
internal sealed class ElementSnapshot
{
    private readonly long windowHwnd;
    private readonly string frameHash;
    private readonly Dictionary<int, IndexedElement> byIndex;

    public IReadOnlyList<IndexedElement> Elements { get; }
    public long WindowHwnd => windowHwnd;
    public string FrameHash => frameHash;
    public Rect CaptureRect { get; }
    public DateTimeOffset CreatedAt { get; } = DateTimeOffset.UtcNow;

    internal ElementSnapshot(long windowHwnd, string frameHash, IReadOnlyList<IndexedElement> elements, Rect? captureRect = null)
    {
        this.windowHwnd = windowHwnd;
        this.frameHash = frameHash;
        Elements = elements;
        CaptureRect = captureRect ?? Rect.Empty;
        byIndex = elements.ToDictionary(e => e.Index);
    }

    internal Target? Resolve(int index, long currentHwnd, int maxAgeSeconds = 60)
    {
        if (currentHwnd != windowHwnd)
            throw new InvalidOperationException("Element IDs belong to a previous window. Call observe_window again.");
        if ((DateTimeOffset.UtcNow - CreatedAt).TotalSeconds > maxAgeSeconds)
            throw new InvalidOperationException("Element snapshot expired. Call observe_window again.");
        return byIndex.TryGetValue(index, out var item) ? item.Target : null;
    }

    internal static ElementSnapshot Build(long windowHwnd, string frameHash, IEnumerable<Target> rawTargets, int maxElements = 120, Rect? captureRect = null)
    {
        var primary = new List<Target>();
        var chrome = new List<Target>();
        var secondary = new List<Target>();
        foreach (var target in rawTargets)
        {
            if (target.Box.Width < 4 || target.Box.Height < 4) continue;
            if (string.IsNullOrWhiteSpace(target.Name)) continue;
            if (target.Role is "Button" or "Hyperlink" or "TabItem" or "CheckBox" or "RadioButton" or
                "Edit" or "MenuItem" or "ComboBox" or "SplitButton" or "ListItem" or "TreeItem" or "Image")
            {
                // Keep browser/window chrome lower priority than page content controls when the cap is tight.
                bool likelyChrome = target.Role == "TabItem" && target.Box.Top < 56 ||
                                    target.Name.Equals("Close", StringComparison.OrdinalIgnoreCase) && target.Box.Width <= 28 && target.Box.Height <= 28;
                if (likelyChrome) chrome.Add(target);
                else primary.Add(target);
            }
            else if ((target.Role == "OCR" && target.Name.Length <= 80) ||
                     (target.Role == "Text" && target.Name.Length <= 4096))
            {
                secondary.Add(target);
            }
        }

        // Deduplicate closely overlapping items, prioritizing page-level actionable nodes > chrome > OCR/text captions.
        var picked = new List<Target>();
        foreach (var candidate in primary.Concat(secondary.Where(t => t.Role == "Text")).Concat(chrome).Concat(secondary.Where(t => t.Role != "Text")))
        {
            if (picked.Count >= maxElements) break;
            bool duplicatesExisting = picked.Any(existing =>
                existing.Box.Contains(candidate.Center) &&
                Math.Abs(existing.Box.Width - candidate.Box.Width) <= 10 &&
                Math.Abs(existing.Box.Height - candidate.Box.Height) <= 10);
            if (!duplicatesExisting) picked.Add(candidate);
        }

        var indexed = picked.Select((target, i) => new IndexedElement(i + 1, target)).ToList();
        return new ElementSnapshot(windowHwnd, frameHash, indexed, captureRect);
    }
}

internal static class SetOfMark
{
    private static readonly Color[] Palette =
    [
        Color.FromArgb(230, 0, 118, 92),
        Color.FromArgb(230, 32, 92, 196),
        Color.FromArgb(230, 176, 66, 20),
        Color.FromArgb(230, 118, 46, 168),
    ];

    internal static (string Base64Png, int Width, int Height, string Hash, Rect CaptureRect)? CaptureAnnotatedPngBase64(
        FrontWindow window, ElementSnapshot snapshot, int maxWidth = 1600)
    {
        var live = window.Refresh() ?? window;
        Rect rect = ScreenVerify.VisibleRectFor(live);
        if (rect.IsEmpty || rect.Width * rect.Height > 32_000_000)
            return null;

        int clampedMax = Math.Clamp(maxWidth, 640, 2560);
        using var full = new Bitmap((int)Math.Round(rect.Width), (int)Math.Round(rect.Height), PixelFormat.Format32bppArgb);
        try
        {
            using var captureGraphics = Graphics.FromImage(full);
            captureGraphics.CopyFromScreen((int)Math.Round(rect.X), (int)Math.Round(rect.Y), 0, 0, full.Size);
        }
        catch (System.ComponentModel.Win32Exception) { return null; }
        catch (System.Runtime.InteropServices.ExternalException) { return null; }

        string hash = ScreenVerify.HashBitmap(full);
        double scale = Math.Min(1.0, clampedMax / (double)Math.Max(full.Width, full.Height));
        int outW = Math.Max(1, (int)Math.Round(full.Width * scale));
        int outH = Math.Max(1, (int)Math.Round(full.Height * scale));

        using var canvas = new Bitmap(outW, outH, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(canvas))
        {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            g.DrawImage(full, 0, 0, outW, outH);
            DrawMarks(g, snapshot.Elements, rect, scale, outW, outH);
        }

        using var stream = new MemoryStream();
        canvas.Save(stream, ImageFormat.Png);
        return (Convert.ToBase64String(stream.ToArray()), outW, outH, hash, rect);
    }

    internal static void DrawMarks(
        Graphics g, IReadOnlyList<IndexedElement> elements, Rect windowBounds, double scale, int canvasW, int canvasH)
    {
        using var font = new Font("Segoe UI", 9.5f, System.Drawing.FontStyle.Bold, GraphicsUnit.Point);
        using var textBrush = new SolidBrush(Color.White);
        var placedBadges = new List<RectangleF>();

        foreach (var item in elements)
        {
            float x = (float)((item.Box.X - windowBounds.X) * scale);
            float y = (float)((item.Box.Y - windowBounds.Y) * scale);
            float w = (float)(item.Box.Width * scale);
            float h = (float)(item.Box.Height * scale);
            if (w < 3 || h < 3 || x + w < 0 || y + h < 0 || x > canvasW || y > canvasH) continue;

            var color = Palette[(item.Index - 1) % Palette.Length];
            using var pen = new Pen(color, 1.8f);
            g.DrawRectangle(pen, x, y, w, h);

            string badgeText = $"#{item.Index}";
            var measured = g.MeasureString(badgeText, font);
            float bw = Math.Max(20f, measured.Width + 4f);
            float bh = Math.Max(15f, measured.Height);

            bool smallTarget = w <= 46f && h <= 46f;
            float bx = Math.Clamp(x, 1f, Math.Max(1f, canvasW - bw - 1f));
            // For small controls (e.g. color swatches), keep the badge strictly OUTSIDE the box so interior color remains visible.
            float by = y - bh - (smallTarget ? 2f : 0f) >= 1f
                ? y - bh - (smallTarget ? 2f : 0f)
                : (smallTarget && y + h + 2f + bh <= canvasH - 1f
                    ? y + h + 2f
                    : Math.Clamp(y, 1f, Math.Max(1f, canvasH - bh - 1f)));
            var badgeRect = new RectangleF(bx, by, bw, bh);
            if (placedBadges.Any(existing => existing.IntersectsWith(badgeRect)))
            {
                float belowY = Math.Clamp(y + h + 2f, 1f, Math.Max(1f, canvasH - bh - 1f));
                float rightX = Math.Clamp(x + w + 2f, 1f, Math.Max(1f, canvasW - bw - 1f));
                var belowRect = new RectangleF(bx, belowY, bw, bh);
                var rightRect = new RectangleF(rightX, Math.Clamp(y, 1f, Math.Max(1f, canvasH - bh - 1f)), bw, bh);
                if (!placedBadges.Any(existing => existing.IntersectsWith(belowRect)))
                    badgeRect = belowRect;
                else if (!placedBadges.Any(existing => existing.IntersectsWith(rightRect)))
                    badgeRect = rightRect;
                else
                    badgeRect = new RectangleF(bx, Math.Clamp(y + h - bh, 1f, Math.Max(1f, canvasH - bh - 1f)), bw, bh);
            }
            placedBadges.Add(badgeRect);

            using var bgBrush = new SolidBrush(color);
            g.FillRectangle(bgBrush, badgeRect);
            g.DrawString(badgeText, font, textBrush, badgeRect.X + 2f, badgeRect.Y);
        }
    }
}
