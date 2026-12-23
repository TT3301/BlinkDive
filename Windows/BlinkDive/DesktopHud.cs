using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace BlinkDive;

/// <summary>
/// Top-center desktop HUD for listening, acting, and stop. Click-through except
/// the stop button. BlinkDive black-and-white only.
/// </summary>
internal sealed class DesktopHud : Window
{
    internal static DesktopHud? Active { get; set; }
    internal LiveStatus Live { get; } = new();
    private nint handle;
    private Native.Pixel? avoid;
    private bool parkedLeft;

    public DesktopHud()
    {
        Title = "BlinkDive HUD";
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ShowActivated = false;
        ShowInTaskbar = false;
        Topmost = true;
        ResizeMode = ResizeMode.NoResize;
        SizeToContent = SizeToContent.WidthAndHeight;
        Content = Live;
        SourceInitialized += (_, _) =>
        {
            handle = new WindowInteropHelper(this).Handle;
        };
        SizeChanged += (_, _) =>
        {
            if (IsVisible) PlaceTopRight();
        };
    }

    internal void ShowListening(string text, bool animate, string? subtitle = null, bool streamSubtitle = false)
    {
        if (UserTakeover.Paused) return;
        parkedLeft = false;
        avoid = null;
        Live.ShowListening(text, animate);
        if (subtitle != null) Live.ShowSubtitle(subtitle, stream: streamSubtitle);
        Present(animate);
    }

    internal void ShowActing(string text, bool animate, string? subtitle = null, bool streamSubtitle = false)
    {
        if (UserTakeover.Paused) return;
        Live.ShowActing(text, animate);
        if (subtitle != null) Live.ShowSubtitle(subtitle, stream: streamSubtitle);
        Present(animate);
    }

    internal void ShowControlHint(string text, bool animate)
    {
        Live.ShowControlHint(text, animate);
        Present(animate);
    }

    internal void ShowPaused(string text, bool animate)
    {
        Live.ShowPaused(text, animate);
        Present(animate);
    }

    internal void ClearSubtitle()
    {
        Live.ShowSubtitle(null);
        PlaceTopRight();
    }

    private int showGeneration;

    internal void ShowStopped(bool animate)
    {
        if (!animate)
        {
            HideHud();
            return;
        }
        int gen = ++showGeneration;
        Live.ShowStopped(animate);
        Present(animate: false, bumpGeneration: false);
        var fade = new DoubleAnimation(1, 0, TimeSpan.FromMilliseconds(280))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn }
        };
        fade.Completed += (_, _) => { if (showGeneration == gen) HideHud(); };
        BeginAnimation(OpacityProperty, fade);
    }

    internal void HideHud()
    {
        showGeneration++;
        BeginAnimation(OpacityProperty, null);
        Opacity = 1;
        Live.Reset();
        Hide();
        avoid = null;
        parkedLeft = false;
    }

    internal void Uncover(Native.Pixel point)
    {
        if (!Dispatcher.CheckAccess())
        {
            Dispatcher.Invoke(() => Uncover(point));
            return;
        }
        if (!IsVisible) return;
        if (handle == 0) handle = new WindowInteropHelper(this).Handle;
        if (!Native.GetWindowRect(handle, out var rect)) return;
        if (point.X < rect.Left || point.X >= rect.Right || point.Y < rect.Top || point.Y >= rect.Bottom) return;
        avoid = point;
        parkedLeft = true;
        PlaceTopRight();
    }

    internal void Sample(int level) => Live.Sample(level);

    private void Present(bool animate, bool bumpGeneration = true)
    {
        if (bumpGeneration) showGeneration++;
        bool wasVisible = IsVisible;
        BeginAnimation(OpacityProperty, null);
        Opacity = 1;
        Live.RootStack.BeginAnimation(OpacityProperty, null);
        Live.RootStack.Opacity = 1;
        if (!wasVisible) Show();
        PlaceTopRight();
        if (handle == 0) handle = new WindowInteropHelper(this).EnsureHandle();
        // Only play the entrance drop when newly appearing; never bounce while already visible.
        if (animate && !wasVisible)
        {
            var drop = new DoubleAnimation(-14, 0, TimeSpan.FromMilliseconds(320))
            {
                EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
            };
            Live.RenderTransform = new TranslateTransform();
            Live.RenderTransform.BeginAnimation(TranslateTransform.YProperty, drop);
        }
    }

    private void PlaceTopRight()
    {
        UpdateLayout();
        var current = FrontWindow.Current() ?? FrontWindow.TopExternal();
        var screen = current != null ? System.Windows.Forms.Screen.FromHandle(current.Handle).WorkingArea
            : System.Windows.Forms.Screen.FromPoint(System.Windows.Forms.Cursor.Position).WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(this);
        int width = Math.Max(1, (int)Math.Ceiling(ActualWidth * dpi.DpiScaleX));
        int height = Math.Max(1, (int)Math.Ceiling(ActualHeight * dpi.DpiScaleY));
        int margin = (int)Math.Round(16 * dpi.DpiScaleX);
        int snap = Preferences.Read("BarSnapPosition", 0); // 0=top-center, 1=top-left, 2=top-right
        int x = snap switch
        {
            1 => screen.Left + margin,
            2 => screen.Right - width - margin,
            _ => screen.Left + Math.Max(0, (screen.Width - width) / 2)
        };
        int y = screen.Top + (int)Math.Round(12 * dpi.DpiScaleY);
        // If covering a click target, temporarily tuck to the opposite top corner.
        if (parkedLeft || (avoid is { } point &&
            point.X >= x && point.X < x + width && point.Y >= y && point.Y < y + height))
        {
            x = snap == 1 ? screen.Right - width - margin : screen.Left + margin;
        }
        if (handle == 0) handle = new WindowInteropHelper(this).EnsureHandle();
        Native.SetWindowPos(handle, -1, x, y, 0, 0, 0x0051);
    }
}
