using System.Runtime.InteropServices;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using System.Windows.Threading;
using Microsoft.Win32;

namespace BlinkDive;

public partial class StartSetup : Window
{
    private const int BarCount = 16;
    private const int TotalSteps = 4;

    private enum MicPermissionState
    {
        Allowed,
        DeniedSystem,
        DeniedDesktopApps,
        NoDevice
    }

    [DllImport("winmm.dll")]
    private static extern int waveInGetNumDevs();

    private readonly bool previewOnly;
    private readonly Grid[] steps;
    private readonly Border[] dots;
    private readonly Border[] waveBars = new Border[BarCount];
    private readonly double[] barLevels = new double[BarCount];
    private readonly DispatcherTimer micPollTimer;

    private int stepIndex;
    private int selectedVoiceEngine;
    private RemoteVoiceRecorder? micTester;
    private CancellationTokenSource? micTestCts;
    private MicPermissionState lastMicState = MicPermissionState.Allowed;
    private bool userForcedGuide;
    private bool permAnimRunning;
    private Storyboard? permGuideStoryboard;

    public StartSetup(bool previewOnly = false)
    {
        this.previewOnly = previewOnly;
        InitializeComponent();

        steps = [Step0, Step1, Step2, Step3];
        dots = [Dot0, Dot1, Dot2, Dot3];
        micPollTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1200) };
        micPollTimer.Tick += (_, _) => RefreshMicPermission(fromPoll: true);

        BuildWaveformBars();

        ContinuousToggle.IsChecked = Preferences.Read("ContinuousVoice", 1) == 1;
        selectedVoiceEngine = Math.Clamp(Preferences.Read("LiveVoice", 0), 0, 2);
        RefreshEngineCards();
        RefreshMicPermission(fromPoll: false);
        UpdateStepVisuals(animate: false);
        SetupSnow.IsEnabledSnow = Preferences.Read("ChristmasSnow", 0) == 1;
        Loaded += (_, _) => PlayAmbientAndEntrance();
    }

    private void PlayAmbientAndEntrance()
    {
        if (!SystemParameters.ClientAreaAnimation) return;
        // Soft breathing ambient spotlight (Grok Build / Cursor obsidian glow)
        var glowPulse = new DoubleAnimation(0.55, 1.0, TimeSpan.FromMilliseconds(3200))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
        };
        TopGlow.BeginAnimation(OpacityProperty, glowPulse);
        // Subtle window entrance fade
        BeginAnimation(OpacityProperty, new DoubleAnimation(0.0, 1.0, TimeSpan.FromMilliseconds(260))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
        });
    }

    internal static bool ShouldShow() => Preferences.Read("SawStartSetup", 0) != 1;

    internal static void MarkSeen() => SavePref("SawStartSetup", 1);

    private static void SavePref(string name, int value)
    {
        try { Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", name, value); }
        catch (Exception) { }
    }

    private void BuildWaveformBars()
    {
        WaveBars.Children.Clear();
        for (int i = 0; i < BarCount; i++)
        {
            double baseHeight = i is 0 or BarCount - 1 ? 6 : 8;
            var bar = new Border
            {
                Width = 4,
                Height = baseHeight,
                CornerRadius = new CornerRadius(2),
                Margin = new Thickness(4, 0, 4, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Background = new SolidColorBrush(Color.FromRgb(82, 82, 91))
            };
            waveBars[i] = bar;
            barLevels[i] = baseHeight;
            WaveBars.Children.Add(bar);
        }
    }

    private void HeaderDrag(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left)
        {
            try { DragMove(); }
            catch (InvalidOperationException) { }
        }
    }

    private void OnKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter)
        {
            e.Handled = true;
            NextClicked(sender, e);
        }
        else if (e.Key == Key.Escape)
        {
            e.Handled = true;
            if (stepIndex > 0) BackClicked(sender, e);
            else CloseClicked(sender, e);
        }
    }

    private void NextClicked(object sender, RoutedEventArgs e)
    {
        StopMicTest();
        if (stepIndex < TotalSteps - 1)
        {
            stepIndex++;
            UpdateStepVisuals(animate: true);
        }
        else
        {
            Finish(sender, e);
        }
    }

    private void BackClicked(object sender, RoutedEventArgs e)
    {
        StopMicTest();
        if (stepIndex > 0)
        {
            stepIndex--;
            UpdateStepVisuals(animate: true);
        }
    }

    private void UpdateStepVisuals(bool animate)
    {
        double targetBarWidth = (ActualWidth > 0 ? ActualWidth - 28 : 732) * ((stepIndex + 1) / (double)TotalSteps);
        if (animate && SystemParameters.ClientAreaAnimation)
            TopProgressBar.BeginAnimation(WidthProperty, new DoubleAnimation(TopProgressBar.ActualWidth, targetBarWidth, TimeSpan.FromMilliseconds(420))
            {
                EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
            });
        else
            TopProgressBar.Width = targetBarWidth;

        for (int i = 0; i < TotalSteps; i++)
        {
            bool active = i == stepIndex;
            steps[i].Visibility = active ? Visibility.Visible : Visibility.Collapsed;
            dots[i].Width = active ? 22 : 6;
            dots[i].Background = new SolidColorBrush(active
                ? Color.FromRgb(250, 250, 250)
                : Color.FromArgb(50, 255, 255, 255));

            if (active && animate && SystemParameters.ClientAreaAnimation)
            {
                var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
                steps[i].BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(290)) { EasingFunction = ease });
                if (steps[i].RenderTransform is TranslateTransform tt)
                {
                    tt.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(14, 0, TimeSpan.FromMilliseconds(310)) { EasingFunction = ease });
                    tt.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(8, 0, TimeSpan.FromMilliseconds(310)) { EasingFunction = ease });
                }
            }
        }

        BackBtn.Visibility = stepIndex > 0 ? Visibility.Visible : Visibility.Collapsed;
        NextBtn.Content = stepIndex switch
        {
            0 => "Get started  →",
            TotalSteps - 1 => "Start using BlinkDive  ↵",
            _ => "Continue  →"
        };
        FooterHint.Text = stepIndex == TotalSteps - 1
            ? "Press Enter to launch"
            : "Press Enter to continue · Esc to go back";

        if (stepIndex == 1)
        {
            RefreshMicPermission(fromPoll: false);
            micPollTimer.Start();
        }
        else
        {
            micPollTimer.Stop();
            StopPermissionDemoAnimation();
        }
    }

    private static MicPermissionState ProbeMicPermission()
    {
        try
        {
            static bool IsDenied(RegistryKey root, string subKey)
            {
                using var key = root.OpenSubKey(subKey);
                return string.Equals(key?.GetValue("Value") as string, "Deny", StringComparison.OrdinalIgnoreCase);
            }

            const string micRoot = @"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";
            const string nonPackaged = micRoot + @"\NonPackaged";

            if (IsDenied(Registry.LocalMachine, micRoot) || IsDenied(Registry.CurrentUser, micRoot))
                return MicPermissionState.DeniedSystem;

            if (IsDenied(Registry.LocalMachine, nonPackaged) || IsDenied(Registry.CurrentUser, nonPackaged))
                return MicPermissionState.DeniedDesktopApps;
        }
        catch (Exception) { }

        try
        {
            if (waveInGetNumDevs() <= 0)
                return MicPermissionState.NoDevice;
        }
        catch (Exception) { }

        return MicPermissionState.Allowed;
    }

    private void RefreshMicPermission(bool fromPoll)
    {
        var state = ProbeMicPermission();
        bool becameAllowed = fromPoll && lastMicState != MicPermissionState.Allowed && state == MicPermissionState.Allowed;
        lastMicState = state;

        var emerald = Color.FromRgb(62, 207, 142);
        var amber = Color.FromRgb(245, 158, 11);
        var rose = Color.FromRgb(248, 113, 113);

        switch (state)
        {
            case MicPermissionState.Allowed:
                MicPermDot.Fill = new SolidColorBrush(emerald);
                MicPermBadgeText.Text = "Allowed";
                MicPermBadgeText.Foreground = new SolidColorBrush(emerald);
                MicPermBadge.Background = new SolidColorBrush(Color.FromArgb(26, 62, 207, 142));
                MicPermBadge.BorderBrush = new SolidColorBrush(Color.FromArgb(90, 62, 207, 142));
                if (becameAllowed && micTester == null)
                {
                    userForcedGuide = false;
                    MicDot.Fill = new SolidColorBrush(emerald);
                    MicStatus.Text = "Permission granted — ready to test";
                    MicHint.Text = "Windows microphone access is now enabled. Click Test mic to try it!";
                    if (SystemParameters.ClientAreaAnimation)
                        MicPermBadge.BeginAnimation(OpacityProperty, new DoubleAnimation(0.35, 1.0, TimeSpan.FromMilliseconds(380))
                        {
                            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
                        });
                }
                break;

            case MicPermissionState.DeniedSystem:
            case MicPermissionState.DeniedDesktopApps:
                MicPermDot.Fill = new SolidColorBrush(amber);
                MicPermBadgeText.Text = "Permission needed";
                MicPermBadgeText.Foreground = new SolidColorBrush(Color.FromRgb(253, 230, 138));
                MicPermBadge.Background = new SolidColorBrush(Color.FromArgb(30, 245, 158, 11));
                MicPermBadge.BorderBrush = new SolidColorBrush(Color.FromArgb(110, 245, 158, 11));
                PermGuideTitle.Text = state == MicPermissionState.DeniedDesktopApps
                    ? "Desktop app microphone access is off"
                    : "Windows microphone access is turned off";
                if (micTester == null)
                {
                    MicDot.Fill = new SolidColorBrush(amber);
                    MicStatus.Text = "Permission required";
                    MicHint.Text = "Follow the quick animated guide below to allow microphone access.";
                }
                break;

            case MicPermissionState.NoDevice:
                MicPermDot.Fill = new SolidColorBrush(rose);
                MicPermBadgeText.Text = "No microphone";
                MicPermBadgeText.Foreground = new SolidColorBrush(Color.FromRgb(254, 202, 202));
                MicPermBadge.Background = new SolidColorBrush(Color.FromArgb(26, 248, 113, 113));
                MicPermBadge.BorderBrush = new SolidColorBrush(Color.FromArgb(95, 248, 113, 113));
                PermGuideTitle.Text = "Connect a microphone or check Windows Privacy";
                if (micTester == null)
                {
                    MicDot.Fill = new SolidColorBrush(rose);
                    MicStatus.Text = "No microphone detected";
                    MicHint.Text = "Plug in a mic or check Privacy settings — you can still type commands anytime.";
                }
                break;
        }

        bool showGuide = state != MicPermissionState.Allowed || userForcedGuide;
        MicPermissionGuide.Visibility = showGuide ? Visibility.Visible : Visibility.Collapsed;
        GuideToggleBtn.Content = showGuide ? "Hide guide" : "Show guide";

        if (showGuide && stepIndex == 1)
            StartPermissionDemoAnimation();
        else
            StopPermissionDemoAnimation();
    }

    private void TogglePermissionGuide(object sender, RoutedEventArgs e)
    {
        bool showGuide = MicPermissionGuide.Visibility != Visibility.Visible;
        userForcedGuide = showGuide && lastMicState == MicPermissionState.Allowed;
        MicPermissionGuide.Visibility = showGuide ? Visibility.Visible : Visibility.Collapsed;
        GuideToggleBtn.Content = showGuide ? "Hide guide" : "Show guide";
        if (showGuide && stepIndex == 1)
        {
            if (SystemParameters.ClientAreaAnimation)
                MicPermissionGuide.BeginAnimation(OpacityProperty, new DoubleAnimation(0.0, 1.0, TimeSpan.FromMilliseconds(220)));
            StartPermissionDemoAnimation();
        }
        else
        {
            StopPermissionDemoAnimation();
        }
    }

    private void StartPermissionDemoAnimation()
    {
        if (permAnimRunning || !SystemParameters.ClientAreaAnimation) return;
        permAnimRunning = true;

        var track1Brush = new SolidColorBrush(Color.FromRgb(46, 46, 52));
        var track2Brush = new SolidColorBrush(Color.FromRgb(46, 46, 52));
        var thumb1Brush = new SolidColorBrush(Color.FromRgb(161, 161, 170));
        var thumb2Brush = new SolidColorBrush(Color.FromRgb(161, 161, 170));
        DemoTrack1.Background = track1Brush;
        DemoTrack2.Background = track2Brush;
        DemoThumb1.Fill = thumb1Brush;
        DemoThumb2.Fill = thumb2Brush;

        var offTrack = Color.FromRgb(46, 46, 52);
        var onTrack = Color.FromRgb(62, 207, 142);
        var offThumb = Color.FromRgb(161, 161, 170);
        var onThumb = Color.FromRgb(9, 9, 11);

        var sb = new Storyboard { Duration = TimeSpan.FromSeconds(3.6), RepeatBehavior = RepeatBehavior.Forever };

        void AddSwitchCycle(
            Border track,
            Ellipse thumb,
            Border ring,
            double startSec)
        {
            var slideAnim = new DoubleAnimationUsingKeyFrames();
            slideAnim.KeyFrames.Add(new DiscreteDoubleKeyFrame(0, TimeSpan.FromSeconds(0)));
            slideAnim.KeyFrames.Add(new DiscreteDoubleKeyFrame(0, TimeSpan.FromSeconds(startSec)));
            slideAnim.KeyFrames.Add(new EasingDoubleKeyFrame(16, TimeSpan.FromSeconds(startSec + 0.36), new CubicEase { EasingMode = EasingMode.EaseOut }));
            slideAnim.KeyFrames.Add(new DiscreteDoubleKeyFrame(16, TimeSpan.FromSeconds(3.0)));
            slideAnim.KeyFrames.Add(new EasingDoubleKeyFrame(0, TimeSpan.FromSeconds(3.32), new CubicEase { EasingMode = EasingMode.EaseIn }));
            Storyboard.SetTarget(slideAnim, thumb);
            Storyboard.SetTargetProperty(slideAnim, new PropertyPath("(UIElement.RenderTransform).(TranslateTransform.X)"));
            sb.Children.Add(slideAnim);

            var trackAnim = new ColorAnimationUsingKeyFrames();
            trackAnim.KeyFrames.Add(new DiscreteColorKeyFrame(offTrack, TimeSpan.FromSeconds(0)));
            trackAnim.KeyFrames.Add(new DiscreteColorKeyFrame(offTrack, TimeSpan.FromSeconds(startSec)));
            trackAnim.KeyFrames.Add(new EasingColorKeyFrame(onTrack, TimeSpan.FromSeconds(startSec + 0.32), new CubicEase { EasingMode = EasingMode.EaseOut }));
            trackAnim.KeyFrames.Add(new DiscreteColorKeyFrame(onTrack, TimeSpan.FromSeconds(3.0)));
            trackAnim.KeyFrames.Add(new EasingColorKeyFrame(offTrack, TimeSpan.FromSeconds(3.32), new CubicEase { EasingMode = EasingMode.EaseIn }));
            Storyboard.SetTarget(trackAnim, track);
            Storyboard.SetTargetProperty(trackAnim, new PropertyPath("(Border.Background).(SolidColorBrush.Color)"));
            sb.Children.Add(trackAnim);

            var thumbAnim = new ColorAnimationUsingKeyFrames();
            thumbAnim.KeyFrames.Add(new DiscreteColorKeyFrame(offThumb, TimeSpan.FromSeconds(0)));
            thumbAnim.KeyFrames.Add(new DiscreteColorKeyFrame(offThumb, TimeSpan.FromSeconds(startSec)));
            thumbAnim.KeyFrames.Add(new LinearColorKeyFrame(onThumb, TimeSpan.FromSeconds(startSec + 0.25)));
            thumbAnim.KeyFrames.Add(new DiscreteColorKeyFrame(onThumb, TimeSpan.FromSeconds(3.0)));
            thumbAnim.KeyFrames.Add(new LinearColorKeyFrame(offThumb, TimeSpan.FromSeconds(3.32)));
            Storyboard.SetTarget(thumbAnim, thumb);
            Storyboard.SetTargetProperty(thumbAnim, new PropertyPath("(Shape.Fill).(SolidColorBrush.Color)"));
            sb.Children.Add(thumbAnim);

            var ringAnim = new DoubleAnimationUsingKeyFrames();
            ringAnim.KeyFrames.Add(new DiscreteDoubleKeyFrame(0, TimeSpan.FromSeconds(0)));
            ringAnim.KeyFrames.Add(new DiscreteDoubleKeyFrame(0, TimeSpan.FromSeconds(startSec)));
            ringAnim.KeyFrames.Add(new EasingDoubleKeyFrame(0.85, TimeSpan.FromSeconds(startSec + 0.2), new CubicEase { EasingMode = EasingMode.EaseOut }));
            ringAnim.KeyFrames.Add(new EasingDoubleKeyFrame(0, TimeSpan.FromSeconds(startSec + 0.75), new CubicEase { EasingMode = EasingMode.EaseOut }));
            Storyboard.SetTarget(ringAnim, ring);
            Storyboard.SetTargetProperty(ringAnim, new PropertyPath(OpacityProperty));
            sb.Children.Add(ringAnim);
        }

        AddSwitchCycle(DemoTrack1, DemoThumb1, DemoTrack1Ring, 0.45);
        AddSwitchCycle(DemoTrack2, DemoThumb2, DemoTrack2Ring, 1.15);

        // Gentle breathing indicator dot for live polling
        var pollPulse = new DoubleAnimationUsingKeyFrames();
        pollPulse.KeyFrames.Add(new EasingDoubleKeyFrame(0.35, TimeSpan.FromSeconds(0.9), new SineEase { EasingMode = EasingMode.EaseInOut }));
        pollPulse.KeyFrames.Add(new EasingDoubleKeyFrame(1.0, TimeSpan.FromSeconds(1.8), new SineEase { EasingMode = EasingMode.EaseInOut }));
        pollPulse.KeyFrames.Add(new EasingDoubleKeyFrame(0.35, TimeSpan.FromSeconds(2.7), new SineEase { EasingMode = EasingMode.EaseInOut }));
        pollPulse.KeyFrames.Add(new EasingDoubleKeyFrame(1.0, TimeSpan.FromSeconds(3.6), new SineEase { EasingMode = EasingMode.EaseInOut }));
        Storyboard.SetTarget(pollPulse, PermPollDot);
        Storyboard.SetTargetProperty(pollPulse, new PropertyPath(OpacityProperty));
        sb.Children.Add(pollPulse);

        permGuideStoryboard = sb;
        sb.Begin();
    }

    private void StopPermissionDemoAnimation()
    {
        if (!permAnimRunning) return;
        permAnimRunning = false;
        try { permGuideStoryboard?.Stop(); }
        catch (Exception) { }
        permGuideStoryboard = null;
        DemoTrack1Ring.Opacity = 0;
        DemoTrack2Ring.Opacity = 0;
        PermPollDot.Opacity = 1;
    }

    private void ContinuousChanged(object sender, RoutedEventArgs e)
    {
        if (!previewOnly)
            SavePref("ContinuousVoice", ContinuousToggle.IsChecked == true ? 1 : 0);
    }

    private void AllowMic(object sender, RoutedEventArgs e)
    {
        try
        {
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
            {
                FileName = "ms-settings:privacy-microphone",
                UseShellExecute = true
            });
        }
        catch (Exception) { }
    }

    private async void ToggleMicTest(object sender, RoutedEventArgs e)
    {
        if (micTester != null)
        {
            StopMicTest();
            return;
        }

        var cts = new CancellationTokenSource();
        micTestCts = cts;
        var tester = new RemoteVoiceRecorder(level => Dispatcher.InvokeAsync(() =>
        {
            if (micTester == null) return;
            UpdateWaveform(level);
            if (level >= 8)
            {
                MicDot.Fill = new SolidColorBrush(Color.FromRgb(62, 207, 142));
                MicStatus.Text = "Microphone working";
                MicHint.Text = "Loud and clear — click Stop test when ready.";
            }
        }));
        micTester = tester;
        TestMicBtn.Content = "Stop test";
        MicDot.Fill = new SolidColorBrush(Color.FromRgb(250, 250, 250));
        MicStatus.Text = "Listening…";
        MicHint.Text = "Speak normally to see live audio levels.";

        try
        {
            await tester.RecordUtteranceAsync(cts.Token);
        }
        catch (OperationCanceledException) { }
        catch (Exception err)
        {
            MicDot.Fill = new SolidColorBrush(Color.FromRgb(248, 113, 113));
            MicStatus.Text = "No microphone detected";
            MicHint.Text = err.Message;
        }
        finally
        {
            if (micTester == tester) StopMicTest();
            else tester.Dispose();
        }
    }

    private void UpdateWaveform(int level)
    {
        double norm = Math.Clamp(level / 38.0, 0.0, 1.0);
        for (int i = 0; i < BarCount - 1; i++)
            barLevels[i] = barLevels[i + 1];
        barLevels[^1] = 8 + norm * 42;

        for (int i = 0; i < BarCount; i++)
        {
            double weight = 0.55 + 0.45 * Math.Sin((i / (double)(BarCount - 1)) * Math.PI);
            double h = Math.Max(6, barLevels[i] * weight);
            waveBars[i].Height = h;
            byte alpha = (byte)Math.Clamp(95 + (int)(norm * 160), 95, 255);
            waveBars[i].Background = norm > 0.14
                ? new SolidColorBrush(Color.FromArgb(alpha, 62, 207, 142))
                : new SolidColorBrush(Color.FromRgb(113, 113, 122));
        }
    }

    private void StopMicTest()
    {
        var cts = micTestCts;
        micTestCts = null;
        var tester = micTester;
        micTester = null;
        cts?.Cancel();
        cts?.Dispose();
        tester?.Dispose();
        TestMicBtn.Content = "Test mic";
        for (int i = 0; i < BarCount; i++)
        {
            barLevels[i] = 8;
            waveBars[i].Height = i is 0 or BarCount - 1 ? 6 : 8;
            waveBars[i].Background = new SolidColorBrush(Color.FromRgb(82, 82, 91));
        }
    }

    private void SelectLocalVoice(object sender, MouseButtonEventArgs e)
    {
        selectedVoiceEngine = 0;
        if (!previewOnly) SavePref("LiveVoice", 0);
        RefreshEngineCards();
    }

    private void SelectCodexVoice(object sender, MouseButtonEventArgs e)
    {
        selectedVoiceEngine = 2;
        if (!previewOnly) SavePref("LiveVoice", 2);
        RefreshEngineCards();
    }

    private void SelectGeminiVoice(object sender, MouseButtonEventArgs e)
    {
        selectedVoiceEngine = 1;
        if (!previewOnly) SavePref("LiveVoice", 1);
        RefreshEngineCards();
    }

    private void RefreshEngineCards()
    {
        var activeBg = new SolidColorBrush(Color.FromRgb(22, 22, 27));
        var idleBg = new SolidColorBrush(Color.FromRgb(17, 17, 20));
        var activeBorder = new SolidColorBrush(Color.FromArgb(90, 255, 255, 255));
        var idleBorder = new SolidColorBrush(Color.FromArgb(27, 255, 255, 255));
        var emerald = new SolidColorBrush(Color.FromRgb(62, 207, 142));
        var dimDot = new SolidColorBrush(Color.FromRgb(63, 63, 70));

        CardLocal.Background = selectedVoiceEngine == 0 ? activeBg : idleBg;
        CardLocal.BorderBrush = selectedVoiceEngine == 0 ? activeBorder : idleBorder;
        CheckLocal.Fill = selectedVoiceEngine == 0 ? emerald : dimDot;

        CardCodex.Background = selectedVoiceEngine == 2 ? activeBg : idleBg;
        CardCodex.BorderBrush = selectedVoiceEngine == 2 ? activeBorder : idleBorder;
        CheckCodex.Fill = selectedVoiceEngine == 2 ? emerald : dimDot;

        CardGemini.Background = selectedVoiceEngine == 1 ? activeBg : idleBg;
        CardGemini.BorderBrush = selectedVoiceEngine == 1 ? activeBorder : idleBorder;
        CheckGemini.Fill = selectedVoiceEngine == 1 ? emerald : dimDot;

        bool hasWhisper = LocalWhisperAsr.HasReadyModel();
        var spec = LocalWhisperAsr.FindAnyDownloadedModel();
        BadgeLocalText.Text = hasWhisper ? "Ready" : "Offline";
        BadgeLocalText.Foreground = hasWhisper ? emerald : new SolidColorBrush(Color.FromRgb(212, 212, 216));
        LocalSub.Text = hasWhisper && spec != null
            ? $"{spec.DisplayName} is ready on disk. Audio stays 100% private."
            : "Runs 100% locally on this PC. Downloads Whisper automatically on first use.";

        bool hasCodex = ChatGPTAccount.HasCodexOrSavedSession();
        BadgeCodexText.Text = hasCodex ? "Detected" : "ChatGPT";
        BadgeCodexText.Foreground = hasCodex ? emerald : new SolidColorBrush(Color.FromRgb(212, 212, 216));
        CodexSub.Text = hasCodex
            ? "Detected your signed-in ChatGPT / Codex session — ready for fast neural transcription."
            : "Sign in with ChatGPT in Settings. BlinkDive reads ~/.codex/auth.json only after you accept the privacy statement; tokens stay on this PC and are never uploaded to BlinkDive.";
    }

    private void CloseClicked(object sender, RoutedEventArgs e)
    {
        StopMicTest();
        if (!previewOnly) MarkSeen();
        try { DialogResult = false; }
        catch (InvalidOperationException) { }
        Close();
    }

    private void Finish(object sender, RoutedEventArgs e)
    {
        StopMicTest();
        if (!previewOnly)
        {
            MarkSeen();
            SavePref("ContinuousVoice", ContinuousToggle.IsChecked == true ? 1 : 0);
            SavePref("LiveVoice", selectedVoiceEngine);
        }
        try { DialogResult = true; }
        catch (InvalidOperationException) { }
        Close();
    }

    private void OnWindowClosed(object? sender, EventArgs e)
    {
        micPollTimer.Stop();
        StopPermissionDemoAnimation();
        StopMicTest();
    }
}
