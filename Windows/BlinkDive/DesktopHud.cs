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
    internal LiveStatus Live { get; } = new();
    private nint handle;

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
        SizeChanged += (_, e) =>
        {
            // Streaming subtitles can widen the window after its first layout.
            if (IsVisible && e.WidthChanged && handle != 0) PlaceTopCenter();
        };
    }

    internal void ShowListening(string text, bool animate, string? subtitle = null, bool streamSubtitle = false)
    {
        Live.ShowListening(text, animate);
        if (subtitle != null) Live.ShowSubtitle(subtitle, stream: streamSubtitle);
        Present(animate);
    }

    internal void ShowActing(string text, bool animate, string? subtitle = null, bool streamSubtitle = false)
    {
        Live.ShowActing(text, animate);
        if (subtitle != null) Live.ShowSubtitle(subtitle, stream: streamSubtitle);
        Present(animate);
    }

    internal void ClearSubtitle()
    {
        Live.ShowSubtitle(null);
        PlaceTopCenter();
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
        PlaceTopCenter();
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

    private void PlaceTopCenter()
    {
        UpdateLayout();
        var screen = System.Windows.Forms.Screen.PrimaryScreen?.WorkingArea
            ?? new System.Drawing.Rectangle(0, 0, 1280, 720);
        var dpi = VisualTreeHelper.GetDpi(this);
        int width = Math.Max(1, (int)Math.Ceiling(ActualWidth * dpi.DpiScaleX));
        int x = screen.Left + Math.Max(0, (screen.Width - width) / 2);
        int y = screen.Top + (int)Math.Round(12 * dpi.DpiScaleY);
        if (handle == 0) handle = new WindowInteropHelper(this).EnsureHandle();
        Native.SetWindowPos(handle, -1, x, y, 0, 0, 0x0051);
    }
}
