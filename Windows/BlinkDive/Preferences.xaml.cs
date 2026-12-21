using Microsoft.Win32;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace BlinkDive;

public sealed record ProviderListItem(
    string Id,
    string Name,
    string Subtitle,
    string Initials,
    string StatusBadge,
    Visibility ConnectedDotVisibility);

public sealed record DiagnosticItem(
    string Title,
    string Detail,
    string StatusText,
    string IconGlyph,
    Brush DotBrush,
    string ActionLabel,
    string ActionId,
    Visibility ActionVisibility);

public partial class Preferences : Window
{
    private const string RegistryKeyPath = @"HKEY_CURRENT_USER\Software\BlinkDive";
    private WindowState? beforeFullScreen;
    private bool shuttingDown;
    private bool applyingTheme;
    private string selectedCategory = "Popular";
    private string? activeProviderId;
    private int selectedIconColor;
    private Color diyBrushColor = Colors.White;
    private double diyBrushWidth = 4.0;
    private System.Windows.Shapes.Polyline? activeDiyStroke;
    private readonly List<System.Windows.Shapes.Polyline> diyStrokes = [];
    internal ProviderInfo? SelectedProvider { get; private set; }
    internal bool SuppressKeyPersistence { get; private set; }
    internal int SelectedIconColor => selectedIconColor;
    internal int SelectedBarTopper => Math.Clamp(BarTopper.SelectedIndex, 0, 4);
    internal int SelectedAppLanguage => Math.Clamp(AppLanguage.SelectedIndex, 0, 3);

    internal event Action<ProviderInfo>? ProviderSelected;
    internal event Action? SponsorClicked;
    internal event Action? DiagnosticsRequested;
    internal event Action<string>? DiagnosticActionClicked;
    internal event Action<string>? InstaBoxModelUseRequested;
    internal event Action? CustomizationChanged;

    internal void LoadSavedGeminiKey(string key)
    {
        SuppressKeyPersistence = true;
        try { GeminiKey.Password = key; }
        finally { SuppressKeyPersistence = false; }
    }

    internal void LoadSavedInstaBoxKey(string key)
    {
        SuppressKeyPersistence = true;
        try { InstaBoxKey.Password = key; }
        finally { SuppressKeyPersistence = false; }
    }

    internal void ClearInstaBoxKeyFromMemory()
    {
        SuppressKeyPersistence = true;
        try { InstaBoxKey.Clear(); }
        finally { SuppressKeyPersistence = false; }
    }

    internal void LoadSavedInstaBoxServerToken(string token)
    {
        SuppressKeyPersistence = true;
        try { InstaBoxServerToken.Password = token; }
        finally { SuppressKeyPersistence = false; }
    }

    internal void ClearInstaBoxServerTokenFromMemory()
    {
        SuppressKeyPersistence = true;
        try { InstaBoxServerToken.Clear(); }
        finally { SuppressKeyPersistence = false; }
    }

    private void ClearGeminiKeyFromMemory()
    {
        SuppressKeyPersistence = true;
        try { GeminiKey.Clear(); }
        finally { SuppressKeyPersistence = false; }
    }

