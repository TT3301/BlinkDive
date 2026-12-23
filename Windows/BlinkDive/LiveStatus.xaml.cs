using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;

using System.Windows.Threading;

namespace BlinkDive;

public partial class LiveStatus : UserControl
{
    private static readonly int[] WaveDelaysMs = [0, 120, 240, 80];
    private static readonly string[] ActingVerbs =
    [
        "Cooking…", "Thinking…", "Brewing…", "Crafting…", "Mapping…",
        "Inspecting…", "Navigating…", "Dialing in…", "Wiring…", "Polishing…"
    ];

    private readonly double[] samples = new double[4];
    private readonly DispatcherTimer verbTimer;
    private readonly DispatcherTimer streamTimer;
    private int verbIndex;
    private string fullSubtitle = "";
    private string? pendingSubtitle;
    private bool pendingStream;
    private bool eraseMode;
    private int streamPos;
    private bool animated;
    private bool acting;
    private int language;

    private static string[] GetActingVerbs(int lang) => AppUiLocale.Resolve(lang) switch
    {
        2 => ["思考中…", "查看中…", "處理中…", "定位中…", "執行中…", "整理中…"],
        3 => ["思考中…", "查看中…", "处理中…", "定位中…", "执行中…", "整理中…"],
        _ => ActingVerbs
    };

