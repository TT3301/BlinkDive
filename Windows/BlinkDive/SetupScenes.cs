using System.Windows.Controls;
using System.Windows.Media;

namespace BlinkDive;

// All input, microphone and tray activity in these scenes is illustrative.
public partial class StartSetup
{
    private readonly Dictionary<string, Border> keyCaps = new(StringComparer.OrdinalIgnoreCase);
    private readonly List<Border> shortcutKeys = [];
    private readonly Brush dusk;
    private static readonly Brush Dawn = new LinearGradientBrush(Color.FromRgb(8, 26, 75), Color.FromRgb(112, 207, 251), 90);
    private static readonly Brush FocusBlue = new SolidColorBrush(Color.FromRgb(81, 183, 255));
    private static readonly Brush KeyDownBlue = new SolidColorBrush(Color.FromRgb(140, 206, 255));

    private void LayoutScene()
    {
        if (steps == null) return;
        double height = ActualHeight > 0 ? ActualHeight : Height;
        double art = stepIndex switch
        {
            0 => height - 290,
            3 => height - 357,
            4 => height - 345,
            _ => 0
        };
        Sky.Height = Math.Max(0, art);
        steps[stepIndex].Margin = new Thickness(0, Math.Max(0, art - 58), 0, 0);
    }

    private void StartScene()
    {
        demoTimer.Stop();
        playback.Reset();
        LayoutScene();
        CommandScene.Visibility = stepIndex == 0 ? Visibility.Visible : Visibility.Collapsed;
        KeyboardScene.Visibility = stepIndex == 3 ? Visibility.Visible : Visibility.Collapsed;
        Landing.Visibility = stepIndex == 4 ? Visibility.Visible : Visibility.Collapsed;
        Wordmark.Visibility = Sky.Height == 0 ? Visibility.Visible : Visibility.Hidden;
        Sky.Background = stepIndex == 4 ? Dawn : dusk;
        if (Sky.Height == 0) return;
        if (Animate)
        {
            playback.Start();
            demoTimer.Start();
        }
        UpdatePlaybackButton();
        DrawScene();
    }

    private void ToggleDemoPlayback(object sender, RoutedEventArgs e)
    {
        if (playback.IsRunning)
        {
            playback.Stop();
            demoTimer.Stop();
        }
        else
        {
            playback.Start();
            demoTimer.Start();
        }
        UpdatePlaybackButton();
    }

    private void UpdatePlaybackButton()
    {
        PlayPauseDemoBtn.Content = playback.IsRunning ? "\uE769" : "\uE768";
        PlayPauseDemoBtn.ToolTip = playback.IsRunning ? T("Pause", "暫停", "暂停") : T("Play", "播放", "播放");
        System.Windows.Automation.AutomationProperties.SetName(PlayPauseDemoBtn, (string)PlayPauseDemoBtn.ToolTip);
    }

    private static double Ease(double x)
    {
        x = Math.Clamp(x, 0, 1);
        return x * x * (3 - 2 * x);
    }

    private void DrawScene()
    {
        double time = playback.Elapsed.TotalSeconds;
        if (stepIndex == 3)
        {
            double phase = time % 3.6;
            for (int i = 0; i < shortcutKeys.Count; i++)
            {
                bool down = !Animate || (phase > .45 + i * .34 && phase < 2.85);
                var key = shortcutKeys[i];
                key.Background = down ? KeyDownBlue : Brushes.AliceBlue;
                ((TranslateTransform)key.RenderTransform).Y = down ? 2 : 0;
            }
        }
        else if (stepIndex == 4)
        {
            double open = Animate ? Ease((time - .28) / .63) : 1;
            Inflate.ScaleX = .05 + .95 * open;
            Inflate.ScaleY = .52 + .48 * open;
            Sway.Angle = Animate ? 6 * Math.Sin(time * 2.1) : 0;
            LandingOffset.Y = Animate ? -192 * (1 - Ease(time / .96)) + 7 * Math.Sin(time * 2.1) : 0;
        }
        else if (stepIndex == 0) DrawCommand(Animate ? time % 11 : 3.1);
    }