    public Preferences()
    {
        InitializeComponent();
        Theme.SelectedIndex = Math.Clamp(Read("Theme", 0), 0, 2);
        AppLanguage.SelectedIndex = Math.Clamp(Read("AppLanguage", 0), 0, 3);
        selectedIconColor = Math.Clamp(Read("IconColor", 0), 0, IconColorPalette.Swatches.Length - 1);
        BarTopper.SelectedIndex = Math.Clamp(Read("BarTopper", 0), 0, 4);
        ChristmasSnow.IsChecked = Read("ChristmasSnow", 0) == 1;
        Snow.IsEnabledSnow = ChristmasSnow.IsChecked == true;
        TrayIcon.SelectedIndex = Math.Clamp(Read("TrayIcon", 0), 0, 1);
        SetupIconColorSwatches();
        SetupDiyStudio();
        ApplyAppLanguage();
        Motion.IsChecked = Read("Motion", 1) == 1;
        Speak.IsChecked = Read("Speak", 0) == 1;
        ConfirmBeforeRunning.IsChecked = Read("RunDirectCommands", 1) != 1;
        GuideMode.IsChecked = Read("GuideMode", 0) == 1;
        SlowPointer.IsChecked = Read("SlowPointer", 0) == 1;
        ContinuousVoice.IsChecked = Read("ContinuousVoice", 1) == 1;
        SingleButton.IsChecked = Read("SingleButton", 0) == 1;
        VisionUrl.Text = ReadString("VisionUrl");
        VisionModel.Text = ReadString("VisionModel");
        AsrUrl.Text = ReadString("AsrUrl");
        InstaBoxSandbox.Text = ReadString("InstaBoxSandbox");
        string savedPort = ReadString("InstaBoxPort");
        InstaBoxPort.Text = string.IsNullOrWhiteSpace(savedPort) ? "8000" : savedPort;
        LiveVoice.SelectedIndex = Math.Clamp(Read("LiveVoice", 0), 0, 2);
        SpeechLanguage.SelectedIndex = Math.Clamp(Read("SpeechLanguage", 0), 0, 2);
        WhisperModelTier.SelectedIndex = Math.Clamp(Read("WhisperModelTier", 0), 0, LocalWhisperAsr.Models.Length - 1);
        InstaBoxModelPreset.SelectedIndex = 2;
        InstaBoxAddModelBox.SelectedIndex = 2;
        RefreshWhisperStatus();
        ShowLiveChoice();
        UpdateDirectHint();

        ConfirmBeforeRunning.Click += (_, _) =>
        {
            Save("RunDirectCommands", ConfirmBeforeRunning.IsChecked == false ? 1 : 0);
            UpdateDirectHint();
        };
        GuideMode.Click += (_, _) => Save("GuideMode", GuideMode.IsChecked == true ? 1 : 0);
        SlowPointer.Click += (_, _) => Save("SlowPointer", SlowPointer.IsChecked == true ? 1 : 0);
        ContinuousVoice.Click += (_, _) => Save("ContinuousVoice", ContinuousVoice.IsChecked == true ? 1 : 0);
        SingleButton.Click += (_, _) => Save("SingleButton", SingleButton.IsChecked == true ? 1 : 0);
        VisionUrl.TextChanged += (_, _) => SaveString("VisionUrl", VisionUrl.Text.Trim());
        VisionModel.TextChanged += (_, _) => SaveString("VisionModel", VisionModel.Text.Trim());
        AsrUrl.TextChanged += (_, _) => SaveString("AsrUrl", AsrUrl.Text.Trim());
        InstaBoxSandbox.TextChanged += (_, _) => SaveString("InstaBoxSandbox", InstaBoxSandbox.Text.Trim());
        InstaBoxPort.TextChanged += (_, _) => SaveString("InstaBoxPort", InstaBoxPort.Text.Trim());
        Theme.SelectionChanged += (_, _) =>
        {
            Save("Theme", Theme.SelectedIndex);
            // Defer theme brush swap until after ComboBox popup closes to eliminate any UI stall.
            Dispatcher.BeginInvoke(ApplyTheme, System.Windows.Threading.DispatcherPriority.Background);
        };
        AppLanguage.SelectionChanged += (_, _) =>
        {
            Save("AppLanguage", AppLanguage.SelectedIndex);
            ApplyAppLanguage();
            CustomizationChanged?.Invoke();
        };
        BarTopper.SelectionChanged += (_, _) =>
        {
            Save("BarTopper", BarTopper.SelectedIndex);
            RefreshTopperMiniPreview();
            if (BarTopper.SelectedIndex == 4) DiyPadPanel.Visibility = Visibility.Visible;
            CustomizationChanged?.Invoke();
        };
        ChristmasSnow.Click += (_, _) =>
        {
            bool on = ChristmasSnow.IsChecked == true;
            Save("ChristmasSnow", on ? 1 : 0);
            Snow.IsEnabledSnow = on;
        };
        TrayIcon.SelectionChanged += (_, _) => Save("TrayIcon", TrayIcon.SelectedIndex);
        Motion.Click += (_, _) => Save("Motion", Motion.IsChecked == true ? 1 : 0);
        Speak.Click += (_, _) => Save("Speak", Speak.IsChecked == true ? 1 : 0);
        LiveVoice.SelectionChanged += (_, _) =>
        {
            Save("LiveVoice", LiveVoice.SelectedIndex);
            if (LiveVoice.SelectedIndex != 1) ClearGeminiKeyFromMemory();
            ShowLiveChoice();
        };
        SpeechLanguage.SelectionChanged += (_, _) => Save("SpeechLanguage", SpeechLanguage.SelectedIndex);
        WhisperModelTier.SelectionChanged += (_, _) =>
        {
            Save("WhisperModelTier", WhisperModelTier.SelectedIndex);
            RefreshWhisperStatus();
        };

        // Provider Directory search & category tabs (placeholder hides IMMEDIATELY on focus OR text)
        ProviderSearch.GotFocus += (_, _) => UpdateSearchPlaceholder();
        ProviderSearch.LostFocus += (_, _) => UpdateSearchPlaceholder();
        ProviderSearch.TextChanged += (_, _) =>
        {
            UpdateSearchPlaceholder();
            RefreshProviderList();
        };
        ClearProviderSearch.Click += (_, _) =>
        {
            ProviderSearch.Clear();
            ProviderSearch.Focus();
            UpdateSearchPlaceholder();
        };
        foreach (var chip in new[] { CatPopular, CatAll, CatChina, CatLocal, CatAgg, CatCloud })
        {
            chip.Checked += (_, _) =>
            {
                selectedCategory = chip.Tag as string ?? "Popular";
                RefreshProviderList();
            };
        }
        BackToProviders.Click += (_, _) => ShowProviderDirectory();
        ToggleVisionServer.Click += (_, _) =>
        {
            bool expand = VisionServerDetails.Visibility != Visibility.Visible;
            VisionServerDetails.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
            ToggleVisionServer.Content = expand ? "Hide" : "Configure";
        };
        RunDiagnosticsButton.Click += (_, _) => DiagnosticsRequested?.Invoke();
        Sections.SelectionChanged += (_, e) =>
        {
            if (e.Source == Sections && Sections.SelectedIndex == 4)
                DiagnosticsRequested?.Invoke();
        };
        Done.Click += (_, _) => Close();
        Closing += (_, e) =>
        {
            ProviderApiKey.Clear();
            if (shuttingDown) return;
            e.Cancel = true;
            ExitFullScreen();
            Hide();
        };
        SourceInitialized += (_, _) => ApplyTheme();
        SystemEvents.UserPreferenceChanged += PreferenceChanged;
        ApplyTheme();
        RefreshProviderList();
    }

    private void OpenSponsor(object sender, RoutedEventArgs e) => SponsorClicked?.Invoke();

    private void SetupIconColorSwatches()
    {
        IconColorSwatches.Children.Clear();
        for (int i = 0; i < IconColorPalette.Swatches.Length; i++)
        {
            int idx = i;
            var sw = IconColorPalette.Swatches[i];
            bool selected = idx == selectedIconColor;
            var btn = new Button
            {
                Width = 24,
                Height = 24,
                MinWidth = 24,
                MinHeight = 24,
                Padding = new Thickness(0),
                Margin = new Thickness(4, 0, 0, 0),
                ToolTip = sw.Name,
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Cursor = Cursors.Hand,
                Content = new Border
                {
                    Width = 20,
                    Height = 20,
                    CornerRadius = new CornerRadius(10),
                    Background = new SolidColorBrush(sw.Color),
                    BorderBrush = selected ? new SolidColorBrush(Color.FromRgb(62, 207, 142)) : new SolidColorBrush(Color.FromArgb(120, 140, 140, 150)),
                    BorderThickness = new Thickness(selected ? 2.2 : 1),
                    Child = selected
                        ? new TextBlock
                        {
                            Text = "✓",
                            FontSize = 10,
                            FontWeight = FontWeights.Bold,
                            Foreground = sw.UsesDarkGlyph ? Brushes.Black : Brushes.White,
                            HorizontalAlignment = HorizontalAlignment.Center,
                            VerticalAlignment = VerticalAlignment.Center
                        }
                        : null
                }
            };
            btn.Click += (_, _) =>
            {
                selectedIconColor = idx;
                Save("IconColor", idx);
                SetupIconColorSwatches();
                CustomizationChanged?.Invoke();
            };
            IconColorSwatches.Children.Add(btn);
        }
    }

