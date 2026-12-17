using System.Speech.Recognition;
using System.Speech.Synthesis;
using System.Windows.Automation.Peers;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace BlinkDive;

public partial class Bar : Window
{
    [STAThread]
    public static void Main(string[] args)
    {
        if (args is ["--mcp", ..]) { CodexTools.Run(); return; }
        using var single = new Mutex(true, @"Local\BlinkDive.Windows", out bool first);
        if (!first) return;
        var app = new Application { ShutdownMode = ShutdownMode.OnMainWindowClose };
        app.MainWindow = new Bar();
        app.Run(app.MainWindow);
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
    private LocalTiming.Round? activeTiming;
    private SpeechRecognitionEngine? listener;
    private SpeechSynthesizer? speaker;
    private readonly LiveGate barge = new();
    private GeminiEar? gemini;
    private readonly Stopwatch correction = new();
    private bool backgroundEar;
    private bool heardWords;
    private Exchange? previous;
    private nint handle;
    private Rect? highlighted;
    private Rect? lastPositionAvoid;
    private bool dpiRepositionQueued;
    private bool executing;
    private bool filling;
    private bool requireInputReview;
    private readonly LocalVoiceIntent localVoice = new();
    private string shortcut = "Ctrl+Alt+Space";

    public Bar()
    {
        target = FrontWindow.Current();
        InitializeComponent();
        tray = new Forms.NotifyIcon
        {
            Text = "BlinkDive   ·   Ctrl+Alt+Space", Visible = true,
            ContextMenuStrip = new Forms.ContextMenuStrip()
        };
        SetupPreferences();
        Live.StopButton.Click += Stop;
        Live.StopButton.PreviewMouseLeftButtonDown += (_, e) =>
        {
            e.Handled = true;
            Cancel("Stopped.");
        };
        tray.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) Toggle(); };
        tray.ContextMenuStrip.Items.Add("Show BlinkDive", null, (_, _) => Present());
        tray.ContextMenuStrip.Items.Add("Settings…", null, (_, _) => OpenSettings());
        tray.ContextMenuStrip.Items.Add("Stop", null, (_, _) => Cancel("Stopped."));
        tray.ContextMenuStrip.Items.Add("Quit", null, (_, _) => Close());
        watch.Tick += (_, _) =>
        {
            if (phone?.Expired == true) StopPhone();
            if (!settings.IsVisible && (running != null || review != null || listener != null ||
                gemini != null || previous != null || speaker != null) && target != null && !target.CurrentOrPanel(handle))
                ResetForTargetChange("Window changed. Preview again.");
            else if (review?.Expired == true) Cancel("Preview expired.");
            else if (review != null) UpdateRemaining(review);
            else if (correction.IsRunning && correction.Elapsed >= TimeSpan.FromSeconds(5))
                FinishCorrection();
        };
        Activated += (_, _) =>
        {
            if (Surface.IsVisible) Input.Focus();
        };
        DpiChanged += (_, _) =>
        {
            if (dpiRepositionQueued) return;
            dpiRepositionQueued = true;
            Dispatcher.InvokeAsync(() =>
            {
                dpiRepositionQueued = false;
                if (IsVisible && !executing) Position(lastPositionAvoid);
            }, DispatcherPriority.Loaded);
        };
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        handle = new WindowInteropHelper(this).Handle;
        HwndSource.FromHwnd(handle).AddHook(Messages);
        if (!Native.RegisterHotKey(handle, 1, 0x4003, 0x20))
            shortcut = Native.RegisterHotKey(handle, 1, 0x4003, 0x42) ? "Ctrl+Alt+B" : "Tray icon";
        tray.Text = $"BlinkDive   ·   {shortcut}";
        settings.ShortcutHint.Text = settings.Shortcut = $"{shortcut} to show   ·   Esc to stop   ·   F11 full screen";
        CloseButton.ToolTip = $"Hide ({shortcut})";
        var overlay = new WindowInteropHelper(ring).EnsureHandle();
        Native.SetWindowLongPtrW(overlay, -20, Native.GetWindowLongPtrW(overlay, -20) | 0x08000020);
        watch.Start();
        Position();
        Report("");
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
        settings.Shutdown();
        var icon = tray.Icon;
        tray.Dispose();
        icon?.Dispose();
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

