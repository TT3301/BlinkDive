using System.Speech.Recognition;
using System.Speech.Synthesis;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace BlinkDive;

public partial class Bar : Window
{
    [STAThread]
    public static void Main()
    {
        using var single = new Mutex(true, @"Local\BlinkDive.Windows", out bool first);
        if (!first) return;
        var app = new Application { ShutdownMode = ShutdownMode.OnMainWindowClose };
        app.Run(new Bar());
    }

    private readonly Forms.NotifyIcon tray;
    private readonly DispatcherTimer watch = new() { Interval = TimeSpan.FromMilliseconds(150) };
    private readonly Window ring = new()
    {
        WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent,
        ShowActivated = false, ShowInTaskbar = false, Topmost = true, ResizeMode = ResizeMode.NoResize,
        Content = new System.Windows.Controls.Border
        {
            BorderThickness = new Thickness(3), CornerRadius = new CornerRadius(6),
            BorderBrush = new SolidColorBrush(Color.FromRgb(15, 201, 153))
        }
    };
    private FrontWindow? target;
    private CancellationTokenSource? running;
    private Review? review;
    private SpeechRecognitionEngine? listener;
    private SpeechSynthesizer? speaker;
    private Exchange? previous;
    private nint handle;
    private bool executing;
    private bool filling;
    private string shortcut = "Ctrl+Alt+Space";

