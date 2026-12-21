using System.Windows.Interop;
using System.Windows.Threading;

namespace BlinkDive;

internal partial class CodexReview : Window
{
    public CodexReview() => InitializeComponent();

    // Keep the target application in front, including its focused editor.
    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        var handle = new WindowInteropHelper(this).Handle;
        Native.SetWindowLongPtrW(handle, -20, Native.GetWindowLongPtrW(handle, -20) | 0x08000000);
        HwndSource.FromHwnd(handle).AddHook((nint hwnd, int msg, nint w, nint l, ref bool handled) =>
        {
            if (msg == 0x312) Stop.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Button.ClickEvent));
            if (msg != 0x21) return 0;
            handled = true;
            return 3; // MA_NOACTIVATE
        });
    }

    private async Task WaitForPressAsync(System.Windows.Controls.Button button, CancellationToken token)
    {
        var pressed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        void Click(object sender, RoutedEventArgs e) => pressed.TrySetResult();
        button.Click += Click;
        button.IsEnabled = true;
        try { await pressed.Task.WaitAsync(token); }
        finally
        {
            button.IsEnabled = false;
            button.Click -= Click;
        }
    }

    internal static Point ConfirmationPosition(Rect area, Size size, Rect target)
    {
        // Prefer breathing room, then use the entire work area on small displays.
        foreach (var margin in new[] { 24, 0 })
        {
            var right = area.Right - size.Width - margin;
            var left = area.Left + margin;
            var top = area.Top + margin;
            var bottom = area.Bottom - size.Height - margin;
            Point[] corners = [new(right, top), new(right, bottom), new(left, top), new(left, bottom)];
            foreach (var corner in corners)
            {
                var panel = new Rect(corner, size);
                if (area.Contains(panel) && !panel.IntersectsWith(target)) return corner;
            }
        }
        throw new InvalidOperationException("No room to review the target. Move the window and try again.");
    }

    public async Task<string> RunAsync(Command command, CancellationToken token)
    {
        using var work = CancellationTokenSource.CreateLinkedTokenSource(token);
        Stop.Click += (_, _) => work.Cancel();
        Closing += (_, _) => work.Cancel();
        var area = SystemParameters.WorkArea;
        Left = area.Right - Width - 24;
        Top = area.Top + 24;
        Description.Text = command.Summary;
        FrontWindow? trackedTarget = FrontWindow.Current();
        Show();
        var handle = new WindowInteropHelper(this).Handle;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
        try
        {
            if (!Native.RegisterHotKey(handle, 2, 0x4000, 0x1B))
                throw new InvalidOperationException("Escape is unavailable. Stop other actions first.");
            await WaitForPressAsync(Preview, work.Token);
            Preview.Visibility = Visibility.Hidden;
            work.Token.ThrowIfCancellationRequested();
            // Prefer the live foreground non-BlinkDive window, falling back to the
            // most recent real window seen before Preview was clicked.
            Hide();
            await Task.Delay(30, work.Token);
            var window = FrontWindow.Current() ?? trackedTarget?.Refresh()
                ?? throw new InvalidOperationException("Focus a window first.");
            trackedTarget = window;
            Review? review = null;
            timer.Tick += (_, _) =>
            {
                if (IsVisible && review?.Expired == true) { work.Cancel(); return; }
                var live = FrontWindow.Current();
                if (live != null && !live.SameWindow(window)) work.Cancel();
            };
            timer.Start();
            // Let UI Automation, OCR and the focused editor see the unobscured window.
            review = await Review.PrepareAsync(command, window, null, work.Token);
            work.Token.ThrowIfCancellationRequested();
            window = window.Refresh() ?? window;
            if (FrontWindow.Current() is { } current && !current.SameWindow(window))
                throw new InvalidOperationException("Window changed. Preview again.");
            using var app = Process.GetProcessById((int)window.Pid);
            Instruction.Text = $"MCP request for {app.ProcessName}";
            if (review.Initial != null && review.Initial.Name != command.Text)
                Instruction.Text += $" · {review.Initial.Name}";
            Confirm.Visibility = Visibility.Visible;
            Show();
            UpdateLayout();
            if (review.TargetBounds is Rect target)
            {
                // UI Automation returns pixels. The panel and primary work area use WPF units.
                var fromPixels = HwndSource.FromHwnd(handle).CompositionTarget.TransformFromDevice;
                var position = ConfirmationPosition(area, new Size(ActualWidth, ActualHeight),
                    Rect.Transform(target, fromPixels));
                Left = position.X;
                Top = position.Y;
                if (!Native.GetWindowRect(handle, out var panel) ||
                    target.IntersectsWith(new Rect(new Point(panel.Left, panel.Top), new Point(panel.Right, panel.Bottom))))
                    throw new InvalidOperationException("The review covers the target. Move the window and try again.");
            }
            await WaitForPressAsync(Confirm, work.Token);
            work.Token.ThrowIfCancellationRequested();
            Hide();
            await FrontWindow.ActivateWindowAsync(window.Handle, work.Token);
            return await review.RunAsync(_ => { }, work.Token);
        }
        finally
        {
            timer.Stop();
            Native.UnregisterHotKey(handle, 2);
            if (IsLoaded) Close();
        }
    }
}
