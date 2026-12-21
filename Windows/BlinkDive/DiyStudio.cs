using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

namespace BlinkDive;

internal static class AppUiLocale
{
    /// 0 = Auto (System), 1 = English, 2 = 繁體中文, 3 = 简体中文
    public static int Resolve(int index)
    {
        if (index is >= 1 and <= 3) return index;
        var name = CultureInfo.CurrentUICulture.Name.ToLowerInvariant();
        if (name.StartsWith("zh"))
        {
            if (name.Contains("hant") || name.Contains("tw") || name.Contains("hk") || name.Contains("mo"))
                return 2;
            return 3;
        }
        return 1;
    }

    public static string T(int index, string en, string zhHant, string zhHans) => Resolve(index) switch
    {
        2 => zhHant,
        3 => zhHans,
        _ => en
    };
}

internal static class IconColorPalette
{
    public sealed record Swatch(string Name, Color Color, bool UsesDarkGlyph);

    public static readonly Swatch[] Swatches =
    [
        new("Obsidian", Color.FromRgb(11, 12, 16), false),
        new("Polar White", Color.FromRgb(244, 244, 247), true),
        new("Holiday Red", Color.FromRgb(220, 38, 38), false),
        new("Pine Green", Color.FromRgb(21, 128, 61), false),
        new("Arctic Blue", Color.FromRgb(2, 132, 199), false),
        new("Champagne Gold", Color.FromRgb(217, 119, 6), false)
    ];

    public static Swatch Get(int index) => Swatches[Math.Clamp(index, 0, Swatches.Length - 1)];

    public static SolidColorBrush GetBrush(int index)
    {
        var brush = new SolidColorBrush(Get(index).Color);
        brush.Freeze();
        return brush;
    }

    /// Generates a crisp colored 32×32 System.Drawing.Icon badge when user picks a color swatch.
    public static System.Drawing.Icon? TryCreateTintedTrayIcon(int colorIndex)
    {
        if (colorIndex == 0) return null; // Default obsidian uses bundled BlinkDive.ico
        try
        {
            var sw = Get(colorIndex);
            using var bmp = new System.Drawing.Bitmap(32, 32, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
            using (var g = System.Drawing.Graphics.FromImage(bmp))
            {
                g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                g.Clear(System.Drawing.Color.Transparent);
                using var bgBrush = new System.Drawing.SolidBrush(
                    System.Drawing.Color.FromArgb(255, sw.Color.R, sw.Color.G, sw.Color.B));
                g.FillEllipse(bgBrush, 1, 1, 30, 30);

                // Overlay crisp white/dark bird glyph from embedded BirdMark.png
                var res = Application.GetResourceStream(new Uri("/BlinkDive;component/BirdMark.png", UriKind.Relative));
                if (res != null)
                {
                    using var stream = res.Stream;
                    using var mark = new System.Drawing.Bitmap(stream);
                    if (sw.UsesDarkGlyph)
                    {
                        using var ia = new System.Drawing.Imaging.ImageAttributes();
                        ia.SetColorMatrix(new System.Drawing.Imaging.ColorMatrix(
                        [
                            [0f, 0f, 0f, 0f, 0f],
                            [0f, 0f, 0f, 0f, 0f],
                            [0f, 0f, 0f, 0f, 0f],
                            [0f, 0f, 0f, 1f, 0f],
                            [0.06f, 0.06f, 0.08f, 0f, 1f]
                        ]));
                        g.DrawImage(mark, new System.Drawing.Rectangle(6, 6, 20, 20), 0, 0, mark.Width, mark.Height, System.Drawing.GraphicsUnit.Pixel, ia);
                    }
                    else
                    {
                        g.DrawImage(mark, new System.Drawing.Rectangle(6, 6, 20, 20));
                    }
                }
            }
            nint hIcon = bmp.GetHicon();
            try
            {
                using var temp = System.Drawing.Icon.FromHandle(hIcon);
                return (System.Drawing.Icon)temp.Clone();
            }
            finally
            {
                DestroyIconNative(hIcon);
            }
        }
        catch (Exception)
        {
            return null;
        }
    }

    [System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "DestroyIcon")]
    private static extern bool DestroyIconNative(nint hIcon);
}

