using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace BlinkDive;

/// <summary>
/// Full-screen click-through, non-activating inner edge glow inspired by OpenAI Computer Use.
/// Displays a calm feathered light-blue aura around the screen border while AI controls,
/// softens to warm amber/slate when paused for user takeover, and pulses gently on summon.
/// </summary>
internal sealed class ScreenEdgeGlow : Window
{
    private readonly Border topEdge;
    private readonly Border bottomEdge;
    private readonly Border leftEdge;
    private readonly Border rightEdge;
    private readonly Border hairline;
    private readonly Grid root;
    private readonly DispatcherTimer autoDismiss = new();
    private nint handle;
    private int generation;
    private bool showing;

    public ScreenEdgeGlow()
    {
        Title = "BlinkDive Screen Glow";
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ShowActivated = false;
        ShowInTaskbar = false;
        Topmost = true;
        ResizeMode = ResizeMode.NoResize;
        IsHitTestVisible = false;

        hairline = new Border
        {
            BorderThickness = new Thickness(2.5),
            IsHitTestVisible = false
        };
        topEdge = new Border { Height = 38, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false };
        bottomEdge = new Border { Height = 38, VerticalAlignment = VerticalAlignment.Bottom, IsHitTestVisible = false };
        leftEdge = new Border { Width = 38, HorizontalAlignment = HorizontalAlignment.Left, IsHitTestVisible = false };
        rightEdge = new Border { Width = 38, HorizontalAlignment = HorizontalAlignment.Right, IsHitTestVisible = false };

        root = new Grid { Opacity = 0, IsHitTestVisible = false };
        root.Children.Add(topEdge);
        root.Children.Add(bottomEdge);
        root.Children.Add(leftEdge);
        root.Children.Add(rightEdge);
        root.Children.Add(hairline);
        Content = root;

        ApplyColorScheme(paused: false);

        autoDismiss.Tick += (_, _) =>
        {
            autoDismiss.Stop();
            HideGlow(animate: true);
        };
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        handle = new WindowInteropHelper(this).Handle;
        long style = Native.GetWindowLongPtrW(handle, -20).ToInt64();
        // WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE
        Native.SetWindowLongPtrW(handle, -20, (nint)(style | 0x080000A0));
    }

    private void ApplyColorScheme(bool paused)
    {
        // Active: luminous sky blue (#38BDF8 -> #60A5FA); Paused: soft amber (#F59E0B)
        Color c = paused ? Color.FromRgb(245, 158, 11) : Color.FromRgb(56, 189, 248);
        Color edge = paused ? Color.FromArgb(145, c.R, c.G, c.B) : Color.FromArgb(190, c.R, c.G, c.B);
        Color core = paused ? Color.FromArgb(88, c.R, c.G, c.B) : Color.FromArgb(118, c.R, c.G, c.B);
        Color mid = paused ? Color.FromArgb(26, c.R, c.G, c.B) : Color.FromArgb(42, c.R, c.G, c.B);
        Color clear = Color.FromArgb(0, c.R, c.G, c.B);

        var lineBrush = new SolidColorBrush(edge);
        lineBrush.Freeze();
        hairline.BorderBrush = lineBrush;

        static LinearGradientBrush MakeGrad(Point start, Point end, Color a, Color b, Color zero)
        {
            var g = new LinearGradientBrush { StartPoint = start, EndPoint = end };
            g.GradientStops.Add(new GradientStop(a, 0.0));
            g.GradientStops.Add(new GradientStop(b, 0.42));
            g.GradientStops.Add(new GradientStop(zero, 1.0));
            g.Freeze();
            return g;
        }

        topEdge.Background = MakeGrad(new Point(0.5, 0), new Point(0.5, 1), core, mid, clear);
        bottomEdge.Background = MakeGrad(new Point(0.5, 1), new Point(0.5, 0), core, mid, clear);
        leftEdge.Background = MakeGrad(new Point(0, 0.5), new Point(1, 0.5), core, mid, clear);
        rightEdge.Background = MakeGrad(new Point(1, 0.5), new Point(0, 0.5), core, mid, clear);
    }

