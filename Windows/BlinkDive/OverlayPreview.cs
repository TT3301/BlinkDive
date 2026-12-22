using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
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
        var prefs = new Preferences(preview: true);
        prefs.ChristmasSnow.IsChecked = false;
        prefs.Snow.IsEnabledSnow = false;
        prefs.AppLanguage.SelectedIndex = 1;
        app.MainWindow = prefs;
        prefs.Show();
        prefs.Activate();
        Pump(app, 200);

        void Snap(string fileName)
        {
            prefs.UpdateLayout();
            Pump(app, 120);
            var content = (FrameworkElement)prefs.Content;
            int w = Math.Max(1, (int)Math.Ceiling(content.ActualWidth));
            int h = Math.Max(1, (int)Math.Ceiling(content.ActualHeight));
            var rtb = new RenderTargetBitmap(w, h, 96, 96, PixelFormats.Pbgra32);
            rtb.Render(content);
            var enc = new PngBitmapEncoder();
            enc.Frames.Add(BitmapFrame.Create(rtb));
            using var fs = File.Create(Path.Combine(dir, fileName));
            enc.Save(fs);
        }

        try
        {
            // Check the default layout before focus can scroll a hidden control into view.
            prefs.Theme.SelectedIndex = 2; // Dark
            prefs.ApplyThemeNowForTest();
            Pump(app, 120);
            prefs.Sections.SelectedIndex = 0; Snap("01-general-dark.png");
            if (!prefs.Motion.IsVisible || !prefs.OpenSetupGuide.IsVisible)
                throw new InvalidOperationException("Animations and the setup guide must be reachable.");
            prefs.Sections.SelectedIndex = 1; Snap("02-voice-dark.png");
            prefs.Sections.SelectedIndex = 2; Snap("03-models-dark.png");
            if (prefs.ProviderSearch.TranslatePoint(new Point(0, prefs.ProviderSearch.ActualHeight), prefs).Y > prefs.ActualHeight)
                throw new InvalidOperationException("Provider search starts below the visible area.");

            // Focus ProviderSearch and verify placeholder immediately disappears!
            prefs.ProviderSearch.Focus();
            Pump(app, 80);
            if (prefs.ProviderSearchHint.Visibility == Visibility.Visible)
                throw new InvalidOperationException("AUDIT FAIL: ProviderSearchHint stayed visible while ProviderSearch was focused!");
            Snap("03b-models-search-focused.png");

            prefs.ProviderSearch.Text = "nonexistent-provider-9746321";
            if (!prefs.NoProviders.IsVisible || prefs.ProviderResults.IsVisible)
                throw new InvalidOperationException("Empty provider search must explain how to recover.");
            prefs.ProviderSearch.Text = "openai";
            Snap("03e-models-search-results.png");
            if (prefs.ProviderList.Items.Count == 0 || prefs.NoProviders.IsVisible)
                throw new InvalidOperationException("Search did not recover after an empty result.");
            ProviderInfo? selection = null;
            prefs.ProviderSelected += info => selection = info;
            prefs.ProviderSearch.RaiseEvent(new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(prefs),
                Environment.TickCount, Key.Enter) { RoutedEvent = Keyboard.PreviewKeyDownEvent });
            if (selection?.Id != "openai")
                throw new InvalidOperationException("Enter did not open the first provider result.");
            prefs.ClearProviderSearch.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if (prefs.ProviderSearch.Text.Length > 0 || !prefs.ProviderSearch.IsKeyboardFocused)
                throw new InvalidOperationException("Clearing search must return focus to the empty field.");

            // Scroll the nested list first. At its end the page must take over.
            prefs.CatAll.IsChecked = true;
            Pump(app, 100);
            var first = (ListBoxItem)prefs.ProviderList.ItemContainerGenerator.ContainerFromIndex(0);
            double listTop = first.TranslatePoint(new Point(), prefs.ProviderList).Y;
            double pageOffset = prefs.ModelsScroll.VerticalOffset;
            void WheelDown()
            {
                prefs.ProviderList.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, -120)
                    { RoutedEvent = Mouse.PreviewMouseWheelEvent });
                Pump(app, 100);
            }
            WheelDown();
            if (prefs.ModelsScroll.VerticalOffset != pageOffset ||
                (first.IsVisible && first.TranslatePoint(new Point(), prefs.ProviderList).Y >= listTop))
                throw new InvalidOperationException("Page intercepted the provider list scroll.");
            prefs.ProviderList.ScrollIntoView(prefs.ProviderList.Items[^1]);
            Pump(app, 100);
            WheelDown();
            if (prefs.ModelsScroll.VerticalOffset <= pageOffset && pageOffset < prefs.ModelsScroll.ScrollableHeight)
                throw new InvalidOperationException("Provider list trapped the wheel at its boundary.");
            prefs.CatPopular.IsChecked = true;
            prefs.ModelsScroll.ScrollToTop();
            Pump(app, 100);
            if (prefs.ProviderList.ItemContainerGenerator.ContainerFromIndex(0) is not ListBoxItem top ||
                top.TranslatePoint(new Point(), prefs.ProviderList).Y < 0)
                throw new InvalidOperationException("Switching categories left the first provider offscreen.");

            // Expand InstaBox drawer inside Models with realistic installed models to inspect visual alignment
            prefs.InstaBoxAuthBadge.Text = "InstaBox account signed in (CLI verified)";
            prefs.InstaBoxModelsHint.Text = "Laya + ASR ready on NVIDIA L4 · verified tunnel";
            prefs.InstaBoxSpeechRow.Visibility = Visibility.Visible;
            prefs.InstaBoxMachineEmpty.Text = "●  blinkdive-gpu   ·   running   ·   l4";
            prefs.AddInstaBoxModelBtn.IsEnabled = true;
            prefs.RefreshInstaBoxModels.IsEnabled = true;
            prefs.InstaBoxModelList.ItemsSource = new[]
            {
                new InstaBoxModelRow("convaiinnovations/laya", "Laya", "Loaded"),
                new InstaBoxModelRow("Qwen/Qwen3-ASR-1.7B", "ASR", "Loaded")
            };
            prefs.ToggleInstaBox.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if (!prefs.InstaBoxPanel.IsVisible) throw new InvalidOperationException("GPU panel did not expand.");
            prefs.InstaBoxPanel.BringIntoView();
            Pump(app, 80);
            Snap("03c-models-instabox-open.png");
            prefs.ToggleInstaBox.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));

            // Inspect Provider Detail view (editable ComboBox, PasswordBox, TextBox alignment)
            if (ProviderCatalog.Find("openai") is { } openai)
            {
                prefs.ShowProviderDetail(openai, null, null);
                Snap("03d-models-provider-detail.png");
                if (prefs.ModelsScroll.VerticalOffset > 0)
                    throw new InvalidOperationException("Provider detail opened partway down the page.");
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
            prefs.ModelsScroll.ScrollToTop();
            prefs.Theme.SelectedIndex = 1; // Light
            Pump(app, 180);
            Snap("06-models-light.png");

            prefs.Theme.SelectedIndex = 2; // Back to Dark
            Pump(app, 180);
            sw.Stop();
            Snap("07-models-dark-after-switch.png");
            prefs.Width = prefs.MinWidth;
            prefs.Height = prefs.MinHeight;
            prefs.AppLanguage.SelectedIndex = 2;
            Snap("08-models-zh-hant-compact.png");
            if (prefs.ModelsTitle.Text != "AI 模型" || prefs.ProviderSearch.TranslatePoint(new Point(0, prefs.ProviderSearch.ActualHeight), prefs).Y > prefs.ModelsScroll.ActualHeight)
                throw new InvalidOperationException("Compact model search is outside the viewport or untranslated.");
            prefs.Sections.SelectedIndex = 0;
            Snap("09-general-zh-hant-compact.png");
            prefs.Theme.SelectedIndex = 1;
            prefs.AppLanguage.SelectedIndex = 3;
            prefs.Sections.SelectedIndex = 1;
            Snap("10-voice-zh-hans-compact.png");
            if (prefs.VoiceTitle.Text != "语音与控制")
                throw new InvalidOperationException("Changing languages did not update the voice page.");
            prefs.ShowFeedback("Test");
            prefs.Done.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if (!prefs.IsVisible || prefs.FeedbackBar.IsVisible)
                throw new InvalidOperationException("Dismissing feedback closed Settings.");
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
