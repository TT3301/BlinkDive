using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace BlinkDive;

internal sealed record ActionRecord(
    string Id,
    string Command,
    bool Ok,
    bool Verified,
    bool ScreenChanged,
    double PixelDiffPercent,
    bool TitleChanged,
    string TitleBefore,
    string TitleAfter,
    string BeforeHash,
    string AfterHash,
    string Message,
    string? Reason,
    long ElapsedMs,
    long? WindowHwnd,
    string? WindowProcess,
    DateTimeOffset Timestamp);

internal sealed class ControlSession
{
    private const int MaxHistory = 20;
    private readonly object gate = new();
    private readonly Queue<ActionRecord> history = new();
    private SessionHud? hud;
    private bool active;

    public string? SessionId { get; private set; }
    public string Scope { get; private set; } = "desktop";
    public nint? TargetHwnd { get; private set; }
    public uint? TargetPid { get; private set; }
    public string? TargetProcess { get; private set; }
    public string? TargetTitle { get; private set; }
    public DateTimeOffset? ExpiresAt { get; private set; }
    public int ActionCount { get; private set; }
    public ActionRecord? LastAction { get; private set; }

    public bool IsActive
    {
        get
        {
            bool shouldEnd = false;
            lock (gate)
            {
                if (!active || ExpiresAt == null) return false;
                if (DateTimeOffset.UtcNow >= ExpiresAt.Value)
                    shouldEnd = true;
                else if (Scope == "window" && TargetHwnd.HasValue && !Native.IsWindow(TargetHwnd.Value))
                    shouldEnd = true;
                else
                    return true;
            }
            if (shouldEnd) End();
            return false;
        }
    }

    public int RemainingSeconds =>
        !IsActive || ExpiresAt == null ? 0 : Math.Max(0, (int)Math.Ceiling((ExpiresAt.Value - DateTimeOffset.UtcNow).TotalSeconds));

    public void Start(string scope, FrontWindow? target, TimeSpan ttl)
    {
        End();
        SessionHud newHud;
        lock (gate)
        {
            SessionId = Guid.NewGuid().ToString("N")[..12];
            Scope = scope;
            TargetHwnd = target?.Handle;
            TargetPid = target?.Pid;
            TargetProcess = target?.ProcessName;
            TargetTitle = target?.Title;
            ExpiresAt = DateTimeOffset.UtcNow.Add(ttl);
            ActionCount = 0;
            active = true;
            newHud = new SessionHud(this);
            hud = newHud;
        }
        newHud.Show();
    }

    public void SelectWindow(FrontWindow target)
    {
        SessionHud? currentHud;
        lock (gate)
        {
            if (Scope == "window" && active && TargetHwnd.HasValue && TargetHwnd.Value != target.Handle)
                throw new InvalidOperationException("This session is locked to another window. Start a desktop session to switch windows.");
            TargetHwnd = target.Handle;
            TargetPid = target.Pid;
            TargetProcess = target.ProcessName;
            TargetTitle = target.Title;
            currentHud = hud;
        }
        currentHud?.RefreshLabel();
    }

    public FrontWindow? ResolveTargetWindow(long? requestedHwnd)
    {
        if (requestedHwnd is > 0)
        {
            var requested = FrontWindow.ReadAllowMinimized((nint)requestedHwnd.Value)
                ?? throw new InvalidOperationException($"Window {requestedHwnd.Value} is not available.");
            if (Scope == "window" && IsActive && TargetHwnd.HasValue && requested.Handle != TargetHwnd.Value)
                throw new InvalidOperationException("Requested window is outside this window-scoped session.");
            return requested;
        }
        if (TargetHwnd.HasValue && Native.IsWindow(TargetHwnd.Value))
            return FrontWindow.ReadAllowMinimized(TargetHwnd.Value);
        return FrontWindow.Current();
    }

    public bool Allows(FrontWindow window)
    {
        if (!IsActive) return false;
        if (Scope == "desktop") return true;
        return TargetHwnd.HasValue && TargetPid.HasValue &&
               window.Handle == TargetHwnd.Value && window.Pid == TargetPid.Value;
    }

    public void Record(ActionRecord entry)
    {
        lock (gate)
        {
            LastAction = entry;
            if (entry.Ok) ActionCount++;
            history.Enqueue(entry);
            while (history.Count > MaxHistory) history.Dequeue();
        }
        hud?.RefreshLabel();
    }

    public object StatusPayload(int historyLimit = 5)
    {
        bool isActive = IsActive;
        ActionRecord[] recent;
        lock (gate)
        {
            recent = history.Reverse().Take(Math.Clamp(historyLimit, 0, MaxHistory)).ToArray();
        }
        return new
        {
            active = isActive,
            sessionId = isActive ? SessionId : null,
            scope = isActive ? Scope : null,
            targetHwnd = TargetHwnd?.ToInt64(),
            targetProcess = TargetProcess,
            targetTitle = TargetTitle,
            expiresAt = isActive ? ExpiresAt : null,
            remainingSeconds = RemainingSeconds,
            actionCount = ActionCount,
            lastAction = LastAction,
            history = recent
        };
    }