    // UI Automation and Win32 both use physical pixels, including negative monitor origins.
    internal static Point? OverlayPosition(Rect area, Size size, Rect avoid)
    {
        double right = area.Right - size.Width;
        double bottom = area.Bottom - size.Height;
        double center = Math.Floor((area.Left + right) / 2);
        double middle = Math.Floor((area.Top + bottom) / 2);
        Point[] candidates = [
            new(center, area.Top), new(center, bottom),
            new(right, middle), new(area.Left, middle),
            new(right, area.Top), new(area.Left, area.Top),
            new(right, bottom), new(area.Left, bottom)
        ];
        foreach (var point in candidates)
        {
            var bounds = new Rect(point, size);
            if (area.Contains(bounds) && !bounds.IntersectsWith(avoid)) return point;
        }
        return null;
    }

    internal static Point DefaultOverlayPosition(Rect area, Size size, double topInset)
    {
        double maximumOffsetX = Math.Max(0, area.Width - size.Width);
        double maximumOffsetY = Math.Max(0, area.Height - size.Height);
        return new Point(area.Left + Math.Floor(maximumOffsetX / 2),
            area.Top + Math.Floor(Math.Clamp(topInset, 0, maximumOffsetY)));
    }

    private void Position(Rect? avoid = null)
    {
        if (handle == nint.Zero) return;
        lastPositionAvoid = avoid;
        var screen = Forms.Screen.FromHandle(target?.Handle ?? handle).WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(this);
        Width = Math.Min(464, screen.Width / dpi.DpiScaleX);
        if (avoid != null) UpdateLayout();
        var area = new Rect(screen.Left, screen.Top, screen.Width, screen.Height);
        var size = new Size(Math.Ceiling(Width * dpi.DpiScaleX),
            Math.Ceiling(ActualHeight * dpi.DpiScaleY));
        var preferred = avoid.HasValue ? OverlayPosition(area, size, avoid.Value) : null;
        var point = preferred ?? DefaultOverlayPosition(area, size, 8 * dpi.DpiScaleY);
        // Global monitor offsets are physical pixels, not WPF DIPs. Only
        // the window's own dimensions and insets use its local DPI scale.
        Native.SetWindowPos(handle, 0, (int)point.X, (int)point.Y, 0, 0, 0x15);
    }

    private void Highlight(Target? label)
    {
        if (label == null)
        {
            highlighted = null;
            ring.Hide();
            return;
        }
        if (highlighted == label.Box) return;
        highlighted = label.Box;
        // UI Automation reports physical screen pixels, even across mixed-DPI monitors.
        var box = label.Box;
        ring.Show();
        settings.Reveal(ring);
        Native.SetWindowPos(new WindowInteropHelper(ring).Handle, -1,
            (int)box.Left - 5, (int)box.Top - 5, (int)Math.Ceiling(box.Width) + 10,
            (int)Math.Ceiling(box.Height) + 10, 0x10);
    }

    private void Toggle()
    {
        if (IsVisible && IsActive) Dismiss();
        else Present();
    }

    private void ResetForTargetChange(string message = "")
    {
        ForgetAnswer();
        // A preview belongs to one window. An unconfirmed offer can be previewed again.
        Cancel(message, phoneReceipt?.Status == CommandStatus.Pending ? null : CommandStatus.Cancelled);
    }

    private void Present()
    {
        ResetForTargetChange();
        CloseSettings();
        if (Native.GetForegroundWindow() != handle) target = FrontWindow.Current();
        Show();
        settings.Reveal(Surface);
        Position();
        Activate();
        Input.Focus();
        Input.SelectAll();
    }

    private void Dismiss(object? sender = null, RoutedEventArgs? e = null)
    {
        ForgetAnswer();
        Cancel();
        CloseSettings();
        Hide();
    }