internal static class BarTopperFactory
{
    public static string CustomStickerPath
    {
        get
        {
            string dir = System.IO.Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "BlinkDive");
            Directory.CreateDirectory(dir);
            return System.IO.Path.Combine(dir, "custom_bar_sticker.png");
        }
    }

    /// 0 = None, 1 = Snowman, 2 = Santa Hat, 3 = Pine Tree, 4 = Custom DIY Drawing
    public static UIElement? Build(int style, double scale = 1.0) => style switch
    {
        1 => BuildSnowman(scale),
        2 => BuildSantaHat(scale),
        3 => BuildPineTree(scale),
        4 => BuildCustomSticker(scale) ?? BuildSnowman(scale * 0.9),
        _ => null
    };

    public static BitmapImage? LoadCustomStickerBitmap()
    {
        try
        {
            string path = CustomStickerPath;
            if (!File.Exists(path)) return null;
            byte[] bytes = File.ReadAllBytes(path);
            using var ms = new MemoryStream(bytes);
            var img = new BitmapImage();
            img.BeginInit();
            img.CacheOption = BitmapCacheOption.OnLoad;
            img.StreamSource = ms;
            img.EndInit();
            img.Freeze();
            return img;
        }
        catch (Exception)
        {
            return null;
        }
    }

    public static void SaveCanvasToPng(Canvas canvas, string destinationPath)
    {
        int width = Math.Max(1, (int)Math.Ceiling(canvas.ActualWidth > 0 ? canvas.ActualWidth : canvas.Width));
        int height = Math.Max(1, (int)Math.Ceiling(canvas.ActualHeight > 0 ? canvas.ActualHeight : canvas.Height));
        canvas.Measure(new Size(width, height));
        canvas.Arrange(new Rect(0, 0, width, height));
        var rtb = new RenderTargetBitmap(width * 2, height * 2, 192, 192, PixelFormats.Pbgra32);
        rtb.Render(canvas);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(rtb));
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(destinationPath)!);
        using var fs = new FileStream(destinationPath, FileMode.Create, FileAccess.Write, FileShare.None);
        encoder.Save(fs);
    }

    public static void ImportImageAsSticker(string sourcePath, string destinationPath)
    {
        byte[] bytes = File.ReadAllBytes(sourcePath);
        using var ms = new MemoryStream(bytes);
        var src = new BitmapImage();
        src.BeginInit();
        src.CacheOption = BitmapCacheOption.OnLoad;
        src.DecodePixelHeight = 160;
        src.StreamSource = ms;
        src.EndInit();
        src.Freeze();
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(src));
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(destinationPath)!);
        using var fs = new FileStream(destinationPath, FileMode.Create, FileAccess.Write, FileShare.None);
        encoder.Save(fs);
    }

    private static UIElement? BuildCustomSticker(double scale)
    {
        var bmp = LoadCustomStickerBitmap();
        if (bmp == null) return null;
        return new Image
        {
            Source = bmp,
            MaxWidth = 112 * scale,
            MaxHeight = 46 * scale,
            Stretch = Stretch.Uniform,
            IsHitTestVisible = false,
            Effect = new DropShadowEffect { BlurRadius = 6, ShadowDepth = 2, Opacity = 0.28, Color = Colors.Black }
        };
    }

    private static UIElement BuildSnowman(double scale)
    {
        var c = new Canvas
        {
            Width = 44,
            Height = 42,
            IsHitTestVisible = false,
            LayoutTransform = new ScaleTransform(scale, scale),
            Effect = new DropShadowEffect { BlurRadius = 6, ShadowDepth = 2, Opacity = 0.28, Color = Colors.Black }
        };
        var subtleStroke = new SolidColorBrush(Color.FromArgb(40, 0, 0, 0));
        var red = new SolidColorBrush(Color.FromRgb(220, 38, 38));
        var darkRed = new SolidColorBrush(Color.FromRgb(185, 28, 28));
        var charcoal = new SolidColorBrush(Color.FromRgb(26, 28, 34));
        var rosy = new SolidColorBrush(Color.FromArgb(115, 244, 114, 182));

        // Lower body snowball
        AddShape(c, new Ellipse { Width = 26, Height = 21, Fill = Brushes.White, Stroke = subtleStroke, StrokeThickness = 1 }, 9, 21);
        // Charcoal buttons
        AddShape(c, new Ellipse { Width = 3.6, Height = 3.6, Fill = charcoal }, 20.2, 28.5);
        AddShape(c, new Ellipse { Width = 3.6, Height = 3.6, Fill = charcoal }, 20.2, 33.8);
        // Head snowball
        AddShape(c, new Ellipse { Width = 19, Height = 16, Fill = Brushes.White, Stroke = subtleStroke, StrokeThickness = 1 }, 12.5, 9.5);
        // Scarf wrap + tail
        AddShape(c, new Rectangle { Width = 18.5, Height = 4.6, RadiusX = 2.3, RadiusY = 2.3, Fill = red }, 12.8, 21.5);
        AddShape(c, new Rectangle { Width = 4.6, Height = 9.5, RadiusX = 2, RadiusY = 2, Fill = darkRed }, 25.5, 23.5);
        // Eyes
        AddShape(c, new Ellipse { Width = 3.0, Height = 3.0, Fill = Brushes.Black }, 17.8, 14.5);
        AddShape(c, new Ellipse { Width = 3.0, Height = 3.0, Fill = Brushes.Black }, 23.2, 14.5);
        // Rosy cheeks
        AddShape(c, new Ellipse { Width = 4.0, Height = 2.6, Fill = rosy }, 15.2, 17.2);
        AddShape(c, new Ellipse { Width = 4.0, Height = 2.6, Fill = rosy }, 24.8, 17.2);
        // Carrot nose
        var nose = new Polygon
        {
            Fill = Brushes.Orange,
            Points = [new Point(22, 16.2), new Point(29.2, 17.8), new Point(22, 18.8)]
        };
        c.Children.Add(nose);
        // Top hat + red ribbon
        AddShape(c, new Rectangle { Width = 14, Height = 8, RadiusX = 2.5, RadiusY = 2.5, Fill = charcoal }, 15, 1.5);
        AddShape(c, new Rectangle { Width = 14, Height = 2.0, Fill = red }, 15, 6.8);
        AddShape(c, new Rectangle { Width = 21, Height = 2.8, RadiusX = 1.4, RadiusY = 1.4, Fill = charcoal }, 11.5, 8.6);
        return c;
    }

    private static UIElement BuildSantaHat(double scale)
    {
        var c = new Canvas
        {
            Width = 42,
            Height = 34,
            IsHitTestVisible = false,
            LayoutTransform = new ScaleTransform(scale, scale),
            Effect = new DropShadowEffect { BlurRadius = 6, ShadowDepth = 2, Opacity = 0.28, Color = Colors.Black }
        };
        var red = new SolidColorBrush(Color.FromRgb(220, 38, 38));
        var subtleStroke = new SolidColorBrush(Color.FromArgb(35, 0, 0, 0));
        var cap = new Polygon
        {
            Fill = red,
            Points = [new Point(5, 26), new Point(15, 5), new Point(29, 4), new Point(37, 15), new Point(31, 26)]
        };
        c.Children.Add(cap);
        AddShape(c, new Rectangle { Width = 31, Height = 8, RadiusX = 4, RadiusY = 4, Fill = Brushes.White, Stroke = subtleStroke, StrokeThickness = 1 }, 2.5, 23.5);
        AddShape(c, new Ellipse { Width = 8.5, Height = 8.5, Fill = Brushes.White, Stroke = subtleStroke, StrokeThickness = 0.9 }, 32, 12);
        return c;
    }

    private static UIElement BuildPineTree(double scale)
    {
        var c = new Canvas
        {
            Width = 40,
            Height = 42,
            IsHitTestVisible = false,
            LayoutTransform = new ScaleTransform(scale, scale),
            Effect = new DropShadowEffect { BlurRadius = 6, ShadowDepth = 2, Opacity = 0.28, Color = Colors.Black }
        };
        var green = new SolidColorBrush(Color.FromRgb(22, 138, 68));
        var trunk = new SolidColorBrush(Color.FromRgb(120, 72, 40));
        AddShape(c, new Rectangle { Width = 7, Height = 8, RadiusX = 1.5, RadiusY = 1.5, Fill = trunk }, 16.5, 34);
        c.Children.Add(new Polygon { Fill = green, Points = [new Point(20, 19), new Point(37, 36), new Point(3, 36)] });
        c.Children.Add(new Polygon { Fill = green, Points = [new Point(20, 12), new Point(34, 28), new Point(6, 28)] });
        c.Children.Add(new Polygon { Fill = green, Points = [new Point(20, 6), new Point(30, 19), new Point(10, 19)] });
        AddShape(c, new Ellipse { Width = 4.5, Height = 4.5, Fill = new SolidColorBrush(Color.FromRgb(239, 68, 68)) }, 16, 23);
        AddShape(c, new Ellipse { Width = 4.5, Height = 4.5, Fill = new SolidColorBrush(Color.FromRgb(250, 204, 21)) }, 24, 30);
        AddShape(c, new Ellipse { Width = 4.5, Height = 4.5, Fill = new SolidColorBrush(Color.FromRgb(56, 189, 248)) }, 14, 31.5);
        AddShape(c, new Ellipse { Width = 8, Height = 8, Fill = new SolidColorBrush(Color.FromRgb(250, 204, 21)) }, 16, 2);
        return c;
    }

    private static void AddShape(Canvas canvas, UIElement element, double left, double top)
    {
        Canvas.SetLeft(element, left);
        Canvas.SetTop(element, top);
        canvas.Children.Add(element);
    }
}