    private void SetupDiyStudio()
    {
        RefreshTopperMiniPreview();
        DiySavedPreview.Source = BarTopperFactory.LoadCustomStickerBitmap();
        ToggleDiyPad.Click += (_, _) =>
        {
            bool show = DiyPadPanel.Visibility != Visibility.Visible;
            DiyPadPanel.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            int lang = SelectedAppLanguage;
            ToggleDiyPad.Content = show
                ? AppUiLocale.T(lang, "Hide drawing pad", "收起畫板", "收起画板")
                : AppUiLocale.T(lang, "Open DIY drawing pad 🎨", "打開手繪 / 圖片貼紙畫板 🎨", "打开手绘 / 图片贴纸画板 🎨");
        };

        Color[] brushColors =
        [
            Colors.White,
            Color.FromRgb(239, 68, 68),
            Color.FromRgb(34, 197, 94),
            Color.FromRgb(250, 204, 21),
            Color.FromRgb(56, 189, 248),
            Colors.Black
        ];
        void RebuildPalette()
        {
            DiyBrushPalette.Children.Clear();
            foreach (var col in brushColors)
            {
                var c = col;
                bool active = diyBrushColor == c;
                var b = new Button
                {
                    Width = 22,
                    Height = 22,
                    MinWidth = 22,
                    MinHeight = 22,
                    Padding = new Thickness(0),
                    Margin = new Thickness(0, 0, 5, 0),
                    Background = Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Cursor = Cursors.Hand,
                    Content = new Border
                    {
                        Width = 17,
                        Height = 17,
                        CornerRadius = new CornerRadius(9),
                        Background = new SolidColorBrush(c),
                        BorderBrush = active ? new SolidColorBrush(Color.FromRgb(62, 207, 142)) : new SolidColorBrush(Color.FromArgb(130, 150, 150, 160)),
                        BorderThickness = new Thickness(active ? 2 : 1)
                    }
                };
                b.Click += (_, _) => { diyBrushColor = c; RebuildPalette(); };
                DiyBrushPalette.Children.Add(b);
            }
            foreach (double sz in new[] { 2.5, 4.5, 7.5 })
            {
                double s = sz;
                bool active = Math.Abs(diyBrushWidth - s) < 0.1;
                var b = new Button
                {
                    Width = 22,
                    Height = 22,
                    MinWidth = 22,
                    MinHeight = 22,
                    Padding = new Thickness(0),
                    Margin = new Thickness(3, 0, 0, 0),
                    Background = Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Cursor = Cursors.Hand,
                    Content = new System.Windows.Shapes.Ellipse
                    {
                        Width = s + 3.5,
                        Height = s + 3.5,
                        Fill = active ? new SolidColorBrush(Color.FromRgb(62, 207, 142)) : new SolidColorBrush(Color.FromRgb(140, 140, 150))
                    }
                };
                b.Click += (_, _) => { diyBrushWidth = s; RebuildPalette(); };
                DiyBrushPalette.Children.Add(b);
            }
        }
        RebuildPalette();

        DiyCanvas.MouseLeftButtonDown += (_, e) =>
        {
            DiyCanvas.CaptureMouse();
            var pt = e.GetPosition(DiyCanvas);
            activeDiyStroke = new System.Windows.Shapes.Polyline
            {
                Stroke = new SolidColorBrush(diyBrushColor),
                StrokeThickness = diyBrushWidth,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                StrokeLineJoin = PenLineJoin.Round
            };
            activeDiyStroke.Points.Add(pt);
            activeDiyStroke.Points.Add(new Point(pt.X + 0.2, pt.Y + 0.2));
            DiyCanvas.Children.Add(activeDiyStroke);
            diyStrokes.Add(activeDiyStroke);
        };
        DiyCanvas.MouseMove += (_, e) =>
        {
            if (activeDiyStroke == null || e.LeftButton != MouseButtonState.Pressed) return;
            var pt = e.GetPosition(DiyCanvas);
            if (pt.X >= 0 && pt.X <= DiyCanvas.Width && pt.Y >= 0 && pt.Y <= DiyCanvas.Height)
                activeDiyStroke.Points.Add(pt);
        };
        DiyCanvas.MouseLeftButtonUp += (_, _) =>
        {
            activeDiyStroke = null;
            DiyCanvas.ReleaseMouseCapture();
        };

        DiyUndo.Click += (_, _) =>
        {
            if (diyStrokes.Count == 0) return;
            var last = diyStrokes[^1];
            diyStrokes.RemoveAt(diyStrokes.Count - 1);
            DiyCanvas.Children.Remove(last);
        };
        DiyClear.Click += (_, _) =>
        {
            diyStrokes.Clear();
            DiyCanvas.Children.Clear();
        };
        DiyImport.Click += (_, _) =>
        {
            var dlg = new OpenFileDialog
            {
                Filter = "Images (*.png;*.jpg;*.jpeg;*.bmp;*.gif)|*.png;*.jpg;*.jpeg;*.bmp;*.gif",
                Title = "Select sticker image"
            };
            if (dlg.ShowDialog() == true)
            {
                try
                {
                    BarTopperFactory.ImportImageAsSticker(dlg.FileName, BarTopperFactory.CustomStickerPath);
                    DiySavedPreview.Source = BarTopperFactory.LoadCustomStickerBitmap();
                    BarTopper.SelectedIndex = 4;
                    DiyStatus.Text = AppUiLocale.T(SelectedAppLanguage, "Imported image applied above your bar!", "已匯入圖片並掛在輸入框上方！", "已导入图片并挂在输入框上方！");
                    CustomizationChanged?.Invoke();
                }
                catch (Exception err)
                {
                    DiyStatus.Text = err.Message;
                }
            }
        };
        DiySave.Click += (_, _) =>
        {
            if (diyStrokes.Count == 0) return;
            try
            {
                BarTopperFactory.SaveCanvasToPng(DiyCanvas, BarTopperFactory.CustomStickerPath);
                DiySavedPreview.Source = BarTopperFactory.LoadCustomStickerBitmap();
                BarTopper.SelectedIndex = 4;
                RefreshTopperMiniPreview();
                DiyStatus.Text = AppUiLocale.T(SelectedAppLanguage, "Saved! Perched above your command bar.", "已儲存並掛在輸入框上方！", "已保存并挂在输入框上方！");
                CustomizationChanged?.Invoke();
            }
            catch (Exception err)
            {
                DiyStatus.Text = err.Message;
            }
        };
    }