    private void Stop(object sender, RoutedEventArgs e) => Cancel("Stopped.");

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (e.IsRepeat && (e.Key is Key.Return or Key.Escape ||
            Keyboard.Modifiers == ModifierKeys.Control && e.Key is Key.D or Key.OemComma))
        {
            e.Handled = true;
            return;
        }
        if (e.Key == Key.Escape)
        {
            if (running != null || review != null || listener != null || speaker != null || gemini != null) Cancel("Stopped.");
            else Dismiss();
        }
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.OemComma) OpenSettings();
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.D) Dictate(sender, e);
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.Return) Execute(sender, e);
        else if (e.Key == Key.Return && Input.IsKeyboardFocused) Preview(sender, e);
        else return;
        e.Handled = true;
    }

    private void Edited(object sender, System.Windows.Controls.TextChangedEventArgs e)
    {
        Hint.Visibility = Input.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (filling)
        {
            UpdateActions();
            return;
        }
        if (Input.Text.Length == 0) requireInputReview = false;
        // A local edit replaces the offered command. Retain the user's new text.
        FinishPhoneCommand(CommandStatus.Cancelled);
        Cancel();
        CloseSettings();
    }

    private void Fill(string text, bool requireReview = false, bool dictatedLocally = false)
    {
        localVoice.Replace(dictatedLocally);
        requireInputReview = requireReview;
        filling = true;
        Input.Text = text;
        Input.CaretIndex = text.Length;
        filling = false;
    }

    private void ForgetAnswer()
    {
        previous = null;
        AnswerCard.Visibility = Visibility.Collapsed;
        AnswerText.Clear();
    }

    private void FollowAnswer(object sender, RoutedEventArgs e)
    {
        if (previous == null || running != null || review != null) return;
        Cancel();
        Fill("Follow up ");
        Input.Focus();
        Input.CaretIndex = Input.Text.Length;
    }

    private void UpdateRemaining(Review pending)
    {
        var text = $"Ctrl+Enter  ·  {pending.RemainingSeconds}s";
        if (Remaining.Text != text) Remaining.Text = text;
    }

    private static string PreviewCaption(FrontWindow window)
    {
        try
        {
            using var app = Process.GetProcessById((int)window.Pid);
            return $"Preview  ·  {app.ProcessName}";
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            return "Preview in the current window";
        }
    }

    private static void Announce(UIElement element)
    {
        if (!AutomationPeer.ListenerExists(AutomationEvents.LiveRegionChanged)) return;
        UIElementAutomationPeer.CreatePeerForElement(element)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    private void Report(string message)
    {
        if (settings.IsVisible)
        {
            settings.ShowFeedback(message);
            return;
        }
        if (Live.Visibility == Visibility.Visible)
        {
            Live.Reset();
            Live.Visibility = Visibility.Collapsed;
            Surface.Visibility = OptionsButton.Visibility = Actions.Visibility = Visibility.Visible;
            if (IsActive) Input.Focus();
        }
        Status.Text = message;
        MessageScroll.ScrollToTop();
        PreviewHint.Visibility = review == null ? Visibility.Collapsed : Visibility.Visible;
        if (review != null)
        {
            PreviewTarget.Text = PreviewCaption(review.Window);
            UpdateRemaining(review);
        }
        bool showAnswer = previous != null && review == null && message.Length == 0;
        AnswerCard.Visibility = showAnswer ? Visibility.Visible : Visibility.Collapsed;
        if (showAnswer && AnswerText.Text != previous!.Answer)
        {
            AnswerText.Text = previous.Answer;
            AnswerText.ScrollToHome();
        }
        // Only collapse a verbatim preview when the full command fits beside Confirm.
        bool inline = false;
        if (review != null && message == Input.Text)
        {
            var label = new System.Windows.Controls.TextBlock
            {
                Text = message, FontFamily = Input.FontFamily, FontSize = Input.FontSize
            };
            label.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            inline = label.DesiredSize.Width <= Width - 240;
        }
        InlineConfirm.Visibility = inline ? Visibility.Visible : Visibility.Collapsed;
        Details.Visibility = message.Length == 0 || inline ? Visibility.Collapsed : Visibility.Visible;
        Confirm.Visibility = review != null && !inline ? Visibility.Visible : Visibility.Collapsed;
        UpdateActions();
        if (inline) Announce(PreviewTarget);
        else if (message.Length != 0) Announce(Status);
    }

    private void UpdateActions()
    {
        bool active = running != null || review != null || listener != null || speaker != null || gemini != null;
        bool empty = string.IsNullOrWhiteSpace(Input.Text);
        Voice.Visibility = !active && empty ? Visibility.Visible : Visibility.Collapsed;
        Submit.Visibility = !active && !empty ? Visibility.Visible : Visibility.Collapsed;
        Halt.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
        CloseButton.Visibility = active ? Visibility.Collapsed : Visibility.Visible;
    }

    private void ShowActivity(string text, bool microphone = false)
    {
        AnswerCard.Visibility = Visibility.Collapsed;
        Surface.Visibility = OptionsButton.Visibility = Actions.Visibility = Visibility.Collapsed;
        Live.Visibility = Visibility.Visible;
        Live.Start(text, microphone, settings.Animate);
        Announce(Live.Label);
        if (IsActive) Live.StopButton.Focus();
    }

    // A status overlay must never hide duplicate labels from UIA or OCR.
    private void ShowBeside(FrontWindow window, string text)
    {
        var screen = Forms.Screen.FromHandle(window.Handle).WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(this);
        Live.Visibility = Visibility.Visible;
        Live.Measure(new Size(Width, double.PositiveInfinity));
        double height = Math.Ceiling(Live.DesiredSize.Height * dpi.DpiScaleY);
        Live.Visibility = Visibility.Collapsed;
        var area = new Rect(screen.Left, screen.Top, screen.Width, screen.Height);
        var size = new Size(Math.Ceiling(Width * dpi.DpiScaleX), height);
        if (OverlayPosition(area, size, window.Bounds) is not Point point) return;
        ShowActivity(text);
        Left = point.X / dpi.DpiScaleX;
        Top = point.Y / dpi.DpiScaleY;
        ShowActivated = false;
        Show();
        ShowActivated = true;
        // Recheck physical bounds after a possible monitor DPI transition.
        UpdateLayout();
        if (!Native.GetWindowRect(handle, out var bounds)) { Hide(); return; }
        var actual = new Rect(new Point(bounds.Left, bounds.Top), new Point(bounds.Right, bounds.Bottom));
        if (!area.Contains(actual) || actual.IntersectsWith(window.Bounds)) Hide();
    }

    private void StopRecognizer()
    {
        correction.Reset();
        backgroundEar = false;
        var old = listener;
        listener = null; // Queued speech events must see the old session as retired.
        if (old == null) return;
        try { old.RecognizeAsyncCancel(); }
        catch (InvalidOperationException) { /* Already completed. */ }
        finally { old.Dispose(); }
    }

    private void StopGemini()
    {
        var old = gemini;
        gemini = null;
        old?.Dispose();
    }

    private void Cancel(string message = "", CommandStatus? outcome = CommandStatus.Cancelled)
    {
        if (outcome == CommandStatus.Cancelled && (running != null || review != null))
            LocalTiming.Set(activeTiming ?? review?.Timing, TimingStage.Stopped);
        activeTiming = null;
        localVoice.Replace(false);
        if (outcome.HasValue && phoneReceipt != null)
        {
            FinishPhoneCommand(outcome.Value);
            Fill("");
        }
        bool reposition = executing || highlighted != null;
        var work = running;
        running = null;
        work?.Cancel();
        review = null;
        Highlight(null);
        StopRecognizer();
        barge.Reset();
        StopGemini();
        var voice = speaker;
        speaker = null;
        voice?.SpeakAsyncCancelAll();
        voice?.Dispose();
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
        if (reposition && IsVisible) Position();
    }

    private async void Dictate(object sender, RoutedEventArgs e)
    {
        if (settings.LiveVoice.SelectedIndex == 1)
        {
            if (gemini != null) { Cancel("Stopped."); return; }
            await StartGemini();
            return;
        }
        if (listener != null && !backgroundEar)
        {
            listener.RecognizeAsyncStop();
            return;
        }
        Cancel();
        CloseSettings();
        using var work = new CancellationTokenSource();
        running = work;
        var micTiming = LocalTiming.Begin();
        activeTiming = micTiming;
        LocalTiming.Set(micTiming, TimingStage.MicrophoneStart);
        bool hasHypothesis = false;
        ShowActivity("Starting microphone");
        SpeechRecognitionEngine? preparing = null;
        try
        {
            var token = work.Token;
            var window = target?.CurrentOrPanel(handle) == true ? target : null;
            var labelAge = Stopwatch.StartNew();
            var read = window?.SpeechLabelsAsync(token) ?? Task.FromResult<List<Target>>([]);
            var labels = await Task.Run(async () =>
            {
                preparing = new SpeechRecognitionEngine(System.Globalization.CultureInfo.GetCultureInfo("en-US"));
                var initial = await read;
                token.ThrowIfCancellationRequested();
                SpeechTurn.Configure(preparing, initial.Where(t => t.Role != "Edit").Select(t => t.Name));
                return initial;
            }, token);
            token.ThrowIfCancellationRequested();
            var recognizer = preparing!;
            recognizer.SetInputToDefaultAudioDevice();
            var turn = new SpeechTurn();
            string? rejected = null;
            recognizer.SpeechRecognitionRejected += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener == recognizer) rejected = args.Result?.Text;
            });
            recognizer.AudioLevelUpdated += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener == recognizer) Live.Sample(args.AudioLevel);
            });
            recognizer.SpeechHypothesized += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != recognizer) return;
                if (!hasHypothesis)
                {
                    hasHypothesis = true;
                    LocalTiming.Set(micTiming, TimingStage.FirstHypothesis);
                }
                Fill(args.Result.Text, requireReview: true);
                Surface.Visibility = Visibility.Visible;
                if (IsActive) Input.Focus();
                try
                {
                    var command = turn.Receive(args.Result.Text);
                    if (command?.Kind == Operation.Stop) { Fill(""); Cancel("Stopped."); return; }
                }
                catch (InvalidOperationException) { /* Wait for the next hypothesis. */ }
                var match = labelAge.Elapsed < SpeechTurn.RefreshInterval && window?.CurrentOrPanel(handle) == true
                    ? turn.Preview(labels) : null;
                Highlight(match);
                UpdateLayout();
                Position(match?.Box);
            });
            recognizer.RecognizeCompleted += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != recognizer) return;
                var completed = args.Error == null && !args.Cancelled;
                var result = completed ? args.Result : null;
                var lastPartial = Input.Text;
                if (result != null) LocalTiming.Set(micTiming, TimingStage.TranscriptReady);
                else LocalTiming.Set(micTiming, completed ? TimingStage.Failed : TimingStage.Stopped);
                activeTiming = null;
                Cancel();
                Fill("");
                try
                {
                    if (result == null)
                    {
                        var suggestion = completed && window?.CurrentOrPanel(handle) == true
                            ? turn.ReviewSuggestion(rejected, lastPartial, labels) : null;
                        if (suggestion == null) { Report("No speech recognized. Try again."); return; }
                        Fill(suggestion, requireReview: true, dictatedLocally: true);
                        Report("Possible match. Check the words, then press Enter to preview.");
                        return;
                    }
                    var command = turn.Receive(result.Text);
                    if (command == null) { Report("Please repeat the corrected command."); return; }
                    if (command.Kind == Operation.Stop) { Report("Stopped."); return; }
                    if (!VoiceWindowScope.Allows(command.Kind, window?.CurrentOrPanel(handle) == true))
                    {
                        Report("Focus the intended window and speak the command again.");
                        return;
                    }
                    var needsReview = SpeechTurn.RequiresReview(result.Confidence,
                        result.Words.Select(word => word.Confidence), result.Text,
                        result.Alternates.Select(other => other.Text));
                    Fill(result.Text, requireReview: needsReview, dictatedLocally: true);
                    if (requireInputReview)
                    {
                        Report("Check the transcript, then press Enter to preview.");
                        return;
                    }
                    StartPreview(sender, e, micTiming);
                }
                catch (InvalidOperationException error) { Report(error.Message); }
            });
            recognizer.RecognizeAsync(RecognizeMode.Single);
            listener = recognizer;
            preparing = null;
            LocalTiming.Set(micTiming, TimingStage.MicrophoneReady);
            ShowActivity("Listening", microphone: true);
            if (window == null)
            {
                running = null;
                return;
            }
            await turn.TrackAsync(window.SpeechLabelsAsync, (fresh, match) =>
            {
                if (!window.CurrentOrPanel(handle)) { Cancel("Window changed. Preview again."); return; }
                labels = fresh;
                labelAge.Restart();
                if (match?.Box == highlighted) return;
                Highlight(match);
                Position(match?.Box);
            }, token);
        }
        catch (OperationCanceledException) when (work.IsCancellationRequested) { }
        catch (Exception)
        {
            if (running == work) Cancel("Check your microphone and Windows English (US) speech pack.");
        }
        finally { preparing?.Dispose(); }
    }

    private void Preview(object sender, RoutedEventArgs e) => StartPreview(sender, e, null);

    private async void StartPreview(object sender, RoutedEventArgs e, LocalTiming.Round? voiceTiming)
    {
        if (executing || review != null || running != null || string.IsNullOrWhiteSpace(Input.Text)) return;
        if ((listener != null && !backgroundEar) || gemini != null) return;
        var listenForCorrection = localVoice.Take(phoneReceipt != null);
        Cancel(outcome: null);
        CloseSettings();
        using var work = new CancellationTokenSource();
        var token = work.Token;
        running = work;
        var timing = voiceTiming ?? LocalTiming.Begin();
        activeTiming = timing;
        using var timingScope = LocalTiming.Enter(timing);
        LocalTiming.Mark(TimingStage.PreviewStart);
        try
        {
            var command = Command.Parse(Input.Text);
            if (command.Kind == Operation.Stop) { Cancel("Stopped."); return; }
            if (command.Kind is Operation.Ask or Operation.FollowUp)
            {
                if (model == null) throw new InvalidOperationException("Open Settings (Ctrl+,) and connect a model first.");
                if (command.Kind == Operation.Ask) ForgetAnswer();
                else if (previous == null) throw new InvalidOperationException("Ask a question first.");
                if (phoneReceipt != null) phoneReceipt.Status = CommandStatus.Running;
                ShowActivity("Thinking");
                string answer = await model.AskAsync(command.Text, previous, token);
                token.ThrowIfCancellationRequested();
                AnswerHeading.Text = "Answer";
                previous = new(command.Text, answer);
                FinishPhoneCommand(CommandStatus.Completed);
                running = null;
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                Fill("");
                Report("");
                settings.Reveal(AnswerCard);
                Announce(AnswerText);
                if (settings.Speak.IsChecked == true)
                {
                    SpeakAnswer(answer);
                }
                return;
            }

            ForgetAnswer();
            target ??= FrontWindow.Current();
            if (target == null || !target.CurrentOrPanel(handle))
                throw new InvalidOperationException($"Focus a window, then use {shortcut}.");
            var window = target;
            executing = true;
            if (!Native.RegisterHotKey(handle, 2, 0x4000, 0x1B))
                throw new InvalidOperationException("Escape is unavailable. Close the conflicting shortcut.");
            await RestoreTargetAsync(window, token);
            ShowBeside(window, command.Kind == Operation.Task ? "Preparing preview" : "Checking window");

            var proposal = await Review.PrepareAsync(command, window, model, token);
            token.ThrowIfCancellationRequested();
            window.RequireFront();
            proposal.ListenForCorrection = listenForCorrection;
            proposal.Timing = timing;
            LocalTiming.Mark(TimingStage.PreviewReady);
            if (command.CanRunDirectly(settings.ConfirmBeforeRunning.IsChecked != false, requireInputReview,
                proposal.Initial?.Name))
            {
                await RunProposalAsync(proposal, work);
                return;
            }
            Highlight(proposal.Initial ?? proposal.Editor);
            if (command.Kind != Operation.Find) review = proposal;
            if (review != null)
            {
                running = null;
                executing = false;
                Native.UnregisterHotKey(handle, 2);
            }
            Report(review != null ? review.Command.Summary : $"Found “{proposal.Initial!.Name}”");
            if (!IsVisible) Show();
            UpdateLayout();
            Position(proposal.TargetBounds);
            Activate();
            if (review == null)
            {
                FinishPhoneCommand(CommandStatus.Completed);
                LocalTiming.Mark(TimingStage.Completed);
                activeTiming = null;
                await Task.Delay(5000, token);
                if (running != work || token.IsCancellationRequested) return;
                Fill("");
                Cancel();
            }
            else
            {
                settings.Reveal(InlineConfirm.IsVisible ? InlineConfirm : Details);
            }
        }
        catch (Exception error) { EndRun(work, error); }
    }

    private void SpeakAnswer(string answer)
    {
        try
        {
            var voice = new SpeechSynthesizer();
            speaker = voice;
            voice.SpeakCompleted += (_, _) => Dispatcher.InvokeAsync(() =>
            {
                if (speaker != voice) return;
                speaker = null;
                voice.Dispose();
                UpdateActions();
            });
            voice.SpeakAsync(answer);
            UpdateActions();
        }
        catch (Exception)
        {
            speaker?.Dispose();
            speaker = null;
            Report("");
            AnswerHeading.Text = "Answer · Voice playback unavailable";
        }
    }

    private async void Execute(object sender, RoutedEventArgs e)
    {
        if (review == null || running != null) return;
        var proposal = review;
        Cancel(outcome: null);
        activeTiming = proposal.Timing;
        using var timingScope = LocalTiming.Enter(proposal.Timing);
        LocalTiming.Mark(TimingStage.Confirmed);
        using var work = new CancellationTokenSource();
        running = work;
        executing = true;
        try
        {
            if (!proposal.Window.CurrentOrPanel(handle)) throw new InvalidOperationException("Window changed. Preview again.");
            if (!Native.RegisterHotKey(handle, 2, 0x4000, 0x1B)) throw new InvalidOperationException("Escape is unavailable.");
            await RestoreTargetAsync(proposal.Window, work.Token);
            await RunProposalAsync(proposal, work);
        }
        catch (Exception error) { EndRun(work, error); }
    }

    private void EndRun(CancellationTokenSource work, Exception error)
    {
        if (running != work) return;
        LocalTiming.Mark(error is OperationCanceledException ? TimingStage.Stopped : TimingStage.Failed);
        if (barge.Held && error is OperationCanceledException)
        {
            running = null;
            executing = false;
            Native.UnregisterHotKey(handle, 2);
            review = null;
            Highlight(null);
            FinishPhoneCommand(CommandStatus.Cancelled);
            if (target?.CurrentOrPanel(handle) != true)
            {
                Cancel("Window changed. Preview again.");
                Hide();
                return;
            }
            // Keep at most the current local utterance, never the old command.
            if (backgroundEar) correction.Restart();
            Report(backgroundEar ? "Paused · Listening for a correction" : CorrectionHint);
            Position();
            Show();
            Activate();
            Input.Focus();
            return;
        }
        Cancel(Describe(error), CommandStatus.Failed);
    }

    private async Task RunProposalAsync(Review proposal, CancellationTokenSource work)
    {
        try
        {
            LocalTiming.Mark(TimingStage.ExecutionStart);
            if (proposal.Command.Steps != null) Fill("");
            heardWords = false;
            barge.BeginCommand(proposal.Window.Handle.ToInt64(), 1, 1, "desktop");
            proposal.AllowDispatch = () => running == work && !work.IsCancellationRequested && barge.AllowsDispatch;
            if (proposal.ListenForCorrection && phoneReceipt == null) StartLiveEar();
            if (phoneReceipt != null) phoneReceipt.Status = CommandStatus.Running;
            var activity = proposal.Command.Kind switch
            {
                Operation.Type => "Typing",
                Operation.Scroll => "Scrolling",
                Operation.Follow => "Following",
                _ => "Clicking"
            };
            if (Live.IsVisible) Live.Label.Text = activity;
            else ShowBeside(proposal.Window, activity);
            string result = await proposal.RunAsync(message =>
            {
                string text = "BlinkDive   ·   " + message;
                if (running != work) return;
                Live.Label.Text = message;
                tray.Text = text[..Math.Min(60, text.Length)];
            }, work.Token);
            work.Token.ThrowIfCancellationRequested();
            if (running == work)
            {
                Fill("");
                // Return through the same teardown as Stop, including the microphone,
                // global Escape binding and a bar hidden by a full-screen target.
                LocalTiming.Mark(TimingStage.Completed);
                Cancel(result, CommandStatus.Completed);
            }
        }
        finally { if (running == null || running == work) tray.Text = $"BlinkDive   ·   {shortcut}"; }
    }

    private async Task StartGemini()
    {
        if (settings.GeminiKey.Password.Length == 0)
        {
            Report("Enter a Gemini API key in Settings, or choose BlinkDive Live.");
            return;
        }
        Cancel();
        CloseSettings();
        using var work = new CancellationTokenSource();
        running = work;
        ShowActivity("Connecting to Gemini Live");
        var ear = new GeminiEar();
        var turn = new GeminiLiveTurn();
        var original = target?.CurrentOrPanel(handle) == true ? target : null;
        ear.Received += messages => Dispatcher.InvokeAsync(() =>
        {
            if (gemini == ear && !ear.IsFailed) HearGemini(turn, messages, original);
        });
        ear.Failed += message => Dispatcher.InvokeAsync(() =>
        {
            if (gemini != ear) return;
            Fill("");
            Cancel(message);
        });
        try
        {
            gemini = ear;
            work.CancelAfter(TimeSpan.FromSeconds(15));
            await ear.Start(settings.GeminiKey.Password, work.Token);
            work.Token.ThrowIfCancellationRequested();
            if (running == work)
            {
                // The connected ear now owns its lifetime. Never leave a disposed
                // startup token in the slot used by Enter and Stop.
                running = null;
                ShowActivity("Listening · Gemini Live");
            }
        }
        catch (Exception error)
        {
            if (gemini == ear) gemini = null;
            ear.Dispose();
            if (running == work)
                Cancel(error is InvalidOperationException ? error.Message
                    : "Gemini Live is unavailable. Choose BlinkDive Live to continue on this PC.");
        }
    }

    private void HearGemini(GeminiLiveTurn turn, IReadOnlyList<GeminiMessage> messages, FrontWindow? original)
    {
        foreach (var message in messages)
        {
            switch (turn.Receive(message))
            {
                case GeminiLiveDecision.Partial:
                    Fill(turn.Transcript, requireReview: true);
                    Surface.Visibility = Visibility.Visible;
                    break;
                case GeminiLiveDecision.Final:
                    string transcript = turn.Transcript.Trim();
                    StopGemini();
                    Fill(transcript, requireReview: true);
                    if (transcript.Length == 0)
                    {
                        Report("No speech recognized. Try again.");
                        return;
                    }
                    try
                    {
                        var command = Command.Parse(transcript);
                        if (command.Kind == Operation.Stop)
                        {
                            Fill("");
                            Cancel("Stopped.");
                            return;
                        }
                        if (!VoiceWindowScope.Allows(command.Kind, original?.CurrentOrPanel(handle) == true))
                        {
                            Fill("");
                            Cancel("Focus the intended window and speak the command again.");
                            return;
                        }
                        Report("Check the transcript, then press Enter to preview.");
                    }
                    catch (InvalidOperationException error) { Fill(""); Report(error.Message); }
                    return;
                case GeminiLiveDecision.Hold:
                    Fill("");
                    break;
                case GeminiLiveDecision.Freeze:
                    Fill("");
                    Cancel("Gemini Live disconnected. Check the window before trying again.");
                    return;
            }
        }
    }

    private void HoldForSpeech()
    {
        if (!executing) return;
        if (!barge.Held) barge.Activity(LiveGate.Source.User);
        speaker?.SpeakAsyncCancelAll();
        if (!heardWords) Fill("");
        running?.Cancel();
    }

    // One recognizer stays up for the whole desktop run. A second tap is not installed.
    private void StartLiveEar()
    {
        if (listener != null || gemini != null) return;
        SpeechRecognitionEngine? engine = null;
        try
        {
            engine = new SpeechRecognitionEngine(System.Globalization.CultureInfo.GetCultureInfo("en-US"));
            engine.SetInputToDefaultAudioDevice();
            SpeechTurn.Configure(engine, []);
            var turn = new SpeechTurn();
            // Capture a stable identity: engine is cleared on successful ownership
            // transfer. Capturing that variable silently disables interruption.
            var active = engine;
            active.AudioLevelUpdated += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != active || !executing) return;
                if (barge.SamplePercent(args.AudioLevel) == LiveGate.Sample.Onset) HoldForSpeech();
            });
            active.SpeechHypothesized += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != active) return;
                Hear(turn, args.Result?.Text);
            });
            active.SpeechRecognized += (_, args) => Dispatcher.InvokeAsync(() =>
            {
                if (listener != active) return;
                Hear(turn, args.Result?.Text);
                if (listener == active && barge.Held) FinishCorrection();
            });
            engine.RecognizeAsync(RecognizeMode.Multiple);
            listener = engine;
            backgroundEar = true;
            engine = null;
        }
        catch (Exception)
        {
            engine?.Dispose();
        }
    }

    private string CorrectionHint => heardWords
        ? "Paused. Check the words, then press Enter to preview."
        : "Paused. Enter a new command to continue.";

    private void FinishCorrection()
    {
        StopRecognizer();
        if (!executing) Report(CorrectionHint);
    }

    private void Hear(SpeechTurn turn, string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        if (executing) HoldForSpeech();
        heardWords = false;
        Fill("");
        try
        {
            var command = turn.Receive(text);
            if (command?.Kind == Operation.Stop) { Cancel("Stopped."); return; }
            if (command == null) return;
            heardWords = true;
            Fill(text, requireReview: true, dictatedLocally: true);
        }
        catch (InvalidOperationException) { /* Incomplete corrections cannot revive a prior action. */ }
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
        LocalTiming.Mark(TimingStage.ForegroundReady);
    }

    private static string Describe(Exception error) => error switch
    {
        InvalidOperationException => error.Message,
        TimeoutException => "The window took too long to respond.",
        OperationCanceledException => "Operation timed out.",
        _ => "Unable to complete this request. Check the window and try again."
    };
}
