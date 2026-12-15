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

    public async Task<string> RunAsync(Command command, CancellationToken token)
    {
        using var work = CancellationTokenSource.CreateLinkedTokenSource(token);
        Stop.Click += (_, _) => work.Cancel();
        Closing += (_, _) => work.Cancel();
        var area = SystemParameters.WorkArea;
        Left = area.Right - Width - 24;
        Top = area.Top + 24;
        Description.Text = command.Summary;
        Show();
        var handle = new WindowInteropHelper(this).Handle;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(100) };
        try
        {
            if (!Native.RegisterHotKey(handle, 2, 0x4000, 0x1B))
                throw new InvalidOperationException("Escape is unavailable. Stop other actions first.");
            await WaitForPressAsync(Preview, work.Token);
            Preview.Visibility = Visibility.Hidden;
            work.Token.ThrowIfCancellationRequested();
            var window = FrontWindow.Current() ?? throw new InvalidOperationException("Focus a window first.");
            Review? review = null;
            timer.Tick += (_, _) =>
            {
                if (FrontWindow.Current() != window || (IsVisible && review?.Expired == true)) work.Cancel();
            };
            timer.Start();
            // Let UI Automation, OCR and the focused editor see the unobscured window.
            Hide();
            review = await Review.PrepareAsync(command, window, null, work.Token);
            work.Token.ThrowIfCancellationRequested();
            window.RequireFront();
            using var app = Process.GetProcessById((int)window.Pid);
            Instruction.Text = $"Codex request for {app.ProcessName}";
            if (review.Initial != null && review.Initial.Name != command.Text)
                Instruction.Text += $" · {review.Initial.Name}";
            Confirm.Visibility = Visibility.Visible;
            Show();
            UpdateLayout();
            if (review.TargetBounds is Rect target && Native.GetWindowRect(handle, out var panel) &&
                target.IntersectsWith(new Rect(new Point(panel.Left, panel.Top), new Point(panel.Right, panel.Bottom))))
                Top = area.Bottom - ActualHeight - 24;
            await WaitForPressAsync(Confirm, work.Token);
            work.Token.ThrowIfCancellationRequested();
            Hide();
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