    private void DrawCommand(double t)
    {
        bool voice = t is >= 5.15 and < 7.4;
        bool typing = t is >= .9 and < 4.05;
        var example = T("Play 2048 in Chrome", "在 Chrome 玩 2048", "在 Chrome 玩 2048");
        int count = (int)(example.Length * Math.Clamp((t - .9) / 1.65, 0, 1));
        DemoTranscript.Text = typing ? example[..count] : voice ? T("Listening…", "聆聽中…", "正在聆听…")
            : T("Control computer", "控制電腦", "控制电脑");
        DemoTranscript.Opacity = typing || voice ? 1 : .62;
        Caret.Opacity = typing && t % .85 < .55 ? 1 : 0;
        DemoBar.BorderBrush = typing || voice ? FocusBlue : Brushes.Transparent;
        double pulse = voice ? (t - 5.15) % .78 / .78 : 0;
        MicPulse.ScaleX = MicPulse.ScaleY = voice ? 1.1 + .75 * Math.Sin(Math.PI * pulse) : 0;
        MicGlyph.Text = voice ? "\uE71A" : "\uE720";
        MicGlyph.Foreground = voice ? Brushes.White : Brushes.Black;
        DemoMic.Background = voice ? Brushes.Black : Brushes.Transparent;
        VoiceArrow.Opacity = Ease((t - 4.05) / .22) - Ease((t - 5.15) / .22);
        ArrowBounce.Y = 48 + 6 * Math.Sin(t * 8);
        double hide = Ease((t - 7.5) / .72);
        BarSlide.X = hide * (Sky.ActualWidth / 2 - 112);
        BarSlide.Y = hide * (Sky.Height / 2 - 22);
        BarShrink.ScaleX = BarShrink.ScaleY = 1 - .96 * hide;
        DemoBar.Opacity = (1 - hide) * Ease(t / .32);
        TrayScene.Opacity = Ease((t - 7.2) / .4) - Ease((t - 10.5) / .5);
        DemoMenu.Opacity = Ease((t - 8.35) / .32);
        S0Subtitle.Text = t > 7.45
            ? T("Close the bar to hide it. Right-click the tray icon to reopen it or quit.",
                "關閉後，在系統匣圖示按右鍵即可重新開啟或結束。", "关闭后，右键单击托盘图标即可重新打开或退出。")
            : T("Type a request or say it aloud. Watch BlinkDive work on your desktop.",
                "打字或說出你的需求，看 BlinkDive 在桌面上操作。", "打字或说出你的需求，看 BlinkDive 在桌面上操作。");
    }

    private void BuildKeyboard()
    {
        string[] rows = [
            "Esc F1 F2 F3 F4 F5 F6 F7 F8 F9 F10 F11 F12 Del",
            "` 1 2 3 4 5 6 7 8 9 0 - = Backspace",
            "Tab Q W E R T Y U I O P [ ] \\",
            "Caps A S D F G H J K L ; ' Enter",
            "Shift Z X C V B N M , . / Shift",
            "Ctrl Win Alt Space Alt Ctrl ← ↑ ↓ →"
        ];
        foreach (var row in rows)
        {
            var grid = new Grid();
            KeyRows.Children.Add(grid);
            foreach (var label in row.Split(' '))
            {
                double weight = label switch { "Space" => 5.5, "Shift" => 2.2, "Backspace" or "Enter" or "Caps" => 1.8, _ => 1 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(weight, GridUnitType.Star) });
                var cap = new Border
                {
                    Height = 34, Margin = new Thickness(2), CornerRadius = new CornerRadius(5),
                    BorderThickness = new Thickness(1, 1, 1, 2), BorderBrush = Brushes.Silver,
                    Background = Brushes.WhiteSmoke, RenderTransform = new TranslateTransform(),
                    Child = new TextBlock { Text = label, Foreground = Brushes.MidnightBlue, FontSize = label.Length > 2 ? 10 : 12,
                        VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center }
                };
                Grid.SetColumn(cap, grid.ColumnDefinitions.Count - 1);
                grid.Children.Add(cap);
                keyCaps.TryAdd(label, cap);
            }
        }
    }

    private void HighlightKeys()
    {
        foreach (var key in shortcutKeys)
        {
            key.BorderBrush = Brushes.Silver;
            key.Background = Brushes.WhiteSmoke;
            ((TranslateTransform)key.RenderTransform).Y = 0;
        }
        shortcutKeys.Clear();
        foreach (var label in chosenShortcut.Format(false).Split('+'))
        {
            if (!keyCaps.TryGetValue(label, out var key)) continue;
            key.BorderBrush = Brushes.DodgerBlue;
            shortcutKeys.Add(key);
        }
        if (stepIndex == 3) DrawScene();
    }
}