    public Bar()
    {
        target = FrontWindow.Current();
        InitializeComponent();
        tray = new Forms.NotifyIcon
        {
            Icon = System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!),
            Text = "BlinkDive   ·   Ctrl+Alt+Space", Visible = true,
            ContextMenuStrip = new Forms.ContextMenuStrip()
        };
        tray.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) Toggle(); };
        tray.ContextMenuStrip.Items.Add("Show BlinkDive", null, (_, _) => Present());
        tray.ContextMenuStrip.Items.Add("Connections", null, (_, _) => { Present(); ShowSettings(true); });
        tray.ContextMenuStrip.Items.Add("Stop", null, (_, _) => Cancel("Stopped."));
        tray.ContextMenuStrip.Items.Add("Quit", null, (_, _) => Close());
        watch.Tick += (_, _) =>
        {
            if (phone?.Expired == true) StopPhone();
            if ((running != null || review != null || listener != null) && target != null && !target.CurrentOrPanel(handle))
                Cancel("Window changed. Preview again.");
            else if (review?.Expired == true) Cancel("Preview expired.");
        };
        Activated += (_, _) => Input.Focus();
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        handle = new WindowInteropHelper(this).Handle;
        HwndSource.FromHwnd(handle).AddHook(Messages);
        if (!Native.RegisterHotKey(handle, 1, 0x4003, 0x20))
            shortcut = Native.RegisterHotKey(handle, 1, 0x4003, 0x42) ? "Ctrl+Alt+B" : "Tray icon";
        tray.Text = $"BlinkDive   ·   {shortcut}";
        ShortcutHint.Text = $"{shortcut} to show    ·    Esc to stop";
        CloseButton.ToolTip = $"Hide ({shortcut})";
        var overlay = new WindowInteropHelper(ring).EnsureHandle();
        Native.SetWindowLongPtrW(overlay, -20, Native.GetWindowLongPtrW(overlay, -20) | 0x08000020);
        watch.Start();
        Position();
        Report($"Try “Find Settings”    ·    {shortcut} to show or hide");
    }

    protected override void OnClosed(EventArgs e)
    {
        watch.Stop();
        // Quit can come from the tray while the panel is hidden during a review.
        executing = false;
        Native.UnregisterHotKey(handle, 2);
        Cancel();
        Disconnect();
        Native.UnregisterHotKey(handle, 1);
        tray.Dispose();
        ring.Close();
        base.OnClosed(e);
    }

    private nint Messages(nint hwnd, int msg, nint id, nint data, ref bool handled)
    {
        if (msg == 0x312)
        {
            handled = true;
            if (id == 1 && !executing) Toggle();
            else Cancel("Stopped.");
        }
        return 0;
    }

    private void Position(Rect? avoid = null)
    {
        var screen = Forms.Screen.FromHandle(target?.Handle ?? handle).WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(this);
        SettingsScroll.MaxHeight = Math.Max(100, screen.Height / dpi.DpiScaleY - 210);
        Left = (screen.Left + screen.Width / 2.0) / dpi.DpiScaleX - Width / 2;
        Top = screen.Top / dpi.DpiScaleY + 8;
        if (avoid != null && new Rect(Left * dpi.DpiScaleX, Top * dpi.DpiScaleY,
                Width * dpi.DpiScaleX, ActualHeight * dpi.DpiScaleY).IntersectsWith(avoid.Value))
            Top = screen.Bottom / dpi.DpiScaleY - ActualHeight - 8;
    }

    private void Highlight(Target label)
    {
        // UI Automation reports physical screen pixels, even across mixed-DPI monitors.
        var box = label.Box;
        ring.Show();
        Native.SetWindowPos(new WindowInteropHelper(ring).Handle, -1,
            (int)box.Left - 5, (int)box.Top - 5, (int)Math.Ceiling(box.Width) + 10,
            (int)Math.Ceiling(box.Height) + 10, 0x10);
    }

    private void Toggle()
    {
        if (IsVisible && IsActive) Dismiss();
        else Present();
    }

    private void Present()
    {
        Cancel();
        if (Native.GetForegroundWindow() != handle) target = FrontWindow.Current();
        ShowSettings(false);
        Show();
        Position();
        Activate();
        Input.Focus();
        Input.SelectAll();
    }

    private void Dismiss(object? sender = null, RoutedEventArgs? e = null)
    {
        previous = null;
        Cancel();
        ShowSettings(false);
        Hide();
    }

    private void Stop(object sender, RoutedEventArgs e) => Cancel("Stopped.");

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (e.IsRepeat && e.Key is Key.Return or Key.Escape or Key.D)
        {
            e.Handled = true;
            return;
        }
        if (e.Key == Key.Escape)
        {
            if (running != null || review != null || listener != null) Cancel("Stopped.");
            else Dismiss();
        }
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.D) Dictate(sender, e);
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.Return) Execute(sender, e);
        else if (e.Key == Key.Return && Input.IsKeyboardFocused) Preview(sender, e);
        else return;
        e.Handled = true;
    }

    private void Edited(object sender, System.Windows.Controls.TextChangedEventArgs e)
    {
        Hint.Visibility = Input.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (filling) return;
        Cancel();
        ShowSettings(false);
    }

    private void Fill(string text)
    {
        filling = true;
        Input.Text = text;
        Input.CaretIndex = text.Length;
        filling = false;
    }

    private void Report(string message)
    {
        Status.Text = message;
        Details.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        Confirm.Visibility = review == null ? Visibility.Collapsed : Visibility.Visible;
        bool active = running != null || review != null || listener != null;
        Halt.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
        Submit.Visibility = active ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Cancel(string message = "")
    {
        var work = running;
        running = null;
        work?.Cancel();
        review = null;
        ring.Hide();
        if (listener != null)
        {
            var old = listener;
            listener = null;
            old.RecognizeAsyncCancel();
            old.Dispose();
        }
        speaker?.Dispose();
        speaker = null;
        Voice.Content = "\uE720";
        if (executing)
        {
            executing = false;
            Native.UnregisterHotKey(handle, 2);
            if (!IsVisible && target?.CurrentOrPanel(handle) == true)
            {
                ShowActivated = false;
                Show();
                ShowActivated = true;
            }
            else if (target?.CurrentOrPanel(handle) == false) Hide();
        }
        Report(message);
    }

    private async void Dictate(object sender, RoutedEventArgs e)
    {
        if (listener != null) { listener.RecognizeAsyncStop(); return; }
        Cancel();
        ShowSettings(false);
        using var work = new CancellationTokenSource();
        running = work;
        Report("Preparing microphone…");
        SpeechRecognitionEngine? preparing = null;
        try
        {
            var labels = target != null && target.CurrentOrPanel(handle)
                ? await target.SpeechLabelsAsync(work.Token) : [];
            var token = work.Token;
            token.ThrowIfCancellationRequested();
            await Task.Run(() =>
            {
                preparing = new SpeechRecognitionEngine(System.Globalization.CultureInfo.GetCultureInfo("en-US"));
                SpeechTurn.Configure(preparing, labels.Where(t => t.Role != "Edit").Select(t => t.Name));
            }, token);
            token.ThrowIfCancellationRequested();
            var recognizer = preparing!;
            recognizer.SetInputToDefaultAudioDevice();
            var turn = new SpeechTurn();
            recognizer.SpeechHypothesized += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != recognizer) return;
                ring.Hide();
                Fill(args.Result.Text);
                try
                {
                    var command = turn.Receive(args.Result.Text);
                    if (command?.Kind == Operation.Stop) { Fill(""); Cancel("Stopped."); return; }
                    if (command?.Kind is Operation.Click or Operation.Find && command.Steps == null &&
                        target?.CurrentOrPanel(handle) == true &&
                        Target.Resolve(command.Text, labels, literal: false) is { } match)
                        Highlight(match);
                }
                catch (InvalidOperationException) { /* A partial phrase may still be ambiguous. */ }
            });
            recognizer.RecognizeCompleted += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != recognizer) return;
                var result = args.Error == null && !args.Cancelled ? args.Result : null;
                Cancel();
                Fill("");
                if (result == null) { Report("No speech recognized. Try again."); return; }
                try
                {
                    var command = turn.Receive(result.Text);
                    if (command == null) { Report("Please repeat the corrected command."); return; }
                    if (command.Kind == Operation.Stop) { Report("Stopped."); return; }
                    Fill(result.Text);
                    if (result.Confidence < 0.4f)
                    {
                        Report("Check the transcript, then press Enter to preview.");
                        return;
                    }
                    Preview(sender, e);
                }
                catch (InvalidOperationException error) { Report(error.Message); }
            });
            recognizer.RecognizeAsync(RecognizeMode.Single);
            listener = recognizer;
            preparing = null;
            running = null;
            Voice.Content = "\uE71A";
            Report("Listening…");
        }
        catch (Exception)
        {
            if (running == work) Cancel("Check your microphone and Windows English (US) speech pack.");
        }
        finally { preparing?.Dispose(); }
    }

    private async void Preview(object sender, RoutedEventArgs e)
    {
        if (executing || review != null || listener != null || running != null) return;
        Cancel();
        ShowSettings(false);
        using var work = new CancellationTokenSource();
        var token = work.Token;
        running = work;
        try
        {
            var command = Command.Parse(Input.Text);
            if (command.Kind == Operation.Stop) { Cancel("Stopped."); return; }
            if (command.Kind is Operation.Ask or Operation.FollowUp)
            {
                if (codex == null) throw new InvalidOperationException("Open the bird and connect Codex first.");
                if (command.Kind == Operation.Ask) previous = null;
                else if (previous == null) throw new InvalidOperationException("Ask a question first.");
                Report("Asking Codex…");
                string answer = await codex.AskAsync(command.Text, previous, token);
                token.ThrowIfCancellationRequested();
                previous = new(command.Text, answer);
                running = null;
                Report(answer);
                if (Speak.IsChecked == true)
                {
                    speaker = new SpeechSynthesizer();
                    speaker.SpeakAsync(answer);
                }
                return;
            }

            previous = null;
            target ??= FrontWindow.Current();
            if (target == null || !target.CurrentOrPanel(handle))
                throw new InvalidOperationException($"Focus a window, then use {shortcut}.");
            var window = target;
            executing = true;
            if (!Native.RegisterHotKey(handle, 2, 0x4000, 0x1B))
                throw new InvalidOperationException("Escape is unavailable. Close the conflicting shortcut.");
            Report(command.Kind == Operation.Task ? "Planning with Codex…   Esc to stop" : "Reading window…");
            await RestoreTargetAsync(window, token);
            if (command.Kind == Operation.Task)
                tray.ShowBalloonTip(3000, "BlinkDive", "Planning with Codex. Press Esc to stop.", Forms.ToolTipIcon.Info);
            var proposal = await Review.PrepareAsync(command, window, codex, token);
            token.ThrowIfCancellationRequested();
            window.RequireFront();
            if (proposal.Initial != null) Highlight(proposal.Initial);
            if (command.Kind != Operation.Find) review = proposal;
            Report(review != null ? review.Command.Summary : $"Found “{proposal.Initial!.Name}”");
            Show();
            UpdateLayout();
            Position(proposal.Initial?.Box);
            Activate();
            if (review == null)
            {
                await Task.Delay(5000, token);
                Fill("");
                Cancel();
            }
            else
            {
                running = null;
                executing = false;
                Native.UnregisterHotKey(handle, 2);
                Report(review.Command.Summary);
            }
        }
        catch (Exception error) { if (running == work) Cancel(Describe(error)); }
    }

    private async void Execute(object sender, RoutedEventArgs e)
    {
        if (review == null || running != null) return;
        var proposal = review;
        Cancel();
        using var work = new CancellationTokenSource();
        running = work;
        executing = true;
        try
        {
            if (!proposal.Window.CurrentOrPanel(handle)) throw new InvalidOperationException("Window changed. Preview again.");
            if (!Native.RegisterHotKey(handle, 2, 0x4000, 0x1B)) throw new InvalidOperationException("Escape is unavailable.");
            await RestoreTargetAsync(proposal.Window, work.Token);
            string result = await proposal.RunAsync(message =>
            {
                string text = "BlinkDive   ·   " + message;
                if (running == work) tray.Text = text[..Math.Min(60, text.Length)];
            }, work.Token);
            if (running == work)
            {
                Fill("");
                Cancel(result);
            }
        }
        catch (Exception error) { if (running == work) Cancel(Describe(error)); }
        finally { tray.Text = $"BlinkDive   ·   {shortcut}"; }
    }

    private async Task RestoreTargetAsync(FrontWindow window, CancellationToken token)
    {
        if (Native.GetForegroundWindow() == handle) Native.SetForegroundWindow(window.Handle);
        Hide();
        // Windows can dispatch foreground activation on the target's UI thread.
        // Wait only during the handoff, never reclaim focus from a different app.
        for (int attempt = 0; attempt < 10; attempt++)
        {
            nint active = Native.GetForegroundWindow();
            if (active != 0 && active != handle) break;
            await Task.Delay(15, token);
        }
        token.ThrowIfCancellationRequested();
        window.RequireFront();
    }

    private static string Describe(Exception error) => error switch
    {
        InvalidOperationException => error.Message,
        TimeoutException => "The window took too long to respond.",
        OperationCanceledException => "Operation timed out.",
        _ => "Unable to complete this request. Check the window and try again."
    };
}
