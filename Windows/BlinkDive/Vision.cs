using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Bitmap = System.Drawing.Bitmap;
using PixelFormat = System.Drawing.Imaging.PixelFormat;

namespace BlinkDive;

internal static class Vision
{
    internal sealed record Frame(Rect Bounds, byte[] Pixels)
    {
        public int Width => (int)Bounds.Width;
        public int Height => (int)Bounds.Height;
    }

    internal static Frame Capture(FrontWindow window, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        window.RequireFront();
        var screen = System.Windows.Forms.SystemInformation.VirtualScreen;
        Rect rect = Rect.Intersect(window.Bounds, new Rect(screen.X, screen.Y, screen.Width, screen.Height));
        if (rect.IsEmpty || rect.Width * rect.Height > 32_000_000)
            throw new InvalidOperationException("Resize the window and try again.");
        using var bitmap = new Bitmap((int)rect.Width, (int)rect.Height, PixelFormat.Format32bppArgb);
        using (var graphics = System.Drawing.Graphics.FromImage(bitmap))
            graphics.CopyFromScreen((int)rect.X, (int)rect.Y, 0, 0, bitmap.Size);
        token.ThrowIfCancellationRequested();
        window.RequireFront();
        var pixels = new byte[bitmap.Width * bitmap.Height * 4];
        var data = bitmap.LockBits(new System.Drawing.Rectangle(0, 0, bitmap.Width, bitmap.Height),
            ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try { Marshal.Copy(data.Scan0, pixels, 0, pixels.Length); }
        finally { bitmap.UnlockBits(data); }
        return new Frame(rect, pixels);
    }

    public static Task<List<Target>> WordsAsync(FrontWindow window, Command command, CancellationToken token) =>
        Task.Run(async () =>
        {
            var labels = await ReadAsync(Capture(window, token), command, token);
            return labels.Where(t => window.Visible(t.Center)).ToList();
        }, token);

    internal static async Task<List<Target>> ReadAsync(Frame frame, Command command, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        var hint = FindHint.For(command);
        var labels = await RecognizeAsync(frame, token);
        if (hint == null || labels.Any(t => Target.Key(t.Name) == Target.Key(command.Text))) return labels;

        // Tiny letters often lose a stroke. Retry a small image at double resolution
        // only when the requested caption was absent, keeping the original geometry.
        if (hint.Shape == null && Math.Max(frame.Width, frame.Height) <= 800 &&
            labels.Any(t => t.Box.Height < 14) && !labels.Any(hint.Accepts))
        {
            var enlarged = await RecognizeAsync(frame, token, scale: 2);
            if (enlarged.Any(hint.Accepts)) return enlarged;
        }
        if (hint.Shape != null)
        {
            var boxes = VisualHints.Locate(frame, labels, hint, token).ToList();
            foreach (var box in boxes) labels.Add(new Target(hint.Label, box, "Visual"));
        }
        return labels;
    }

    private static async Task<List<Target>> RecognizeAsync(Frame frame, CancellationToken token, int scale = 1)
    {
        var result = new List<Target>();
        var engine = OcrEngine.TryCreateFromUserProfileLanguages();
        if (engine == null)
        {
            var fallback = OcrEngine.AvailableRecognizerLanguages.FirstOrDefault(lang =>
                lang.LanguageTag.StartsWith("zh", StringComparison.OrdinalIgnoreCase))
                ?? OcrEngine.AvailableRecognizerLanguages.FirstOrDefault();
            if (fallback != null) engine = OcrEngine.TryCreateFromLanguage(fallback);
        }
        if (engine == null) return result;
        if (Math.Max(frame.Width, frame.Height) * scale > OcrEngine.MaxImageDimension) return result;
        var pixels = frame.Pixels;
        if (scale > 1)
        {
            var source = BitmapSource.Create(frame.Width, frame.Height, 96, 96,
                PixelFormats.Bgr32, null, pixels, frame.Width * 4);
            var resized = new TransformedBitmap(source, new ScaleTransform(scale, scale));
            pixels = new byte[resized.PixelWidth * resized.PixelHeight * 4];
            resized.CopyPixels(pixels, resized.PixelWidth * 4, 0);
        }
        using var bitmap = SoftwareBitmap.CreateCopyFromBuffer(pixels.AsBuffer(),
            BitmapPixelFormat.Bgra8, frame.Width * scale, frame.Height * scale, BitmapAlphaMode.Ignore);
        var lines = await engine.RecognizeAsync(bitmap).AsTask(token);
        foreach (var line in lines.Lines)
        {
            if (line.Words.Count == 0 || line.Text.Length > 120) continue;
            var rect = Rect.Empty;
            foreach (var word in line.Words)
            {
                var box = word.BoundingRect;
                rect.Union(new Rect(frame.Bounds.X + box.X / scale, frame.Bounds.Y + box.Y / scale,
                    box.Width / scale, box.Height / scale));
            }
            var target = new Target(line.Text.Trim(), rect, "OCR");
            result.Add(target);
        }
        return result;
    }

    public static bool IsSquare(string name) => name.ToLowerInvariant() is "blue square" or "green square" or "red square";

    public static Task<List<Target>> SquaresAsync(FrontWindow window, string name, CancellationToken token) =>
        Task.Run(() =>
        {
            var frame = Capture(window, token);
            return Detect(frame.Pixels, frame.Bounds, name, token).Where(t => window.Visible(t.Center)).ToList();
        }, token);

    internal static IEnumerable<Target> Detect(byte[] pixels, Rect bounds, string name, CancellationToken token)
    {
        int width = (int)bounds.Width, height = (int)bounds.Height;
        int channel = char.ToLowerInvariant(name[0]) switch { 'b' => 0, 'g' => 1, _ => 2 };
        int stride = width + 2;
        var mask = new bool[stride * (height + 2)];
        for (int y = 0; y < height; y++)
        {
            token.ThrowIfCancellationRequested();
            for (int x = 0; x < width; x++)
            {
                int offset = 4 * (width * y + x);
                int peak = pixels[offset + channel];
                if (peak >= 145 && peak >= pixels[offset + (channel + 1) % 3] + 48 &&
                    peak >= pixels[offset + (channel + 2) % 3] + 48)
                    mask[(y + 1) * stride + x + 1] = true;
            }
        }

        foreach (var (box, count) in Components(mask, stride, token))
        {
            if (Math.Min(box.Width, box.Height) >= 12 && Math.Abs(box.Width - box.Height) <= Math.Max(2, box.Width * 0.12) &&
                count >= box.Width * box.Height * 0.85)
            {
                var screenBox = box;
                screenBox.Offset(bounds.X, bounds.Y);
                yield return new Target(name, screenBox, "Square");
            }
        }
    }

    // Four-connected regions in a mask padded by one clear pixel on each side.
    internal static IEnumerable<(Rect Box, int Count)> Components(bool[] mask, int stride, CancellationToken token)
    {
        var stack = new Stack<int>();
        void Visit(int pixel)
        {
            if (!mask[pixel]) return;
            mask[pixel] = false;
            stack.Push(pixel);
        }
        for (int i = stride; i < mask.Length; i++)
        {
            if (!mask[i]) continue;
            Visit(i);
            int left = stride, right = 0, top = i / stride - 1, bottom = 0, count = 0;
            while (stack.TryPop(out int p))
            {
                if ((count++ & 4095) == 0) token.ThrowIfCancellationRequested();
                left = Math.Min(left, p % stride - 1);
                right = Math.Max(right, p % stride - 1);
                bottom = Math.Max(bottom, p / stride - 1);
                Visit(p - 1);
                Visit(p + 1);
                Visit(p - stride);
                Visit(p + stride);
            }
            yield return (new Rect(left, top, right - left + 1, bottom - top + 1), count);
        }
    }
}