    public void End()
    {
        SessionHud? oldHud;
        lock (gate)
        {
            active = false;
            SessionId = null;
            ExpiresAt = null;
            oldHud = hud;
            hud = null;
        }
        if (oldHud != null && !oldHud.Dispatcher.HasShutdownStarted && !oldHud.Dispatcher.HasShutdownFinished)
        {
            if (oldHud.Dispatcher.CheckAccess())
            {
                if (oldHud.IsLoaded) oldHud.Close();
            }
            else
            {
                oldHud.Dispatcher.BeginInvoke(() =>
                {
                    if (oldHud.IsLoaded) oldHud.Close();
                });
            }
        }
    }
}

internal sealed class SessionGrantWindow : Window
{
    private readonly TaskCompletionSource<bool> decision = new(TaskCreationOptions.RunContinuationsAsynchronously);

    private static Button ActionButton(string text, Brush background, Brush foreground, bool bold, Thickness padding, double minWidth, bool border = false)
    {
        var template = new ControlTemplate(typeof(Button));
        var frame = new FrameworkElementFactory(typeof(Border));
        frame.Name = "Frame";
        frame.SetValue(Border.CornerRadiusProperty, new CornerRadius(5));
        frame.SetValue(Border.BackgroundProperty, background);
        frame.SetValue(Border.PaddingProperty, padding);
        if (border)
        {
            frame.SetValue(Border.BorderBrushProperty, new SolidColorBrush(Color.FromArgb(34, 255, 255, 255)));
            frame.SetValue(Border.BorderThicknessProperty, new Thickness(1));
        }
        var content = new FrameworkElementFactory(typeof(ContentPresenter));
        content.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
        content.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
        frame.AppendChild(content);
        template.VisualTree = frame;

        var hover = new Trigger { Property = IsMouseOverProperty, Value = true };
        hover.Setters.Add(new Setter(UIElement.OpacityProperty, 0.88));
        template.Triggers.Add(hover);

        return new Button
        {
            Content = text,
            Foreground = foreground,
            FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
            FontSize = 13,
            MinWidth = minWidth,
            Cursor = Cursors.Hand,
            Template = template
        };
    }

