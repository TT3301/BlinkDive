using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace BlinkDive;

/// <summary>
/// Lightweight, non-interactive Christmas snowfall overlay with a soft wavy snowdrift
/// along the bottom edge — cozy Antigravity-style winter atmosphere on dark obsidian UI.
/// </summary>
internal sealed class SnowOverlay : Grid
{
    private const int FlakeCount = 24;
    private readonly Canvas canvas = new() { IsHitTestVisible = false, ClipToBounds = true };
    private readonly System.Windows.Shapes.Path driftPath = new()
    {
        IsHitTestVisible = false,
        VerticalAlignment = VerticalAlignment.Bottom,
        HorizontalAlignment = HorizontalAlignment.Stretch,
        Fill = new SolidColorBrush(Color.FromArgb(205, 226, 234, 245))
    };
    private readonly DispatcherTimer timer;
    private readonly Random rng = new();
    private readonly Flake[] flakes = new Flake[FlakeCount];
    private double elapsed;
    private double driftHeight = 13;
    private bool initialized;

    private sealed class Flake
    {
        public required Ellipse Dot;
        public double X;
        public double Y;
        public double SpeedY;
        public double SwayAmp;
        public double SwaySpeed;
        public double Phase;
        public double Size;
    }

    public SnowOverlay()
    {
        IsHitTestVisible = false;
        ClipToBounds = true;
        Visibility = Visibility.Collapsed;
        Children.Add(canvas);
        Children.Add(driftPath);

        timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(50) }; // calm 20 fps, near-zero CPU
        timer.Tick += OnTick;
        SizeChanged += (_, _) =>
        {
            if (IsEnabledSnow)
            {
                if (!initialized && ActualWidth > 10 && ActualHeight > 10) SeedFlakes();
                UpdateDrift();
            }
        };
        Unloaded += (_, _) => timer.Stop();
    }

    private bool isEnabledSnow;
    public bool IsEnabledSnow
    {
        get => isEnabledSnow;
        set
        {
            isEnabledSnow = value;
            Visibility = value ? Visibility.Visible : Visibility.Collapsed;
            if (value)
            {
                driftHeight = 12;
                if (ActualWidth > 10 && ActualHeight > 10)
                {
                    if (!initialized) SeedFlakes();
                    UpdateDrift();
                }
                if (SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast)
                    timer.Start();
            }
            else
            {
                timer.Stop();
            }
        }
    }

    private void SeedFlakes()
    {
        canvas.Children.Clear();
        double w = Math.Max(200, ActualWidth);
        double h = Math.Max(160, ActualHeight);
        for (int i = 0; i < FlakeCount; i++)
        {
            double size = 1.6 + rng.NextDouble() * 2.6;
            byte alpha = (byte)(95 + rng.Next(145));
            var dot = new Ellipse
            {
                Width = size,
                Height = size,
                Fill = new SolidColorBrush(Color.FromArgb(alpha, 240, 245, 255)),
                IsHitTestVisible = false
            };
            var flake = new Flake
            {
                Dot = dot,
                X = rng.NextDouble() * w,
                Y = rng.NextDouble() * h,
                SpeedY = 18 + rng.NextDouble() * 26,
                SwayAmp = 6 + rng.NextDouble() * 14,
                SwaySpeed = 0.6 + rng.NextDouble() * 1.1,
                Phase = rng.NextDouble() * Math.PI * 2,
                Size = size
            };
            flakes[i] = flake;
            Canvas.SetLeft(dot, flake.X);
            Canvas.SetTop(dot, flake.Y);
            canvas.Children.Add(dot);
        }
        initialized = true;
    }

    private void OnTick(object? sender, EventArgs e)
    {
        if (!isEnabledSnow || ActualWidth < 10 || ActualHeight < 10) return;
        if (!initialized) SeedFlakes();

        double dt = 0.05;
        elapsed += dt;
        double w = ActualWidth;
        double h = ActualHeight;

        for (int i = 0; i < FlakeCount; i++)
        {
            var f = flakes[i];
            if (f == null) continue;
            f.Y += f.SpeedY * dt;
            double drawX = f.X + Math.Sin(elapsed * f.SwaySpeed + f.Phase) * f.SwayAmp;
            if (f.Y > h - driftHeight + 4)
            {
                f.Y = -f.Size - rng.NextDouble() * 16;
                f.X = rng.NextDouble() * w;
            }
            if (drawX < -8) drawX += w + 16;
            else if (drawX > w + 8) drawX -= w + 16;
            Canvas.SetLeft(f.Dot, drawX);
            Canvas.SetTop(f.Dot, f.Y);
        }
    }

    private void UpdateDrift()
    {
        double w = Math.Max(120, ActualWidth);
        double h = driftHeight + 8;
        driftPath.Height = h;

        var figure = new PathFigure { StartPoint = new Point(0, h), IsClosed = true };
        int segments = 32;
        for (int i = 0; i <= segments; i++)
        {
            double x = w * (i / (double)segments);
            double t = i / (double)segments * Math.PI * 2;
            double wave = Math.Sin(t * 3.0 + 0.4) * 3.4 +
                          Math.Sin(t * 7.0 + 1.3) * 1.9 +
                          Math.Cos(t * 11.0 + 0.8) * 1.1;
            double edgeTaper = Math.Sin(i / (double)segments * Math.PI); // softly tapers down at rounded window corners
            double y = h - Math.Max(2.5, (driftHeight - 2.0 + wave) * (0.45 + 0.55 * edgeTaper));
            figure.Segments.Add(new LineSegment(new Point(x, y), true));
        }
        figure.Segments.Add(new LineSegment(new Point(w, h), true));

        var geo = new PathGeometry();
        geo.Figures.Add(figure);
        driftPath.Data = geo;
    }
}
