using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace BlinkDive;

/// <summary>
/// Non-activating, click-through BlinkDive target overlay:
/// - Guide mode: white highlight circle with smooth scale reveal
/// - Action mode: white focus frame on a translucent black fill
/// - Agent pointer: crisp obsidian arrow with white edge gliding smoothly + click ripple
/// - Caption pill: monochrome obsidian #141414 with #FFFFFF text
/// </summary>
internal sealed class AgentOverlay : Window
{
    private readonly Border rectRing;
    private readonly Ellipse guideCircle;
    private readonly Border badge;
    private readonly TextBlock badgeText;
    private readonly DispatcherTimer autoHide;
    private readonly Window cursorWindow;
    private readonly System.Windows.Shapes.Path cursorArrow;
    private readonly Ellipse clickRipple;
    private readonly TextBlock cursorCaption;
    private readonly Border cursorPill;
    private Point lastCursorPos = new(640, 360);
    private bool hasCursorPos;
    private nint handle;
    private nint cursorHandle;

    public AgentOverlay()
    {
        Title = "BlinkDive Agent Overlay";
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ShowActivated = false;
        ShowInTaskbar = false;
        Topmost = true;
        ResizeMode = ResizeMode.NoResize;
        IsHitTestVisible = false;

        rectRing = new Border
        {
            BorderThickness = new Thickness(2.4),
            CornerRadius = new CornerRadius(8),
            BorderBrush = new SolidColorBrush(Color.FromRgb(255, 255, 255)),
            Background = new SolidColorBrush(Color.FromArgb(28, 255, 255, 255)),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch
        };

        guideCircle = new Ellipse
        {
            Stroke = new SolidColorBrush(Color.FromRgb(255, 255, 255)),
            StrokeThickness = 3.0,
            Fill = new SolidColorBrush(Color.FromArgb(22, 255, 255, 255)),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            RenderTransformOrigin = new Point(0.5, 0.5),
            RenderTransform = new ScaleTransform(1, 1),
            Visibility = Visibility.Collapsed
        };

        badgeText = new TextBlock
        {
            Foreground = new SolidColorBrush(Color.FromRgb(244, 247, 250)),
            FontFamily = new FontFamily("Segoe UI Variable Text, Microsoft JhengHei UI, Segoe UI"),
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold
        };
        badge = new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = new SolidColorBrush(Color.FromRgb(20, 20, 20)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(36, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(10, 4, 10, 4),
            Margin = new Thickness(0, 0, 0, 2),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Top,
            Effect = new DropShadowEffect { BlurRadius = 12, ShadowDepth = 3, Opacity = 0.34, Color = Colors.Black },
            Child = badgeText
        };
        var root = new Grid();
        root.Children.Add(rectRing);
        root.Children.Add(guideCircle);
        root.Children.Add(badge);
        Content = root;

        clickRipple = new Ellipse
        {
            Width = 18,
            Height = 18,
            Opacity = 0,
            Stroke = new SolidColorBrush(Color.FromRgb(255, 255, 255)),
            StrokeThickness = 2.2,
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(7, 7, 0, 0)
        };
        cursorArrow = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse("M 1,1 L 1,18 L 6,14 L 9,21 L 12,20 L 9,13 L 16,13 Z"),
            Fill = new SolidColorBrush(Color.FromRgb(16, 16, 16)),
            Stroke = Brushes.White,
            StrokeThickness = 1.3,
            Margin = new Thickness(16, 16, 0, 0),
            Effect = new DropShadowEffect { BlurRadius = 3, ShadowDepth = 1, Opacity = 0.35, Color = Colors.Black }
        };
        cursorCaption = new TextBlock
        {
            Foreground = Brushes.White,
            FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI, Microsoft JhengHei UI"),
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Text = "BlinkDive"
        };
        cursorPill = new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = new SolidColorBrush(Color.FromRgb(20, 20, 20)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(36, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(9, 4, 9, 4),
            Margin = new Thickness(34, 24, 0, 0),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Top,
            Effect = new DropShadowEffect { BlurRadius = 12, ShadowDepth = 3, Opacity = 0.36, Color = Colors.Black },
            Child = cursorCaption
        };
        var cursorCanvas = new Grid { IsHitTestVisible = false };
        cursorCanvas.Children.Add(clickRipple);
        cursorCanvas.Children.Add(cursorArrow);
        cursorCanvas.Children.Add(cursorPill);

        cursorWindow = new Window
        {
            Title = "BlinkDive Agent Cursor",
            WindowStyle = WindowStyle.None,
            AllowsTransparency = true,
            Background = Brushes.Transparent,
            ShowActivated = false,
            ShowInTaskbar = false,
            Topmost = true,
            ResizeMode = ResizeMode.NoResize,
            Width = 300,
            Height = 72,
            IsHitTestVisible = false,
            Content = cursorCanvas
        };
        cursorWindow.SourceInitialized += (_, _) =>
        {
            cursorHandle = new WindowInteropHelper(cursorWindow).Handle;
            long style = Native.GetWindowLongPtrW(cursorHandle, -20).ToInt64();
            Native.SetWindowLongPtrW(cursorHandle, -20, (nint)(style | 0x080000A0));
        };

        autoHide = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1600) };
        autoHide.Tick += (_, _) =>
        {
            autoHide.Stop();
            HideAll();
        };
        Closed += (_, _) =>
        {
            autoHide.Stop();
            if (cursorWindow.IsLoaded || cursorWindow.IsVisible) cursorWindow.Close();
        };
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        handle = new WindowInteropHelper(this).Handle;
        long style = Native.GetWindowLongPtrW(handle, -20).ToInt64();
        Native.SetWindowLongPtrW(handle, -20, (nint)(style | 0x080000A0));
    }

    internal void HideAll()
    {
        autoHide.Stop();
        guideCircle.BeginAnimation(OpacityProperty, null);
        rectRing.BeginAnimation(OpacityProperty, null);
        badge.BeginAnimation(OpacityProperty, null);
        clickRipple.BeginAnimation(OpacityProperty, null);
        Hide();
        cursorWindow.Hide();
    }

    internal void ShowTaskCloud(Point physicalTarget)
    {
        // Floating cloud overlay intentionally disabled by user preference.
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern nint MonitorFromPoint(Native.Pixel pt, uint dwFlags);

    [System.Runtime.InteropServices.DllImport("shcore.dll")]
    private static extern int GetDpiForMonitor(nint hmonitor, int dpiType, out uint dpiX, out uint dpiY);

    private (double ScaleX, double ScaleY) GetMonitorDpiScale(Point physicalPoint)
    {
        try
        {
            var mon = MonitorFromPoint(new Native.Pixel((int)Math.Round(physicalPoint.X), (int)Math.Round(physicalPoint.Y)), 2 /* MONITOR_DEFAULTTONEAREST */);
            if (mon != 0 && GetDpiForMonitor(mon, 0 /* MDT_EFFECTIVE_DPI */, out uint dx, out uint dy) == 0 && dx > 0 && dy > 0)
                return (dx / 96.0, dy / 96.0);
        }
        catch (Exception) { }
        var dpi = VisualTreeHelper.GetDpi(this);
        return (dpi.DpiScaleX > 0 ? dpi.DpiScaleX : 1.0, dpi.DpiScaleY > 0 ? dpi.DpiScaleY : 1.0);
    }

    internal void ShowTarget(Rect physicalBox, string label, bool guideMode, bool animate = true, int hideAfterMs = 1600)
    {
        autoHide.Stop();
        badgeText.Text = string.IsNullOrWhiteSpace(label) ? (guideMode ? "指出位置" : "Action") : label;

        var center = new Point(physicalBox.X + physicalBox.Width / 2.0, physicalBox.Y + physicalBox.Height / 2.0);
        var (scaleX, scaleY) = GetMonitorDpiScale(center);

        // Keep WPF DIP margins and Win32 physical pixel window bounds strictly aligned at any DPI (100/125/150/200%).
        double topExtraDip = 32.0;
        double padDip = guideMode ? 12.0 : 6.0;
        int padX = (int)Math.Round(padDip * scaleX);
        int padY = (int)Math.Round(padDip * scaleY);
        int topExtraPx = (int)Math.Round(topExtraDip * scaleY);

        int x = (int)Math.Round(physicalBox.Left) - padX;
        int y = (int)Math.Round(physicalBox.Top) - padY - topExtraPx;
        int w = Math.Max((int)Math.Round(54 * scaleX), (int)Math.Ceiling(physicalBox.Width) + padX * 2);
        int h = Math.Max((int)Math.Round(38 * scaleY), (int)Math.Ceiling(physicalBox.Height) + padY * 2 + topExtraPx);

        rectRing.Visibility = guideMode ? Visibility.Collapsed : Visibility.Visible;
        guideCircle.Visibility = guideMode ? Visibility.Visible : Visibility.Collapsed;
        rectRing.Margin = new Thickness(0, topExtraDip, 0, 0);
        guideCircle.Margin = new Thickness(0, topExtraDip, 0, 0);

        if (!IsVisible) Show();
        if (handle == 0) handle = new WindowInteropHelper(this).EnsureHandle();
        Native.SetWindowPos(handle, -1, x, y, w, h, 0x0050);

        if (animate)
        {
            var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
            if (guideMode && guideCircle.RenderTransform is ScaleTransform scale)
            {
                // Exact @keyframes drawcircle (scale 0.4 -> 1.0, opacity 0 -> 1, 700ms ease)
                scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.4, 1.0, TimeSpan.FromMilliseconds(700)) { EasingFunction = ease });
                scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(0.4, 1.0, TimeSpan.FromMilliseconds(700)) { EasingFunction = ease });
                guideCircle.BeginAnimation(OpacityProperty, new DoubleAnimation(0.0, 1.0, TimeSpan.FromMilliseconds(520)) { EasingFunction = ease });
            }
            else
            {
                rectRing.BeginAnimation(OpacityProperty, new DoubleAnimation(0.35, 1.0, TimeSpan.FromMilliseconds(220)) { EasingFunction = ease });
            }
            badge.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(240)) { EasingFunction = ease });
        }

        if (hideAfterMs > 0)
        {
            autoHide.Interval = TimeSpan.FromMilliseconds(hideAfterMs);
            autoHide.Start();
        }
    }

    internal async Task GlideCursorAsync(Point physicalTarget, string caption, bool guideMode, bool ripple = false, CancellationToken token = default)
    {
        clickRipple.Stroke = new SolidColorBrush(Color.FromRgb(255, 255, 255));
        cursorCaption.Text = caption;

        if (!cursorWindow.IsVisible) cursorWindow.Show();
        if (cursorHandle == 0) cursorHandle = new WindowInteropHelper(cursorWindow).EnsureHandle();

        if (!hasCursorPos)
        {
            if (Native.GetCursorPos(out var current)) lastCursorPos = new Point(current.X, current.Y);
            else lastCursorPos = new Point(physicalTarget.X - 80, physicalTarget.Y - 40);
            hasCursorPos = true;
        }

        var (scaleX, scaleY) = GetMonitorDpiScale(physicalTarget);
        // cursorArrow tip sits at DIP (17, 17) inside cursorWindow (Margin 16 + path M 1,1).
        double hotX = 17.0 * scaleX;
        double hotY = 17.0 * scaleY;

        Point start = lastCursorPos;
        double dx = physicalTarget.X - start.X;
        double dy = physicalTarget.Y - start.Y;
        double distance = Math.Sqrt(dx * dx + dy * dy);
        int speed = Desktop.ResolveActionSpeed();
        int steps = speed switch
        {
            1 => Math.Clamp((int)(distance / 26.0), 12, 34), // Deliberate
            2 => Math.Clamp((int)(distance / 120.0), 3, 7),  // Fast
            _ => Math.Clamp((int)(distance / 42.0), 8, 22)   // Balanced
        };
        int stepDelayMs = speed switch { 1 => 20, 2 => 8, _ => 16 };
        for (int i = 1; i <= steps; i++)
        {
            token.ThrowIfCancellationRequested();
            double t = i / (double)steps;
            double eased = 1.0 - Math.Pow(1.0 - t, 3.0);
            int px = (int)Math.Round(start.X + (physicalTarget.X - start.X) * eased - hotX);
            int py = (int)Math.Round(start.Y + (physicalTarget.Y - start.Y) * eased - hotY);
            Native.SetWindowPos(cursorHandle, -1, px, py, 0, 0, 0x0051);
            if (i < steps) await Task.Delay(stepDelayMs, token).ConfigureAwait(true);
        }
        lastCursorPos = physicalTarget;

        if (ripple)
        {
            void Ripple()
            {
                var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
                var duration = TimeSpan.FromMilliseconds(420);
                clickRipple.BeginAnimation(WidthProperty, new DoubleAnimation(14, 46, duration) { EasingFunction = ease });
                clickRipple.BeginAnimation(HeightProperty, new DoubleAnimation(14, 46, duration) { EasingFunction = ease });
                clickRipple.BeginAnimation(MarginProperty, new ThicknessAnimation(new Thickness(9, 9, 0, 0), new Thickness(-7, -7, 0, 0), duration) { EasingFunction = ease });
                clickRipple.BeginAnimation(OpacityProperty, new DoubleAnimation(0.95, 0, duration) { EasingFunction = ease });
            }
            if (cursorWindow.Dispatcher.CheckAccess()) Ripple();
            else cursorWindow.Dispatcher.Invoke(Ripple);
        }
    }
}