    private SessionGrantWindow(string scope, FrontWindow? target, int ttlMinutes, string? reason)
    {
        Title = "BlinkDive · Authorize AI Control";
        Width = 492;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI, Microsoft JhengHei UI");
        FontSize = 13.5;

        var card = new Border
        {
            Margin = new Thickness(22, 16, 22, 26),
            CornerRadius = new CornerRadius(10),
            Background = new SolidColorBrush(Color.FromRgb(26, 26, 26)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(36, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            RenderTransformOrigin = new Point(0.5, 0.5),
            RenderTransform = new TransformGroup
            {
                Children = [new ScaleTransform(1, 1), new TranslateTransform(0, 0)]
            },
            Effect = new DropShadowEffect
            {
                BlurRadius = 26,
                Direction = 270,
                ShadowDepth = 8,
                Opacity = 0.42,
                Color = Colors.Black
            }
        };
        card.MouseLeftButtonDown += (_, e) => { if (e.ButtonState == MouseButtonState.Pressed) DragMove(); };

        var outer = new StackPanel();
        var body = new StackPanel { Margin = new Thickness(22, 20, 22, 16) };

        var header = new DockPanel { Margin = new Thickness(0, 0, 0, 14) };
        var badge = new Image
        {
            Source = new System.Windows.Media.Imaging.BitmapImage(new Uri("pack://application:,,,/BlinkDive;component/Bird.png")),
            Width = 30,
            Height = 30,
            Margin = new Thickness(0, 0, 12, 0)
        };
        RenderOptions.SetBitmapScalingMode(badge, BitmapScalingMode.HighQuality);
        DockPanel.SetDock(badge, Dock.Left);
        header.Children.Add(badge);

        var titles = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        titles.Children.Add(new TextBlock
        {
            Text = "Allow BlinkDive control session?",
            FontSize = 15.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = Brushes.White
        });
        titles.Children.Add(new TextBlock
        {
            Text = "Approve once to run multi-step actions without per-step popups",
            FontSize = 12,
            Foreground = new SolidColorBrush(Color.FromRgb(163, 163, 163)),
            Margin = new Thickness(0, 2, 0, 0)
        });
        header.Children.Add(titles);
        body.Children.Add(header);

        string scopeLabel = scope == "desktop"
            ? "All desktop windows & apps (launch, switch, click, scroll, type, shortcuts)"
            : $"Single window: {target?.ProcessName} · {target?.Title}";

        var infoCard = new Border
        {
            Background = new SolidColorBrush(Color.FromRgb(18, 18, 18)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(24, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(6),
            Padding = new Thickness(14, 11, 14, 11),
            Margin = new Thickness(0, 0, 0, 12)
        };
        var infoStack = new StackPanel();
        infoStack.Children.Add(InfoRow("SCOPE", scopeLabel));
        infoStack.Children.Add(new Border
        {
            Height = 1,
            Background = new SolidColorBrush(Color.FromArgb(20, 255, 255, 255)),
            Margin = new Thickness(0, 9, 0, 9)
        });
        infoStack.Children.Add(InfoRow("DURATION", $"{ttlMinutes} minute{(ttlMinutes == 1 ? "" : "s")} · auto-expires"));
        if (!string.IsNullOrWhiteSpace(reason))
        {
            infoStack.Children.Add(new Border
            {
                Height = 1,
                Background = new SolidColorBrush(Color.FromArgb(20, 255, 255, 255)),
                Margin = new Thickness(0, 9, 0, 9)
            });
            infoStack.Children.Add(InfoRow("REQUEST REASON", reason.Trim()));
        }
        infoCard.Child = infoStack;
        body.Children.Add(infoCard);

        body.Children.Add(new TextBlock
        {
            Text = "Password fields stay strictly blocked. Click Stop on the corner badge or double-tap Esc anytime to end control immediately.",
            TextWrapping = TextWrapping.Wrap,
            Foreground = new SolidColorBrush(Color.FromRgb(163, 163, 163)),
            FontSize = 12,
            LineHeight = 17.5
        });

        outer.Children.Add(body);

        // Authentic Windows 11 ContentDialog footer action strip
        var footer = new Border
        {
            Background = new SolidColorBrush(Color.FromRgb(20, 20, 20)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(20, 255, 255, 255)),
            BorderThickness = new Thickness(0, 1, 0, 0),
            CornerRadius = new CornerRadius(0, 0, 10, 10),
            Padding = new Thickness(20, 13, 20, 13)
        };
        var buttons = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right
        };
        var deny = ActionButton("Deny", new SolidColorBrush(Color.FromRgb(36, 36, 36)),
            new SolidColorBrush(Color.FromRgb(220, 220, 220)), false, new Thickness(16, 7, 16, 7), 84, border: true);
        deny.Margin = new Thickness(0, 0, 8, 0);
        var allow = ActionButton("Allow session", Brushes.White,
            new SolidColorBrush(Color.FromRgb(10, 10, 10)), true, new Thickness(18, 7, 18, 7), 124);
        allow.IsDefault = true;
        deny.IsCancel = true;
        deny.Click += (_, _) => { decision.TrySetResult(false); Close(); };
        allow.Click += (_, _) => { decision.TrySetResult(true); Close(); };
        buttons.Children.Add(deny);
        buttons.Children.Add(allow);
        footer.Child = buttons;
        outer.Children.Add(footer);

        card.Child = outer;
        Content = card;

        Loaded += (_, _) =>
        {
            if (!SystemParameters.ClientAreaAnimation || SystemParameters.HighContrast) return;
            var group = (TransformGroup)card.RenderTransform;
            var scale = (ScaleTransform)group.Children[0];
            var shift = (TranslateTransform)group.Children[1];
            var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
            var duration = TimeSpan.FromMilliseconds(200);
            scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.96, 1, duration) { EasingFunction = ease });
            scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(0.96, 1, duration) { EasingFunction = ease });
            shift.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(10, 0, duration) { EasingFunction = ease });
            card.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(160)) { EasingFunction = ease });
        };
        Closing += (_, _) => decision.TrySetResult(false);
    }

    private static StackPanel InfoRow(string label, string value)
    {
        var panel = new StackPanel();
        panel.Children.Add(new TextBlock
        {
            Text = label,
            FontSize = 10.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(Color.FromRgb(138, 138, 138)),
            Margin = new Thickness(0, 0, 0, 3)
        });
        panel.Children.Add(new TextBlock
        {
            Text = value,
            TextWrapping = TextWrapping.Wrap,
            FontSize = 13,
            Foreground = new SolidColorBrush(Color.FromRgb(245, 245, 245))
        });
        return panel;
    }

    internal static async Task<bool> PromptAsync(string scope, FrontWindow? target, int ttlMinutes, string? reason, CancellationToken token)
    {
        var dialog = new SessionGrantWindow(scope, target, ttlMinutes, reason);
        using var cancel = token.Register(() => dialog.Dispatcher.InvokeAsync(() =>
        {
            dialog.decision.TrySetResult(false);
            if (dialog.IsLoaded) dialog.Close();
        }));
        dialog.Show();
        dialog.Activate();
        bool allowed = await dialog.decision.Task;
        if (dialog.IsVisible) dialog.Hide();
        return allowed;
    }
}

