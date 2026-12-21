using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace BlinkDive;

/// <summary>
/// Desktop animation preview: top-center HUD, on-screen target/cursor while
/// acting, and stop. Captures the real desktop, not just the pill.
/// </summary>
internal static class OverlayPreview
{
    internal static int Run(string? outputDirectory)
    {
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        var hud = new DesktopHud();
        var overlay = new AgentOverlay();
        var stage = new Window
        {
            Title = "BlinkDive preview target",
            Width = 420,
            Height = 240,
            WindowStartupLocation = WindowStartupLocation.CenterScreen,
            Topmost = true,
            Background = Brushes.White,
            Content = new Border
            {
                Padding = new Thickness(28),
                Child = new StackPanel
                {
                    Children =
                    {
                        new TextBlock
                        {
                            Text = "BlinkDive",
                            FontSize = 20,
                            FontWeight = FontWeights.SemiBold,
                            Foreground = Brushes.Black,
                            Margin = new Thickness(0, 0, 0, 18)
                        },
                        new Button
                        {
                            Content = "Save",
                            Width = 120,
                            Height = 40,
                            HorizontalAlignment = HorizontalAlignment.Left,
                            Background = Brushes.Black,
                            Foreground = Brushes.White,
                            BorderThickness = new Thickness(0)
                        }
                    }
                }
            }
        };

        stage.Show();
        stage.Activate();
        Pump(app, 250);

        hud.ShowListening("Listening…", animate: true);
        Pump(app, 800);
        hud.Sample(42);
        Pump(app, 250);
        SaveDesktop(outputDirectory, "desktop-listening.png");

        hud.ShowActing("Clicking Save", animate: true);
        overlay.ShowTaskCloud(new Point(stage.Left + stage.Width / 2, stage.Top + 36));
        Pump(app, 250);
        var button = FindSave(stage);
        var box = ScreenBox(button);
        overlay.ShowTarget(box, "Save", guideMode: false, animate: true, hideAfterMs: 0);
        Pump(app, 200);
        var glide = overlay.GlideCursorAsync(new Point(box.Left + box.Width / 2, box.Top + box.Height / 2),
            "Click Save", guideMode: false, ripple: true);
        var wait = new DispatcherFrame();
        glide.ContinueWith(_ => wait.Continue = false, TaskScheduler.FromCurrentSynchronizationContext());
        Dispatcher.PushFrame(wait);
        glide.GetAwaiter().GetResult();
        Pump(app, 350);
        SaveDesktop(outputDirectory, "desktop-acting.png");

        overlay.HideAll();
        hud.ShowStopped(animate: true);
        Pump(app, 180);
        SaveDesktop(outputDirectory, "desktop-stop.png");
        Pump(app, 220);

        overlay.Close();
        hud.Close();
        stage.Close();
        app.Shutdown();
        return 0;
    }

    private static Button FindSave(Window stage)
    {
        var border = (Border)stage.Content;
        var stack = (StackPanel)border.Child;
        return (Button)stack.Children[1];
    }

    private static Rect ScreenBox(FrameworkElement element)
    {
        var source = PresentationSource.FromVisual(element);
        var transform = source?.CompositionTarget?.TransformToDevice ?? Matrix.Identity;
        var topLeft = element.PointToScreen(new Point(0, 0));
        return new Rect(topLeft.X, topLeft.Y, element.ActualWidth * transform.M11, element.ActualHeight * transform.M22);
    }