    private void PositionOnScreen(nint targetWindowHandle = 0)
    {
        var bounds = targetWindowHandle != 0
            ? Forms.Screen.FromHandle(targetWindowHandle).Bounds
            : (Forms.Screen.PrimaryScreen?.Bounds ?? new System.Drawing.Rectangle(0, 0, 1280, 720));
        if (!IsVisible) Show();
        if (handle == 0) handle = new WindowInteropHelper(this).EnsureHandle();
        Native.SetWindowPos(handle, -1, bounds.Left, bounds.Top, bounds.Width, bounds.Height, 0x0050);
    }

    internal void ShowStartupPulse(nint targetWindowHandle = 0, bool animate = true)
    {
        if (Preferences.Read("ScreenEdgeGlow", 1) == 0) return;
        if (showing) return; // Don't overwrite an active control glow
        autoDismiss.Stop();
        generation++;
        ApplyColorScheme(paused: false);
        PositionOnScreen(targetWindowHandle);

        if (!animate)
        {
            root.BeginAnimation(OpacityProperty, null);
            root.Opacity = 0.55;
            autoDismiss.Interval = TimeSpan.FromMilliseconds(900);
            autoDismiss.Start();
            return;
        }

        var anim = new DoubleAnimationUsingKeyFrames { Duration = TimeSpan.FromMilliseconds(1150) };
        anim.KeyFrames.Add(new EasingDoubleKeyFrame(0.0, KeyTime.FromTimeSpan(TimeSpan.Zero)));
        anim.KeyFrames.Add(new EasingDoubleKeyFrame(0.75, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(260)))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
        });
        anim.KeyFrames.Add(new EasingDoubleKeyFrame(0.0, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(1150)))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn }
        });
        int myGen = generation;
        anim.Completed += (_, _) =>
        {
            if (generation == myGen && !showing) Hide();
        };
        root.BeginAnimation(OpacityProperty, anim);
    }

    internal void ShowActive(nint targetWindowHandle = 0, bool animate = true)
    {
        if (Preferences.Read("ScreenEdgeGlow", 1) == 0)
        {
            HideGlow(animate: false);
            return;
        }
        autoDismiss.Stop();
        generation++;
        showing = true;
        ApplyColorScheme(paused: false);
        PositionOnScreen(targetWindowHandle);
        root.BeginAnimation(OpacityProperty, null);

        if (!animate)
        {
            root.Opacity = 0.72;
            return;
        }

        var fadeIn = new DoubleAnimation(Math.Max(root.Opacity, 0.0), 0.78, TimeSpan.FromMilliseconds(240))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
        };
        int myGen = generation;
        fadeIn.Completed += (_, _) =>
        {
            if (generation != myGen || !showing) return;
            var breathe = new DoubleAnimation(0.56, 0.88, TimeSpan.FromMilliseconds(1650))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            };
            root.BeginAnimation(OpacityProperty, breathe);
        };
        root.BeginAnimation(OpacityProperty, fadeIn);
    }

    internal void ShowPaused(nint targetWindowHandle = 0, bool animate = true)
    {
        if (Preferences.Read("ScreenEdgeGlow", 1) == 0)
        {
            HideGlow(animate: false);
            return;
        }
        autoDismiss.Stop();
        generation++;
        showing = true;
        ApplyColorScheme(paused: true);
        PositionOnScreen(targetWindowHandle);
        root.BeginAnimation(OpacityProperty, null);

        if (!animate)
        {
            root.Opacity = 0.42;
            return;
        }
        root.BeginAnimation(OpacityProperty, new DoubleAnimation(root.Opacity, 0.44, TimeSpan.FromMilliseconds(220))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
        });
    }

    internal void HideGlow(bool animate = true)
    {
        autoDismiss.Stop();
        showing = false;
        generation++;
        if (!IsVisible) return;

        if (!animate)
        {
            root.BeginAnimation(OpacityProperty, null);
            root.Opacity = 0;
            Hide();
            return;
        }
        int myGen = generation;
        var fade = new DoubleAnimation(root.Opacity, 0.0, TimeSpan.FromMilliseconds(220))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn }
        };
        fade.Completed += (_, _) =>
        {
            if (generation == myGen && !showing) Hide();
        };
        root.BeginAnimation(OpacityProperty, fade);
    }
}