internal sealed class SessionHud : Window
{
    private readonly ControlSession session;
    private readonly TextBlock label;
    private readonly Ellipse liveDot;
    private readonly DispatcherTimer timer;

    public SessionHud(ControlSession session)
    {
        this.session = session;
        Title = "BlinkDive AI Active";
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ShowActivated = false;
        ShowInTaskbar = false;
        Topmost = true;
        ResizeMode = ResizeMode.NoResize;
        SizeToContent = SizeToContent.WidthAndHeight;

        var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        liveDot = new Ellipse
        {
            Width = 7,
            Height = 7,
            Fill = new SolidColorBrush(Color.FromRgb(62, 207, 142)),
            Margin = new Thickness(2, 0, 8, 0),
            VerticalAlignment = VerticalAlignment.Center
        };
        label = new TextBlock
        {
            Foreground = Brushes.White,
            FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI, Microsoft JhengHei UI"),
            FontSize = 12.5,
            FontWeight = FontWeights.Medium,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 10, 0)
        };

        var stopTemplate = new ControlTemplate(typeof(Button));
        var stopBorder = new FrameworkElementFactory(typeof(Border));
        stopBorder.SetValue(Border.WidthProperty, 22.0);
        stopBorder.SetValue(Border.HeightProperty, 22.0);
        stopBorder.SetValue(Border.CornerRadiusProperty, new CornerRadius(11));
        stopBorder.SetValue(Border.BackgroundProperty, Brushes.White);
        var sq = new FrameworkElementFactory(typeof(Rectangle));
        sq.SetValue(Rectangle.WidthProperty, 8.0);
        sq.SetValue(Rectangle.HeightProperty, 8.0);
        sq.SetValue(Rectangle.RadiusXProperty, 1.5);
        sq.SetValue(Rectangle.RadiusYProperty, 1.5);
        sq.SetValue(Rectangle.FillProperty, new SolidColorBrush(Color.FromRgb(16, 16, 16)));
        sq.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Center);
        sq.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        stopBorder.AppendChild(sq);
        stopTemplate.VisualTree = stopBorder;

        var stop = new Button
        {
            ToolTip = "Stop session",
            Cursor = Cursors.Hand,
            Template = stopTemplate
        };
        stop.Click += (_, _) => session.End();
        row.Children.Add(liveDot);
        row.Children.Add(label);
        row.Children.Add(stop);

        var pill = new Border
        {
            Margin = new Thickness(16, 12, 16, 18),
            CornerRadius = new CornerRadius(18),
            Background = new SolidColorBrush(Color.FromArgb(240, 16, 16, 16)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(38, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(12, 6, 7, 6),
            Effect = new DropShadowEffect
            {
                BlurRadius = 20,
                Direction = 270,
                ShadowDepth = 6,
                Opacity = 0.36,
                Color = Colors.Black
            },
            Child = row
        };
        Content = pill;

        timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        timer.Tick += (_, _) =>
        {
            if (!session.IsActive)
            {
                timer.Stop();
                if (IsLoaded) Close();
                return;
            }
            RefreshLabel();
        };
        Loaded += (_, _) =>
        {
            if (!SystemParameters.ClientAreaAnimation || SystemParameters.HighContrast) return;
            pill.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(200)));
            liveDot.BeginAnimation(OpacityProperty, new DoubleAnimation(0.4, 1.0, TimeSpan.FromMilliseconds(750))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever
            });
        };
        Closed += (_, _) => timer.Stop();
        RefreshLabel();
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        nint handle = new WindowInteropHelper(this).Handle;
        Native.SetWindowLongPtrW(handle, -20, Native.GetWindowLongPtrW(handle, -20) | 0x08000000);
        HwndSource.FromHwnd(handle).AddHook((nint _, int msg, nint _, nint _, ref bool handled) =>
        {
            if (msg != 0x21) return 0;
            handled = true;
            return 3; // MA_NOACTIVATE
        });
        PlaceBottomRight();
        timer.Start();
    }

    internal void RefreshLabel()
    {
        Dispatcher.InvokeAsync(() =>
        {
            var remaining = TimeSpan.FromSeconds(session.RemainingSeconds);
            string target = string.IsNullOrWhiteSpace(session.TargetProcess) ? session.Scope : session.TargetProcess!;
            label.Text = $"AI control · {target} · {remaining:mm\\:ss}";
            UpdateLayout();
            PlaceBottomRight();
        });
    }

    private void PlaceBottomRight()
    {
        var area = SystemParameters.WorkArea;
        Left = area.Right - ActualWidth - 12;
        Top = area.Bottom - ActualHeight - 12;
    }
}
