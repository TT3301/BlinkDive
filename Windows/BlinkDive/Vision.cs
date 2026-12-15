using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Bitmap = System.Drawing.Bitmap;

namespace BlinkDive;

internal static class Vision
{
    private sealed record Frame(Rect Bounds, byte[] Pixels)
    {
        public int Width => (int)Bounds.Width;
        public int Height => (int)Bounds.Height;
    }

    private static Frame Capture(FrontWindow window)
    {
        window.RequireFront();
        var screen = System.Windows.Forms.SystemInformation.VirtualScreen;
        Rect rect = Rect.Intersect(window.Bounds, new Rect(screen.X, screen.Y, screen.Width, screen.Height));
        if (rect.IsEmpty || rect.Width * rect.Height > 32_000_000)
            throw new InvalidOperationException("Resize the window and try again.");
        using var bitmap = new Bitmap((int)rect.Width, (int)rect.Height, PixelFormat.Format32bppArgb);
        using (var graphics = System.Drawing.Graphics.FromImage(bitmap))
            graphics.CopyFromScreen((int)rect.X, (int)rect.Y, 0, 0, bitmap.Size);
        window.RequireFront();
        var pixels = new byte[bitmap.Width * bitmap.Height * 4];
        var data = bitmap.LockBits(new System.Drawing.Rectangle(0, 0, bitmap.Width, bitmap.Height),
            ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try { Marshal.Copy(data.Scan0, pixels, 0, pixels.Length); }
        finally { bitmap.UnlockBits(data); }
        return new Frame(rect, pixels);
    }

    public static Task<List<Target>> WordsAsync(FrontWindow window, CancellationToken token) =>
        Task.Run(async () =>
        {
            var result = new List<Target>();
            var engine = OcrEngine.TryCreateFromUserProfileLanguages();
            if (engine == null) return result;
            var frame = Capture(window);
            if (Math.Max(frame.Width, frame.Height) > OcrEngine.MaxImageDimension) return result;
            using var bitmap = SoftwareBitmap.CreateCopyFromBuffer(frame.Pixels.AsBuffer(),
                BitmapPixelFormat.Bgra8, frame.Width, frame.Height, BitmapAlphaMode.Ignore);
            var lines = await engine.RecognizeAsync(bitmap).AsTask(token);
            foreach (var line in lines.Lines)
            {
                if (line.Words.Count == 0 || line.Text.Length > 120) continue;
                var rect = Rect.Empty;
                foreach (var word in line.Words)
                {
                    var box = word.BoundingRect;
                    rect.Union(new Rect(frame.Bounds.X + box.X, frame.Bounds.Y + box.Y, box.Width, box.Height));
                }
                var target = new Target(line.Text.Trim(), rect, "OCR");
                if (window.Visible(target.Center)) result.Add(target);
            }
            return result;
        }, token);

    public static bool IsSquare(string name) => name.ToLowerInvariant() is "blue square" or "green square" or "red square";

    public static Task<List<Target>> SquaresAsync(FrontWindow window, string name, CancellationToken token) =>
        Task.Run(() =>
        {
            var frame = Capture(window);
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
            int left = width, right = 0, top = i / stride - 1, bottom = 0, count = 0;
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
            int w = right - left + 1, h = bottom - top + 1;
            if (Math.Min(w, h) >= 12 && Math.Abs(w - h) <= Math.Max(2, w * 0.12) && count >= w * h * 0.85)
                yield return new Target(name, new Rect(bounds.X + left, bounds.Y + top, w, h), "Square");
        }
    }
}