    private static void Pump(Application app, int milliseconds)
    {
        var frame = new DispatcherFrame();
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(milliseconds) };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            frame.Continue = false;
        };
        timer.Start();
        Dispatcher.PushFrame(frame);
        app.MainWindow?.UpdateLayout();
    }

    private static void SaveDesktop(string? outputDirectory, string name)
    {
        if (string.IsNullOrWhiteSpace(outputDirectory)) return;
        Directory.CreateDirectory(outputDirectory);
        var screen = System.Windows.Forms.Screen.PrimaryScreen?.Bounds
            ?? new System.Drawing.Rectangle(0, 0, 1280, 720);
        using var bitmap = new System.Drawing.Bitmap(screen.Width, screen.Height);
        using var graphics = System.Drawing.Graphics.FromImage(bitmap);
        graphics.CopyFromScreen(screen.Left, screen.Top, 0, 0, bitmap.Size);
        bitmap.Save(Path.Combine(outputDirectory, name), System.Drawing.Imaging.ImageFormat.Png);
    }

    internal static int RunSettingsAudit(string? outputDirectory)
    {
        string dir = string.IsNullOrWhiteSpace(outputDirectory)
            ? Path.Combine(Path.GetTempPath(), "blinkdive-settings-audit")
            : outputDirectory;
        Directory.CreateDirectory(dir);

        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        var prefs = new Preferences();
        app.MainWindow = prefs;
        prefs.Show();
        prefs.Activate();
        Pump(app, 200);

        void Snap(string fileName)
        {
            prefs.UpdateLayout();
            Pump(app, 120);
            int w = Math.Max(1, (int)Math.Ceiling(prefs.ActualWidth));
            int h = Math.Max(1, (int)Math.Ceiling(prefs.ActualHeight));
            var rtb = new RenderTargetBitmap(w, h, 96, 96, PixelFormats.Pbgra32);
            rtb.Render(prefs);
            var enc = new PngBitmapEncoder();
            enc.Frames.Add(BitmapFrame.Create(rtb));
            using var fs = File.Create(Path.Combine(dir, fileName));
            enc.Save(fs);
        }

        try
        {
            // 1. Pure Black Dark Mode audit across all 5 tabs
            prefs.Theme.SelectedIndex = 2; // Dark
            prefs.ApplyThemeNowForTest();
            Pump(app, 120);
            prefs.Sections.SelectedIndex = 0; Snap("01-general-dark.png");
            prefs.Sections.SelectedIndex = 1; Snap("02-voice-dark.png");
            prefs.Sections.SelectedIndex = 2; Snap("03-models-dark.png");

            // Focus ProviderSearch and verify placeholder immediately disappears!
            prefs.ProviderSearch.Focus();
            Pump(app, 80);
            if (prefs.ProviderSearchHint.Visibility == Visibility.Visible)
                throw new InvalidOperationException("AUDIT FAIL: ProviderSearchHint stayed visible while ProviderSearch was focused!");
            Snap("03b-models-search-focused.png");

            // Expand InstaBox drawer inside Models with realistic installed models to inspect visual alignment
            prefs.InstaBoxAuthBadge.Text = "InstaBox account signed in (CLI verified)";
            prefs.InstaBoxModelsHint.Text = "2 models ready on RTX 5090 (31.4 GB VRAM) · verified tunnel";
            prefs.InstaBoxModelList.ItemsSource = new[]
            {
                new InstaBoxModelRow("Qwen/Qwen3-VL-8B-Instruct-FP8", "Vision + Reasoning", "Loaded"),
                new InstaBoxModelRow("Qwen/Qwen3-ASR-1.7B", "Speech ASR", "Loaded")
            };
            prefs.InstaBoxDetails.Visibility = Visibility.Visible;
            Snap("03c-models-instabox-open.png");
            prefs.InstaBoxDetails.Visibility = Visibility.Collapsed;

            // Inspect Provider Detail view (editable ComboBox, PasswordBox, TextBox alignment)
            if (ProviderCatalog.Find("openai") is { } openai)
            {
                prefs.ShowProviderDetail(openai, null, null);
                Snap("03d-models-provider-detail.png");
                prefs.ShowProviderDirectory();
            }

            prefs.Sections.SelectedIndex = 3; Snap("04-connections-dark.png");

            // Populate realistic diagnostics for Status tab audit (also assert hidden when empty first)
            if (prefs.DiagnosticListGroup.Visibility != Visibility.Collapsed)
                throw new InvalidOperationException("AUDIT FAIL: DiagnosticListGroup should be collapsed when empty!");
            var okBrush = new SolidColorBrush(Color.FromRgb(62, 207, 142));
            okBrush.Freeze();
            prefs.SetDiagnostics(
                [
                    new DiagnosticItem("Active AI model", "InstaBox · Qwen/Qwen3-VL-8B-Instruct-FP8", "Ready", "\uE99A", okBrush, "", "", Visibility.Collapsed),
                    new DiagnosticItem("Microphone & voice", "Codex Live active (open-mic hands-free)", "Ready", "\uE720", okBrush, "", "", Visibility.Collapsed),
                    new DiagnosticItem("UI Automation & OCR", "Windows UIA + WinRT OCR responding normally", "Ready", "\uE770", okBrush, "", "", Visibility.Collapsed)
                ],
                failCount: 0,
                warnCount: 0);
            prefs.Sections.SelectedIndex = 4; Snap("05-status-dark.png");

            // 2. Rapid Dark -> Light -> Dark theme switch stress test (must complete instantly with zero freeze)
            var sw = Stopwatch.StartNew();
            prefs.Sections.SelectedIndex = 2;
            prefs.Theme.SelectedIndex = 1; // Light
            Pump(app, 180);
            Snap("06-models-light.png");

            prefs.Theme.SelectedIndex = 2; // Back to Dark
            Pump(app, 180);
            sw.Stop();
            Snap("07-models-dark-after-switch.png");
            Console.WriteLine($"SETTINGS_AUDIT_OK elapsed_ms={sw.ElapsedMilliseconds} dir={dir}");
            return 0;
        }
        finally
        {
            prefs.Shutdown();
            app.Shutdown();
        }
    }
}