    private void RefreshTopperMiniPreview()
    {
        TopperMiniPreview.Content = BarTopperFactory.Build(SelectedBarTopper, scale: 0.68);
    }

    private void ApplyAppLanguage()
    {
        int lang = SelectedAppLanguage;
        if (Sections.Items.Count >= 5)
        {
            ((TabItem)Sections.Items[0]).Header = AppUiLocale.T(lang, "General", "一般", "通用");
            ((TabItem)Sections.Items[1]).Header = AppUiLocale.T(lang, "Voice", "語音", "语音");
            ((TabItem)Sections.Items[2]).Header = AppUiLocale.T(lang, "Models", "模型", "模型");
            ((TabItem)Sections.Items[3]).Header = AppUiLocale.T(lang, "Connections", "連線", "连接");
            ((TabItem)Sections.Items[4]).Header = AppUiLocale.T(lang, "Status", "狀態", "状态");
        }
        GeneralTitle.Text = AppUiLocale.T(lang, "General", "一般", "通用");
        GeneralSubtitle.Text = AppUiLocale.T(lang, "Appearance, app language, icon colors, and Christmas DIY.", "外觀、應用語言、圖示顏色與聖誕節 DIY 裝扮。", "外观、应用语言、图标颜色与圣诞节 DIY 装扮。");
        AppearanceHeading.Text = AppUiLocale.T(lang, "Appearance & Language", "外觀與語言", "外观与语言");
        ThemeRowTitle.Text = AppUiLocale.T(lang, "Theme", "主題外觀", "主题外观");
        ThemeRowDesc.Text = AppUiLocale.T(lang, "Pure black dark mode, crisp light mode, or follow Windows.", "純黑深色模式、純白淺色模式或跟隨 Windows。", "纯黑深色模式、纯白浅色模式或跟随 Windows。");
        AppLanguageTitle.Text = AppUiLocale.T(lang, "App language", "應用程式語言", "应用语言");
        AppLanguageDesc.Text = AppUiLocale.T(lang, "Switch the interface language immediately without restarting.", "立即切換介面語言，無需重新啟動。", "立即切换界面语言，无需重启。");
        IconColorTitle.Text = AppUiLocale.T(lang, "Icon color", "圖示顏色", "图标颜色");
        IconColorDesc.Text = AppUiLocale.T(lang, "Tint the bird medallion, command bar badge, and tray icon.", "自訂浮動小鳥徽章、輸入框與工作列圖示顏色。", "自定义浮动小鸟徽章、输入框与托盘图标颜色。");
        TrayIconTitle.Text = AppUiLocale.T(lang, "Tray icon", "系統匣圖示", "托盘图标");
        TrayIconDesc.Text = AppUiLocale.T(lang, "Icon shown in the Windows notification area.", "顯示在 Windows 右下角通知區域的圖示。", "显示在 Windows 右下角通知区域的图标。");
        MotionTitle.Text = AppUiLocale.T(lang, "Animations", "流暢動畫", "流畅动画");
        MotionDesc.Text = AppUiLocale.T(lang, "Smooth transitions and pointer glide.", "流暢轉場與游標滑動效果。", "流畅转场与光标滑动效果。");
        GuideRowTitle.Text = AppUiLocale.T(lang, "Onboarding guide", "開始引導", "开始引导");
        GuideRowDesc.Text = AppUiLocale.T(lang, "Replay mic test, permission guide, and voice picker.", "重新開啟麥克風測試、權限檢查與語音選擇。", "重新打开麦克风测试、权限检查与语音选择。");
        ChristmasHeading.Text = AppUiLocale.T(lang, "Merry Christmas · DIY Studio", "聖誕節 DIY 裝扮", "圣诞节 DIY 装扮");
        SnowRowTitle.Text = AppUiLocale.T(lang, "Merry Christmas · Snowfall", "聖誕快樂 · 下雪特效", "圣诞快乐 · 下雪特效");
        SnowRowDesc.Text = AppUiLocale.T(lang, "Gentle snowfall and winter snowdrift along the bottom edge.", "視窗中飄落柔和雪花並在底部堆起雪堆。", "窗口中飘落柔和雪花并在底部堆起雪堆。");
        TopperRowTitle.Text = AppUiLocale.T(lang, "Command bar topper", "輸入框上方掛件", "输入框上方挂件");
        TopperRowDesc.Text = AppUiLocale.T(lang, "Place a snowman, Santa hat, tree, or your own drawing above the input box.", "在輸入框與語音浮窗上方放置小雪人、聖誕帽、小聖誕樹或自己畫的貼紙。", "在输入框与语音浮窗上方放置小雪人、圣诞帽、小圣诞树或自己画的贴纸。");
        ShortcutsHeading.Text = AppUiLocale.T(lang, "Shortcuts", "快捷鍵", "快捷键");
        bool padVisible = DiyPadPanel.Visibility == Visibility.Visible;
        ToggleDiyPad.Content = padVisible
            ? AppUiLocale.T(lang, "Hide drawing pad", "收起畫板", "收起画板")
            : AppUiLocale.T(lang, "Open DIY drawing pad 🎨", "打開手繪 / 圖片貼紙畫板 🎨", "打开手绘 / 图片贴纸画板 🎨");
    }