    public LiveStatus()
    {
        InitializeComponent();
        verbTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1450) };
        verbTimer.Tick += (_, _) =>
        {
            if (!acting) { verbTimer.Stop(); return; }
            var verbs = GetActingVerbs(language);
            verbIndex = (verbIndex + 1) % verbs.Length;
            Label.Text = verbs[verbIndex];
            if (animated)
                Label.BeginAnimation(OpacityProperty, new DoubleAnimation(0.45, 1.0, TimeSpan.FromMilliseconds(220)));
        };
        streamTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(16) };
        streamTimer.Tick += (_, _) =>
        {
            if (eraseMode)
            {
                if (streamPos <= 0)
                {
                    eraseMode = false;
                    if (!string.IsNullOrEmpty(pendingSubtitle))
                    {
                        string next = pendingSubtitle!;
                        bool nextStream = pendingStream;
                        pendingSubtitle = null;
                        pendingStream = false;
                        BeginShowSubtitle(next, nextStream);
                    }
                    else
                    {
                        streamTimer.Stop();
                        fullSubtitle = "";
                        SubtitleText.Text = "";
                        SubtitleCard.BeginAnimation(OpacityProperty, null);
                        SubtitleCard.Opacity = 1;
                        SubtitleCard.Visibility = Visibility.Collapsed;
                    }
                    return;
                }
                int eraseStep = Math.Max(3, (int)Math.Ceiling(fullSubtitle.Length / 10.0));
                streamPos = Math.Max(0, streamPos - eraseStep);
                SubtitleText.Text = fullSubtitle[..streamPos];
                return;
            }
            if (streamPos >= fullSubtitle.Length)
            {
                streamTimer.Stop();
                return;
            }
            // Adaptive chunk size so short replies feel tactile and long replies finish briskly.
            int step = fullSubtitle.Length > 180 ? 5 : (fullSubtitle.Length > 80 ? 3 : 2);
            streamPos = Math.Min(fullSubtitle.Length, streamPos + step);
            SubtitleText.Text = fullSubtitle[..streamPos];
        };
    }

    public void ShowSubtitle(string? text, bool stream = false)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            pendingSubtitle = null;
            pendingStream = false;
            if (SubtitleCard.Visibility == Visibility.Visible && SubtitleText.Text.Length > 0 && animated)
            {
                if (!eraseMode)
                {
                    eraseMode = true;
                    fullSubtitle = SubtitleText.Text;
                    streamPos = fullSubtitle.Length;
                    SubtitleCard.BeginAnimation(OpacityProperty, new DoubleAnimation(1.0, 0.25, TimeSpan.FromMilliseconds(180))
                    {
                        EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn }
                    });
                    streamTimer.Start();
                }
                return;
            }
            streamTimer.Stop();
            eraseMode = false;
            fullSubtitle = "";
            streamPos = 0;
            SubtitleCard.BeginAnimation(OpacityProperty, null);
            SubtitleCard.Opacity = 1;
            SubtitleCard.Visibility = Visibility.Collapsed;
            SubtitleText.Text = "";
            return;
        }

        string next = text.Trim();
        // If replacing already-visible text while animated, rapidly erase the old text first, then stream the new!
        if (SubtitleCard.Visibility == Visibility.Visible && SubtitleText.Text.Length > 0 && animated &&
            !string.Equals(next, fullSubtitle, StringComparison.Ordinal))
        {
            pendingSubtitle = next;
            pendingStream = stream;
            if (!eraseMode)
            {
                eraseMode = true;
                fullSubtitle = SubtitleText.Text;
                streamPos = fullSubtitle.Length;
                SubtitleCard.BeginAnimation(OpacityProperty, new DoubleAnimation(1.0, 0.45, TimeSpan.FromMilliseconds(150)));
                streamTimer.Start();
            }
            return;
        }

        pendingSubtitle = null;
        BeginShowSubtitle(next, stream);
    }

    private void BeginShowSubtitle(string next, bool stream)
    {
        streamTimer.Stop();
        eraseMode = false;
        fullSubtitle = next;
        SubtitleCard.Visibility = Visibility.Visible;
        SubtitleCard.BeginAnimation(OpacityProperty, null);
        SubtitleCard.Opacity = 1;
        if (animated)
        {
            var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
            SubtitleCard.BeginAnimation(OpacityProperty, new DoubleAnimation(0.0, 1.0, TimeSpan.FromMilliseconds(180)) { EasingFunction = ease });
            if (SubtitleCard.RenderTransform is TranslateTransform tt)
                tt.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(6, 0, TimeSpan.FromMilliseconds(200)) { EasingFunction = ease });
        }
        if (stream && animated && fullSubtitle.Length > 4)
        {
            streamPos = 0;
            SubtitleText.Text = "";
            streamTimer.Start();
        }
        else
        {
            streamPos = fullSubtitle.Length;
            SubtitleText.Text = fullSubtitle;
        }
    }

    public void ResetSubtitle() => ShowSubtitle(null);

    public void SetStopButtonHint(string tooltip, string? automationName = null)
    {
        StopButton.ToolTip = tooltip;
        System.Windows.Automation.AutomationProperties.SetName(StopButton, automationName ?? tooltip);
    }

    public void ApplyCustomization(int iconColorIndex, int topperStyle, int appLanguage = 0)
    {
        language = appLanguage;
        var stop = AppUiLocale.T(language, "Stop", "停止", "停止");
        StopButton.ToolTip = $"{stop} (Esc)";
        System.Windows.Automation.AutomationProperties.SetName(StopButton, stop);
        MarkRing.Fill = IconColorPalette.GetBrush(iconColorIndex);
        MarkGlyph.Fill = IconColorPalette.Get(iconColorIndex).UsesDarkGlyph ? Brushes.Black : Brushes.White;

        var topper = BarTopperFactory.Build(topperStyle, scale: 0.92);
        HudTopperHost.Content = topper;
        HudTopperHost.Visibility = topper != null ? Visibility.Visible : Visibility.Collapsed;
    }

    public void Start(string message, bool microphone, bool animate)
    {
        if (microphone) ShowListening(message, animate);
        else ShowActing(message, animate);
    }

    public void ShowListening(string message, bool animate)
    {
        verbTimer.Stop();
        Label.BeginAnimation(OpacityProperty, null);
        Label.Opacity = 1;
        bool alreadyListening = !acting && Meter.Visibility == Visibility.Visible && animated == animate;
        if (!animate && animated) ResetMotion();
        acting = false;
        Label.Text = message == "Listening…" ? AppUiLocale.T(language, message, "正在聆聽…", "正在聆听…") : message;
        if (alreadyListening) return;
        ControlActionBtn.Visibility = Visibility.Collapsed;
        Meter.Visibility = Visibility.Visible;
        ActDot.Visibility = Visibility.Collapsed;
        ActDot.BeginAnimation(OpacityProperty, null);
        ActDot.Opacity = 1;
        PlayEntrance(animate);
        if (!animate)
        {
            foreach (Border bar in Meter.Children)
            {
                bar.BeginAnimation(HeightProperty, null);
                bar.Height = 8;
            }
            return;
        }

        Breathe(1.0, 1.06, 800);
        PulseAura(Color.FromRgb(56, 189, 248), 0.72, 1.24, 920);
        for (int i = 0; i < Meter.Children.Count && i < WaveDelaysMs.Length; i++)
        {
            var wave = new DoubleAnimation(5, 16, TimeSpan.FromMilliseconds(450))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                BeginTime = TimeSpan.FromMilliseconds(WaveDelaysMs[i]),
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            };
            ((Border)Meter.Children[i]).BeginAnimation(HeightProperty, wave);
        }
    }

    public void ShowActing(string message, bool animate)
    {
        if (!animate && animated) ResetMotion();
        bool firstActing = !acting;
        acting = true;
        bool useRotatingVerbs = string.IsNullOrWhiteSpace(message);
        if (useRotatingVerbs && animate)
        {
            if (!verbTimer.IsEnabled)
            {
                var verbs = GetActingVerbs(language);
                verbIndex = (verbIndex + 1) % verbs.Length;
                Label.Text = verbs[verbIndex];
                verbTimer.Start();
            }
        }
        else
        {
            verbTimer.Stop();
            Label.Text = string.IsNullOrWhiteSpace(message)
                ? AppUiLocale.T(language, "Working…", "處理中…", "处理中…")
                : message;
        }
        ControlActionBtn.Visibility = Visibility.Collapsed;
        Meter.Visibility = Visibility.Collapsed;
        foreach (Border bar in Meter.Children)
        {
            bar.BeginAnimation(HeightProperty, null);
            bar.Height = 6;
        }
        ActDot.Fill = new SolidColorBrush(Color.FromRgb(62, 207, 142));
        ActDot.Visibility = Visibility.Visible;
        if (!animated && animate) PlayEntrance(true);
        animated = animate;
        if (!animate) return;

        if (firstActing && Pill.RenderTransform is ScaleTransform expand)
        {
            var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
            expand.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.86, 1.0, TimeSpan.FromMilliseconds(280))
            {
                EasingFunction = ease
            });
            Pill.BeginAnimation(OpacityProperty, new DoubleAnimation(0.55, 1.0, TimeSpan.FromMilliseconds(240))
            {
                EasingFunction = ease
            });
        }

        Breathe(1.0, 1.04, 520);
        PulseAura(Color.FromRgb(62, 207, 142), 0.55, 1.18, 660);
        var pulse = new DoubleAnimation(0.35, 1.0, TimeSpan.FromMilliseconds(420))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
        };
        ActDot.BeginAnimation(OpacityProperty, pulse);
    }

    public void ShowControlHint(string message, bool animate)
    {
        verbTimer.Stop();
        acting = true;
        Label.Text = message;
        Meter.Visibility = Visibility.Collapsed;
        ActDot.Fill = new SolidColorBrush(Color.FromRgb(56, 189, 248));
        ActDot.Visibility = Visibility.Visible;
        ControlActionBtn.Visibility = Visibility.Collapsed;
        animated = animate;
        if (animate) PulseAura(Color.FromRgb(56, 189, 248), 0.85, 1.28, 720);
    }

    public void ShowPaused(string message, bool animate)
    {
        verbTimer.Stop();
        acting = false;
        Label.Text = message;
        Meter.Visibility = Visibility.Collapsed;
        ActDot.BeginAnimation(OpacityProperty, null);
        ActDot.Opacity = 1;
        ActDot.Fill = new SolidColorBrush(Color.FromRgb(245, 158, 11));
        ActDot.Visibility = Visibility.Visible;
        ControlActionBtn.Content = AppUiLocale.T(language, "Resume", "繼續", "继续");
        ControlActionBtn.Background = new SolidColorBrush(Color.FromRgb(217, 119, 6));
        ControlActionBtn.Tag = "resume";
        ControlActionBtn.Visibility = Visibility.Visible;
        animated = animate;
        if (animate) PulseAura(Color.FromRgb(245, 158, 11), 0.52, 1.14, 1100);
    }

    public void ShowStopped(bool animate)
    {
        Reset();
        Label.Text = AppUiLocale.T(language, "Stopped.", "已停止", "已停止");
        if (!animate) return;
        RootStack.BeginAnimation(OpacityProperty, new DoubleAnimation(1, 0.15, TimeSpan.FromMilliseconds(260))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn }
        });
    }

    public void Sample(int level)
    {
        if (!animated || Meter.Visibility != Visibility.Visible) return;
        double normalized = Math.Clamp(level / 42.0, 0, 1);
        Array.Copy(samples, 1, samples, 0, samples.Length - 1);
        samples[^1] = normalized;
        for (int index = 0; index < samples.Length && index < Meter.Children.Count; index++)
        {
            var bar = (Border)Meter.Children[index];
            bar.BeginAnimation(HeightProperty, null);
            bar.Height = 5 + 11 * Math.Max(samples[index], normalized * 0.55);
        }
    }

    public void Reset()
    {
        verbTimer.Stop();
        streamTimer.Stop();
        eraseMode = false;
        pendingSubtitle = null;
        pendingStream = false;
        ControlActionBtn.Visibility = Visibility.Collapsed;
        Label.BeginAnimation(OpacityProperty, null);
        Label.Opacity = 1;
        SubtitleCard.BeginAnimation(OpacityProperty, null);
        SubtitleCard.Opacity = 1;
        SubtitleCard.Visibility = Visibility.Collapsed;
        SubtitleText.Text = "";
        fullSubtitle = "";
        streamPos = 0;
        ResetMotion();
        ActDot.Visibility = Visibility.Collapsed;
        Meter.Visibility = Visibility.Collapsed;
        Array.Clear(samples);
        animated = false;
        acting = false;
        foreach (Border bar in Meter.Children)
        {
            bar.BeginAnimation(HeightProperty, null);
            bar.Height = 6;
        }
    }

    private void ResetMotion()
    {
        var scale = (ScaleTransform)Mark.RenderTransform;
        scale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
        scale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
        scale.ScaleX = 1;
        scale.ScaleY = 1;
        if (RootStack.RenderTransform is TranslateTransform drop)
        {
            drop.BeginAnimation(TranslateTransform.YProperty, null);
            drop.Y = 0;
        }
        RootStack.BeginAnimation(OpacityProperty, null);
        RootStack.Opacity = 1;
        if (Pill.RenderTransform is ScaleTransform expand)
        {
            expand.BeginAnimation(ScaleTransform.ScaleXProperty, null);
            expand.ScaleX = 1;
        }
        Pill.BeginAnimation(OpacityProperty, null);
        Pill.Opacity = 1;
        ActDot.BeginAnimation(OpacityProperty, null);
        ActDot.Opacity = 1;
        MarkAura.BeginAnimation(OpacityProperty, null);
        MarkAura.Opacity = 0;
        if (MarkAura.RenderTransform is ScaleTransform auraScale)
        {
            auraScale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
            auraScale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
            auraScale.ScaleX = 1;
            auraScale.ScaleY = 1;
        }
    }

    private void PulseAura(Color color, double peakOpacity, double peakScale, int halfMs)
    {
        var brush = new RadialGradientBrush();
        brush.GradientStops.Add(new GradientStop(Color.FromArgb(170, color.R, color.G, color.B), 0.15));
        brush.GradientStops.Add(new GradientStop(Color.FromArgb(72, color.R, color.G, color.B), 0.62));
        brush.GradientStops.Add(new GradientStop(Color.FromArgb(0, color.R, color.G, color.B), 1.0));
        MarkAura.Fill = brush;

        var ease = new SineEase { EasingMode = EasingMode.EaseInOut };
        MarkAura.BeginAnimation(OpacityProperty, new DoubleAnimation(0.18, peakOpacity, TimeSpan.FromMilliseconds(halfMs))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = ease
        });
        if (MarkAura.RenderTransform is ScaleTransform auraScale)
        {
            var scaleAnim = new DoubleAnimation(0.96, peakScale, TimeSpan.FromMilliseconds(halfMs))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = ease
            };
            auraScale.BeginAnimation(ScaleTransform.ScaleXProperty, scaleAnim);
            auraScale.BeginAnimation(ScaleTransform.ScaleYProperty, scaleAnim);
        }
    }

    private void PlayEntrance(bool animate)
    {
        animated = animate;
        if (!animate) return;
        if (RootStack.RenderTransform is TranslateTransform drop)
        {
            var dropEase = new CubicEase { EasingMode = EasingMode.EaseOut };
            drop.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(-16, 0, TimeSpan.FromMilliseconds(460))
            {
                EasingFunction = dropEase
            });
            RootStack.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(320))
            {
                EasingFunction = dropEase
            });
        }
    }

    private void Breathe(double from, double to, int halfMs)
    {
        var breathe = new DoubleAnimation(from, to, TimeSpan.FromMilliseconds(halfMs))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
        };
        var scale = (ScaleTransform)Mark.RenderTransform;
        scale.BeginAnimation(ScaleTransform.ScaleXProperty, breathe);
        scale.BeginAnimation(ScaleTransform.ScaleYProperty, breathe);
    }
}