    private void OnInstaBoxUseModelClick(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string modelId && modelId.Length > 0)
            InstaBoxModelUseRequested?.Invoke(modelId);
    }

    private void UpdateSearchPlaceholder()
    {
        bool showHint = !ProviderSearch.IsKeyboardFocused && ProviderSearch.Text.Length == 0;
        ProviderSearchHint.Visibility = showHint ? Visibility.Visible : Visibility.Collapsed;
        ClearProviderSearch.Visibility = ProviderSearch.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OnCalmScrollWheel(object sender, MouseWheelEventArgs e)
    {
        if (sender is not ScrollViewer sv || e.Handled) return;
        // Gentle, predictable scrolling (~50px per notch instead of erratic jumps).
        double step = -e.Delta * 0.42;
        sv.ScrollToVerticalOffset(Math.Clamp(sv.VerticalOffset + step, 0, sv.ScrollableHeight));
        e.Handled = true;
    }

    private void OnProviderListWheel(object sender, MouseWheelEventArgs e)
    {
        if (sender is not ListBox lb) return;
        var inner = FindChildScrollViewer(lb);
        if (inner == null) return;
        bool scrollingUp = e.Delta > 0;
        bool atTop = inner.VerticalOffset <= 0.5;
        bool atBottom = inner.VerticalOffset >= inner.ScrollableHeight - 0.5;
        if ((scrollingUp && atTop) || (!scrollingUp && atBottom) || inner.ScrollableHeight <= 0.5)
        {
            // Smoothly hand off to parent page ScrollViewer at boundaries instead of trapping wheel events.
            e.Handled = true;
            var parent = FindParentScrollViewer(lb);
            if (parent != null)
            {
                double step = -e.Delta * 0.42;
                parent.ScrollToVerticalOffset(Math.Clamp(parent.VerticalOffset + step, 0, parent.ScrollableHeight));
            }
            return;
        }
        inner.ScrollToVerticalOffset(Math.Clamp(inner.VerticalOffset - e.Delta * 0.38, 0, inner.ScrollableHeight));
        e.Handled = true;
    }

    private static ScrollViewer? FindChildScrollViewer(DependencyObject root)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is ScrollViewer sv) return sv;
            var nested = FindChildScrollViewer(child);
            if (nested != null) return nested;
        }
        return null;
    }

    private static ScrollViewer? FindParentScrollViewer(DependencyObject start)
    {
        var cur = VisualTreeHelper.GetParent(start);
        while (cur != null)
        {
            if (cur is ScrollViewer sv) return sv;
            cur = VisualTreeHelper.GetParent(cur);
        }
        return null;
    }

    private void OnDiagnosticActionClick(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string actionId && actionId.Length > 0)
            DiagnosticActionClicked?.Invoke(actionId);
    }

    internal void SetDiagnostics(IReadOnlyList<DiagnosticItem> items, int failCount, int warnCount)
    {
        DiagnosticList.ItemsSource = items;
        DiagnosticListGroup.Visibility = items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (failCount > 0)
        {
            DiagSummaryDot.Fill = new SolidColorBrush(Color.FromRgb(239, 68, 68));
            DiagSummaryTitle.Text = $"{failCount} issue{(failCount == 1 ? "" : "s")} blocking full control";
            DiagSummarySub.Text = $"Checked at {DateTime.Now:HH:mm:ss} · Fix red items below, then click Run diagnostics.";
        }
        else if (warnCount > 0)
        {
            DiagSummaryDot.Fill = new SolidColorBrush(Color.FromRgb(245, 158, 11));
            DiagSummaryTitle.Text = warnCount == 1
                ? "Ready · 1 optional item needs attention"
                : $"Ready · {warnCount} optional items need attention";
            DiagSummarySub.Text = $"Checked at {DateTime.Now:HH:mm:ss} · Local desktop control works; connect an AI model for autonomous multi-step control.";
        }
        else
        {
            DiagSummaryDot.Fill = new SolidColorBrush(Color.FromRgb(62, 207, 142));
            DiagSummaryTitle.Text = "All systems ready";
            DiagSummarySub.Text = $"Checked at {DateTime.Now:HH:mm:ss} · Permissions, OCR, app discovery, and AI model are healthy.";
        }
    }

    private void OnProviderRowClick(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string id && ProviderCatalog.Find(id) is { } info)
            ProviderSelected?.Invoke(info);
    }

    private void OnProviderRowMouseUp(object sender, MouseButtonEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string id && ProviderCatalog.Find(id) is { } info)
        {
            e.Handled = true;
            ProviderSelected?.Invoke(info);
        }
    }

    internal void RefreshProviderList()
    {
        var items = ProviderCatalog.Filter(ProviderSearch.Text, selectedCategory);
        ProviderCountBadge.Text = ProviderSearch.Text.Trim().Length > 0
            ? $"{items.Count} of {ProviderCatalog.All.Count}"
            : $"{ProviderCatalog.All.Count}";
        CatAll.Content = $"All ({ProviderCatalog.All.Count})";

        ProviderList.ItemsSource = items.Select(p =>
        {
            bool connected = activeProviderId != null && p.Id.Equals(activeProviderId, StringComparison.OrdinalIgnoreCase);
            bool saved = !connected && ProviderCatalog.HasSavedKey(p);
            string badge = connected ? "Active" : saved ? "Saved" : "";
            return new ProviderListItem(
                p.Id,
                p.Name,
                p.Subtitle,
                MakeInitials(p.Name),
                badge,
                connected ? Visibility.Visible : Visibility.Collapsed);
        }).ToArray();
    }

    private static string MakeInitials(string name)
    {
        var words = name.Split([' ', '-', '(', ')', '/'], StringSplitOptions.RemoveEmptyEntries);
        if (words.Length == 0) return "AI";
        if (words.Length == 1) return words[0][..Math.Min(2, words[0].Length)].ToUpperInvariant();
        return $"{char.ToUpperInvariant(words[0][0])}{char.ToUpperInvariant(words[1][0])}";
    }

    internal void ShowProviderDirectory()
    {
        SelectedProvider = null;
        ProviderApiKey.Clear();
        ProviderTestStatus.Text = "";
        ProviderDetailView.Visibility = Visibility.Collapsed;
        ProviderDirectoryView.Visibility = Visibility.Visible;
        RefreshProviderList();
    }

    internal void ShowProviderDetail(ProviderInfo info, string? savedModel, string? savedBaseUrl)
    {
        SelectedProvider = info;
        DetailProviderName.Text = info.Name;
        DetailProviderSubtitle.Text = info.Subtitle;
        DetailProtocolTag.Text = info.ProtocolTag;
        OpenProviderDocs.Visibility = !string.IsNullOrWhiteSpace(info.Doc) ? Visibility.Visible : Visibility.Collapsed;
        ProviderTestStatus.Text = "";

        DetailModelPanel.Visibility = info.IsJev ? Visibility.Collapsed : Visibility.Visible;
        ProviderModelBox.ItemsSource = info.Models;
        string modelToShow = !string.IsNullOrWhiteSpace(savedModel)
            ? savedModel
            : (info.Models.Length > 0 ? info.Models[0] : "");
        ProviderModelBox.Text = modelToShow;

        DetailKeyPanel.Visibility = Visibility.Visible;
        ProviderApiKey.Clear();
        bool hasSaved = ProviderCatalog.HasSavedKey(info);
        string? envKey = ProviderCatalog.ResolveEnvironmentKey(info);
        DetailKeyLabel.Text = info.IsLocal ? "API key (optional for local server)" : "API key";
        ClearProviderKey.Visibility = hasSaved ? Visibility.Visible : Visibility.Collapsed;
        DetailKeyHint.Text = hasSaved
            ? "A key is saved in Windows DPAPI. Leave blank to keep using it, or enter a new key."
            : envKey != null
                ? $"Detected key from environment ({string.Join(" / ", info.Env)}). Leave blank to use it."
                : info.IsLocal
                    ? "Local servers usually need no key. Leave blank unless your server requires one."
                    : "Encrypted locally with Windows DPAPI for your Windows user account.";

        DetailEndpointPanel.Visibility = info.IsJev ? Visibility.Collapsed : Visibility.Visible;
        ProviderBaseUrl.Text = !string.IsNullOrWhiteSpace(savedBaseUrl) ? savedBaseUrl : info.Api;

        DetailOptionsPanel.Visibility = info.IsJev ? Visibility.Collapsed : Visibility.Visible;
        UseForVisionRow.Visibility = !info.IsAnthropic && !info.IsJev ? Visibility.Visible : Visibility.Collapsed;
        UseProviderForVision.IsChecked = false;

        SaveConnectProvider.Content = info.IsJev ? "Use TypeSafe Jev" : "Connect & save";
        TestProviderButton.Visibility = info.IsJev ? Visibility.Collapsed : Visibility.Visible;

        ProviderDirectoryView.Visibility = Visibility.Collapsed;
        ProviderDetailView.Visibility = Visibility.Visible;
    }

    internal void UpdateActiveModel(ModelClient? client, string? providerId = null, string? subtitle = null)
    {
        activeProviderId = client == null ? null : (providerId ?? (client is Codex ? "chatgpt" : client is JevModel ? "typesafe-jev" : "custom"));
        if (client == null)
        {
            ActiveStatusDot.Fill = (Brush)Application.Current.Resources["TextTertiary"];
            ActiveModelTitle.Text = "No model connected";
            ActiveModelSub.Text = "Choose ChatGPT, InstaBox GPU, or a provider below.";
            DisconnectActive.Visibility = Visibility.Collapsed;
            Connect.Content = "Sign in";
            Provider.Text = "Direct OAuth browser sign-in with your ChatGPT account — no Codex CLI or API key needed.";
        }
        else
        {
            ActiveStatusDot.Fill = new SolidColorBrush(Color.FromRgb(62, 207, 142)); // #3ECF8E surgical emerald
            ActiveModelTitle.Text = client is ChatGPTAccount chatGpt
                ? $"ChatGPT · {chatGpt.Model}"
                : client is Codex codex
                    ? $"ChatGPT · {codex.Model}"
                    : client.Name;
            ActiveModelSub.Text = subtitle ?? (client is JevModel
                ? "TypeSafe Jev · Single-control selector"
                : client is ChatGPTAccount acct
                    ? (!string.IsNullOrWhiteSpace(acct.Email) ? $"Signed in as {acct.Email} (Direct OAuth)" : "Signed in via ChatGPT OAuth")
                    : client is Codex
                        ? "Signed in via Codex CLI"
                        : "Connected via API");
            DisconnectActive.Visibility = Visibility.Visible;
            if (client is ChatGPTAccount gptAcct)
            {
                Connect.Content = "Sign out";
                Provider.Text = !string.IsNullOrWhiteSpace(gptAcct.Email)
                    ? $"Signed in as {gptAcct.Email}. Switch ChatGPT models above anytime."
                    : $"Signed in ({gptAcct.Model}). Switch ChatGPT models above anytime.";
            }
            else if (client is Codex codexClient)
            {
                Connect.Content = "Disconnect ChatGPT";
                Provider.Text = $"Signed in ({codexClient.Model}). Switch models above anytime.";
            }
            else
            {
                Connect.Content = "Sign in";
                Provider.Text = "Direct OAuth browser sign-in with your ChatGPT account — no Codex CLI or API key needed.";
            }
        }
        RefreshProviderList();
    }

    internal void RefreshWhisperStatus(string? customStatus = null)
    {
        int tier = Math.Clamp(WhisperModelTier.SelectedIndex, 0, LocalWhisperAsr.Models.Length - 1);
        var spec = LocalWhisperAsr.GetSpec(tier);
        bool downloaded = LocalWhisperAsr.IsModelDownloaded(tier);
        if (!string.IsNullOrWhiteSpace(customStatus))
        {
            WhisperModelStatus.Text = customStatus;
            return;
        }
        WhisperModelStatus.Text = downloaded
            ? $"{spec.DisplayName} is downloaded and ready offline (English + 中文)."
            : $"{spec.DisplayName} — not downloaded yet (auto-downloads on first mic press, or download now).";
        DownloadWhisperButton.Content = downloaded ? "Ready" : "Download";
        DownloadWhisperButton.IsEnabled = !downloaded;
    }

    private void UpdateDirectHint() =>
        DirectHint.Visibility = ConfirmBeforeRunning.IsChecked == false ? Visibility.Visible : Visibility.Collapsed;

    private bool IsCodexCliInstalled()
    {
        try
        {
            _ = Codex.Locate();
            return true;
        }
        catch (InvalidOperationException)
        {
            return false;
        }
    }

    private void ShowLiveChoice()
    {
        bool gemini = LiveVoice.SelectedIndex == 1;
        bool codex = LiveVoice.SelectedIndex == 2;
        GeminiKeyPanel.Visibility = gemini ? Visibility.Visible : Visibility.Collapsed;
        BlinkDiveLiveHint.Visibility = gemini ? Visibility.Collapsed : Visibility.Visible;
        if (codex)
        {
            if (!ChatGPTAccount.HasCodexCredentialConsent() && ChatGPTAccount.HasCodexAuthFile())
            {
                var consent = MessageBox.Show(
                    this,
                    "BlinkDive can read the Codex login already stored on this PC (~/.codex/auth.json). Tokens stay in Windows DPAPI and are never uploaded to BlinkDive. Allow this local read?",
                    "BlinkDive · Codex privacy",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Information);
                if (consent == MessageBoxResult.Yes)
                {
                    ChatGPTAccount.GrantCodexCredentialConsent();
                    _ = ChatGPTAccount.TryRestoreSaved();
                }
            }
            bool hasSession = ChatGPTAccount.HasCodexOrSavedSession();
            bool hasCli = IsCodexCliInstalled();
            CodexInstallPanel.Visibility = hasCli ? Visibility.Collapsed : Visibility.Visible;
            if (hasSession)
            {
                BlinkDiveLiveHint.Text = "Codex Live active — uses our full-duplex mic + ChatGPT voice endpoint for fast, accurate transcription.";
            }
            else if (hasCli)
            {
                BlinkDiveLiveHint.Text = "Codex CLI detected. Sign in with ChatGPT (or run codex login) to activate Codex Live.";
            }
            else
            {
                BlinkDiveLiveHint.Text = "Codex CLI is not installed yet. Click Install Codex below to set it up in one click.";
            }
        }
        else
        {
            CodexInstallPanel.Visibility = Visibility.Collapsed;
            if (!gemini)
                BlinkDiveLiveHint.Text = "Local dictation stays on this PC. Press Esc twice to stop.";
        }
    }

    private async void InstallCodexClicked(object sender, RoutedEventArgs e)
    {
        var answer = MessageBox.Show(
            this,
            "Install OpenAI Codex CLI now?\n\nThis will run:\nnpm install -g @openai/codex",
            "Confirm Codex Installation",
            MessageBoxButton.YesNo,
            MessageBoxImage.Question);
        if (answer != MessageBoxResult.Yes) return;

        InstallCodexButton.IsEnabled = false;
        InstallCodexButton.Content = "Installing…";
        CodexLiveStatusTitle.Text = "Installing Codex CLI…";
        CodexLiveStatusDesc.Text = "Running npm install -g @openai/codex in the background…";
        ShowFeedback("Installing @openai/codex…");

        try
        {
            string? npmPath = FindNpmCommand();
            if (npmPath == null)
            {
                CodexLiveStatusTitle.Text = "Node.js / npm not found";
                CodexLiveStatusDesc.Text = "Install Node.js 20+ from nodejs.org first, then click Install Codex again.";
                ShowFeedback("Node.js (npm) is required to install @openai/codex.");
                return;
            }

            var psi = new System.Diagnostics.ProcessStartInfo
            {
                FileName = npmPath,
                Arguments = "install -g @openai/codex",
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            using var proc = System.Diagnostics.Process.Start(psi)
                ?? throw new InvalidOperationException("Could not start npm.");
            var stdoutTask = proc.StandardOutput.ReadToEndAsync();
            var stderrTask = proc.StandardError.ReadToEndAsync();
            using var cts = new CancellationTokenSource(TimeSpan.FromMinutes(3));
            await proc.WaitForExitAsync(cts.Token);
            await Task.WhenAll(stdoutTask, stderrTask);

            if (proc.ExitCode == 0 && IsCodexCliInstalled())
            {
                CodexLiveStatusTitle.Text = "Codex CLI installed";
                CodexLiveStatusDesc.Text = "Ready! Sign in with ChatGPT to activate Codex Live.";
                ShowFeedback("Codex CLI installed successfully.");
                ShowLiveChoice();
                DiagnosticsRequested?.Invoke();
            }
            else
            {
                string err = (stderrTask.Result ?? "").Trim();
                if (err.Length > 180) err = err[..180] + "…";
                CodexLiveStatusTitle.Text = "Installation failed";
                CodexLiveStatusDesc.Text = string.IsNullOrWhiteSpace(err) ? $"npm exited with code {proc.ExitCode}." : err;
                ShowFeedback($"Codex install failed (exit {proc.ExitCode}).");
            }
        }
        catch (OperationCanceledException)
        {
            CodexLiveStatusTitle.Text = "Installation timed out";
            CodexLiveStatusDesc.Text = "Check your internet connection and try again.";
            ShowFeedback("Codex install timed out.");
        }
        catch (Exception err)
        {
            CodexLiveStatusTitle.Text = "Installation error";
            CodexLiveStatusDesc.Text = err.Message;
            ShowFeedback($"Codex install failed: {err.Message}");
        }
        finally
        {
            InstallCodexButton.Content = "Install Codex";
            InstallCodexButton.IsEnabled = true;
        }
    }

    private static string? FindNpmCommand()
    {
        string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
        foreach (string dir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            string candidate = Path.Combine(dir.Trim(), "npm.cmd");
            if (File.Exists(candidate)) return candidate;
        }
        string pf = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "nodejs", "npm.cmd");
        return File.Exists(pf) ? pf : null;
    }

    public void Shutdown()
    {
        shuttingDown = true;
        ClearGeminiKeyFromMemory();
        ClearInstaBoxKeyFromMemory();
        ClearInstaBoxServerTokenFromMemory();
        ProviderApiKey.Clear();
        SystemEvents.UserPreferenceChanged -= PreferenceChanged;
        Close();
    }

    private void PreferenceChanged(object sender, UserPreferenceChangedEventArgs args) =>
        Dispatcher.InvokeAsync(ApplyTheme);

    internal static int Read(string name, int fallback) =>
        Registry.GetValue(RegistryKeyPath, name, fallback) as int? ?? fallback;

    internal static string ReadString(string name) =>
        Registry.GetValue(RegistryKeyPath, name, "") as string ?? "";

    internal void SaveString(string name, string value)
    {
        try { Registry.SetValue(RegistryKeyPath, name, value); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            ShowFeedback("Windows could not save this preference.");
        }
    }

    internal void Save(string name, int value)
    {
        try { Registry.SetValue(RegistryKeyPath, name, value); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            ShowFeedback("Windows could not save this preference.");
        }
    }

    private void OpenSetupGuideClicked(object sender, RoutedEventArgs e)
    {
        var setup = new StartSetup(previewOnly: false) { Owner = this };
        setup.ShowDialog();
        ContinuousVoice.IsChecked = Read("ContinuousVoice", 1) == 1;
        LiveVoice.SelectedIndex = Math.Clamp(Read("LiveVoice", 0), 0, 2);
        ChristmasSnow.IsChecked = Read("ChristmasSnow", 0) == 1;
        Snow.IsEnabledSnow = ChristmasSnow.IsChecked == true;
        ShowLiveChoice();
    }

    public void ShowFeedback(string message)
    {
        Feedback.Text = message;
        FeedbackBar.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    internal void ApplyThemeNowForTest() => ApplyTheme();

    private void ApplyTheme()
    {
        if (applyingTheme) return;
        applyingTheme = true;
        try
        {
            const string systemKey = @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
            bool light = Theme.SelectedIndex == 1 || (Theme.SelectedIndex == 0 &&
                Registry.GetValue(systemKey, "AppsUseLightTheme", 1) as int? != 0);

            // NOTE: Never mutate experimental .NET 10 Window.ThemeMode here — reloading Fluent
            // resource dictionaries while a ComboBox popup is closing causes a UI freeze.
            // Every control template uses DynamicResource brushes frozen below for 0ms switching.
            var resources = Application.Current.Resources;
            void Set(string name, string day, string night, Brush contrast)
            {
                if (SystemParameters.HighContrast)
                {
                    resources[name] = contrast;
                    return;
                }
                var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(light ? day : night));
                brush.Freeze();
                resources[name] = brush;
            }

            // Pure black (#000000) Dark Mode + crisp pure white Light Mode (Linear / Raycast / macOS tokens)
            Set("WinBg", "#F5F5F7", "#000000", SystemColors.WindowBrush);
            Set("Panel", "#FFFFFF", "#000000", SystemColors.WindowBrush);
            Set("GroupFill", "#FAFAFC", "#0A0A0C", SystemColors.WindowBrush);
            Set("PopupBg", "#FFFFFF", "#0E0E11", SystemColors.WindowBrush);
            Set("CardHover", "#F1F1F4", "#121216", SystemColors.ControlBrush);
            Set("SecondaryBg", "#FFFFFF", "#111114", SystemColors.ControlBrush);
            Set("PrimaryBg", "#111113", "#FFFFFF", SystemColors.HighlightBrush);
            Set("PrimaryFg", "#FFFFFF", "#000000", SystemColors.HighlightTextBrush);
            Set("NavHover", "#0A000000", "#0DFFFFFF", SystemColors.ControlBrush);
            Set("NavSelected", "#11000000", "#16FFFFFF", SystemColors.HighlightBrush);
            Set("GlassPanel", "#F5FFFFFF", "#F2050507", SystemColors.WindowBrush);
            Set("GlassBorder", "#1F000000", "#22FFFFFF", SystemColors.ActiveBorderBrush);
            Set("SubtlePill", "#EFEFF2", "#141418", SystemColors.ControlBrush);
            Set("FieldFill", "#FFFFFF", "#060608", SystemColors.WindowBrush);
            Set("FieldBorder", "#D8D8DE", "#222228", SystemColors.ActiveBorderBrush);
            Set("BorderStrong", "#B8B8C2", "#34343D", SystemColors.ActiveBorderBrush);
            Set("FocusStroke", "#111113", "#FFFFFF", SystemColors.HighlightBrush);
            Set("ScrollThumb", "#C7C7CC", "#26262C", SystemColors.ControlDarkBrush);
            Set("ToggleStrokeOff", "#8E8E93", "#52525B", SystemColors.ControlDarkBrush);
            Set("ToggleThumbOff", "#FFFFFF", "#A1A1AA", SystemColors.WindowTextBrush);
            Set("ToggleTrackOff", "#D1D1D6", "#222227", SystemColors.ControlBrush);
            Set("Ink", "#111113", "#F5F5F7", SystemColors.WindowTextBrush);
            Set("Muted", "#636366", "#8E8E93", SystemColors.WindowTextBrush);
            Set("TextTertiary", "#8E8E93", "#5C5C63", SystemColors.GrayTextBrush);
            Set("Outline", "#E5E5EA", "#1A1A1F", SystemColors.ActiveBorderBrush);
            Set("Mint", "#111113", "#3ECF8E", SystemColors.HighlightBrush);
            Set("OnMint", "#FFFFFF", "#000000", SystemColors.HighlightTextBrush);
            Set("StopColor", "#D94848", "#E05252", SystemColors.HighlightBrush);

            var handle = new WindowInteropHelper(this).Handle;
            int dark = light ? 0 : 1;
            int roundCorners = 2; // DWMWCP_ROUND
            int captionColor = light ? 0x00F7F5F5 : 0x00000000; // True pure black #000000 title bar in dark mode
            if (handle != 0)
            {
                DwmSetWindowAttribute(handle, 20, ref dark, sizeof(int));
                DwmSetWindowAttribute(handle, 33, ref roundCorners, sizeof(int));
                DwmSetWindowAttribute(handle, 35, ref captionColor, sizeof(int));
            }
        }
        finally
        {
            applyingTheme = false;
        }
    }

    public bool Animate => Motion.IsChecked == true && SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast;

    public void Reveal(UIElement element)
    {
        if (!Animate) return;
        var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
        var duration = TimeSpan.FromMilliseconds(200);
        element.BeginAnimation(OpacityProperty, new DoubleAnimation(0.0, 1, duration)
            { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
        if (element.RenderTransform is TransformGroup group &&
            group.Children.Count >= 2 &&
            group.Children[0] is ScaleTransform scale &&
            group.Children[1] is TranslateTransform shift)
        {
            scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.96, 1, duration)
                { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
            scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(0.96, 1, duration)
                { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
            shift.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(-6, 0, duration)
                { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
        }
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (e.Key is not (Key.F11 or Key.Escape)) return;
        e.Handled = true;
        if (e.IsRepeat) return;
        if (beforeFullScreen != null) ExitFullScreen();
        else if (e.Key == Key.Escape)
        {
            if (ProviderDetailView.Visibility == Visibility.Visible) ShowProviderDirectory();
            else Close();
        }
        else
        {
            beforeFullScreen = WindowState;
            WindowState = WindowState.Normal;
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            WindowState = WindowState.Maximized;
            ShortcutHint.Text = "Esc or F11 to leave full screen";
        }
    }

    public string Shortcut { get; set; } = "";

    private void ExitFullScreen()
    {
        if (beforeFullScreen is not { } state) return;
        WindowState = WindowState.Normal;
        ResizeMode = ResizeMode.CanResize;
        WindowStyle = WindowStyle.SingleBorderWindow;
        WindowState = state;
        beforeFullScreen = null;
        ShortcutHint.Text = Shortcut;
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(nint hwnd, int attribute, ref int value, int size);
}
