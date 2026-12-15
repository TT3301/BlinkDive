using Microsoft.Win32;
using System.Runtime.InteropServices;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace BlinkDive;

public partial class Preferences : Window
{
    private const string RegistryKeyPath = @"HKEY_CURRENT_USER\Software\BlinkDive";
    private WindowState? beforeFullScreen;
    private bool shuttingDown;

    public Preferences()
    {
        InitializeComponent();
        ModelSource.SelectionChanged += (_, _) =>
        {
            JevKey.Clear();
            ShowFeedback("");
            ShowProvider(null);
        };
        Theme.SelectedIndex = Math.Clamp(Read("Theme", 0), 0, 2);
        TrayIcon.SelectedIndex = Math.Clamp(Read("TrayIcon", 0), 0, 1);
        Motion.IsChecked = Read("Motion", 1) == 1;
        Speak.IsChecked = Read("Speak", 0) == 1;
        ConfirmBeforeRunning.IsChecked = Read("RunDirectCommands", 0) != 1;
        LiveVoice.SelectedIndex = Math.Clamp(Read("LiveVoice", 0), 0, 1);
        ShowLiveChoice();
        UpdateDirectHint();
        ConfirmBeforeRunning.Click += (_, _) =>
        {
            Save("RunDirectCommands", ConfirmBeforeRunning.IsChecked == false ? 1 : 0);
            UpdateDirectHint();
        };
        Theme.SelectionChanged += (_, _) => { Save("Theme", Theme.SelectedIndex); ApplyTheme(); };
        TrayIcon.SelectionChanged += (_, _) => Save("TrayIcon", TrayIcon.SelectedIndex);
        Motion.Click += (_, _) => Save("Motion", Motion.IsChecked == true ? 1 : 0);
        Speak.Click += (_, _) => Save("Speak", Speak.IsChecked == true ? 1 : 0);
        LiveVoice.SelectionChanged += (_, _) =>
        {
            Save("LiveVoice", LiveVoice.SelectedIndex);
            if (LiveVoice.SelectedIndex == 0) GeminiKey.Clear();
            ShowLiveChoice();
        };
        Done.Click += (_, _) => Close();
        Closing += (_, e) =>
        {
            JevKey.Clear();
            if (shuttingDown) return;
            e.Cancel = true;
            ExitFullScreen();
            Hide();
        };
        SourceInitialized += (_, _) => ApplyTheme();
        SystemEvents.UserPreferenceChanged += PreferenceChanged;
        ApplyTheme();
    }

    internal void ShowProvider(ModelClient? client)
    {
        bool jev = ModelSource.SelectedItem == JevOption;
        bool codex = ModelSource.SelectedItem == CodexOption;
        ModelSetup.Visibility = client == null ? Visibility.Visible : Visibility.Collapsed;
        JevOptions.Visibility = jev ? Visibility.Visible : Visibility.Collapsed;
        ChatOptions.Visibility = ModelSource.SelectedItem == ChatOption ? Visibility.Visible : Visibility.Collapsed;
        ModelConnection.Visibility = client != null || codex ? Visibility.Visible : Visibility.Collapsed;
        Provider.Text = client?.Name ?? "Use your Codex login.";
        Connect.Content = client == null ? "Connect Codex" : "Disconnect";
        ModelHint.Visibility = jev && client == null ? Visibility.Collapsed : Visibility.Visible;
        ModelHint.Text = client is JevModel
            ? "Jev selects one visible control per Task. It receives your goal and control names."
            : "Ask sends your question. Tasks may share visible control names.";
    }

    private void UpdateDirectHint() =>
        DirectHint.Visibility = ConfirmBeforeRunning.IsChecked == false ? Visibility.Visible : Visibility.Collapsed;

    private void ShowLiveChoice()
    {
        bool gemini = LiveVoice.SelectedIndex == 1;
        GeminiKeyPanel.Visibility = gemini ? Visibility.Visible : Visibility.Collapsed;
        BlinkDiveLiveHint.Visibility = gemini ? Visibility.Collapsed : Visibility.Visible;
    }

    public void Shutdown()
    {
        shuttingDown = true;
        GeminiKey.Clear();
        SystemEvents.UserPreferenceChanged -= PreferenceChanged;
        Close();
    }

    private void PreferenceChanged(object sender, UserPreferenceChangedEventArgs args) =>
        Dispatcher.InvokeAsync(ApplyTheme);

    private static int Read(string name, int fallback) =>
        Registry.GetValue(RegistryKeyPath, name, fallback) as int? ?? fallback;

    private void Save(string name, int value)
    {
        try { Registry.SetValue(RegistryKeyPath, name, value); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            ShowFeedback("Windows could not save this preference.");
        }
    }

    public void ShowFeedback(string message)
    {
        Feedback.Text = message;
        Feedback.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void ApplyTheme()
    {
        const string systemKey = @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
        bool light = Theme.SelectedIndex == 1 || (Theme.SelectedIndex == 0 &&
            Registry.GetValue(systemKey, "AppsUseLightTheme", 1) as int? != 0);
#pragma warning disable WPF0001 // .NET 10 marks programmatic Fluent theme switching as experimental.
        ThemeMode = light ? ThemeMode.Light : ThemeMode.Dark;
#pragma warning restore WPF0001
        var resources = Application.Current.Resources;
        void Set(string name, string day, string night, Brush contrast)
        {
            resources[name] = SystemParameters.HighContrast ? contrast :
                new SolidColorBrush((Color)ColorConverter.ConvertFromString(light ? day : night));
        }
        Set("Panel", "#F6F8FA", "#171C22", SystemColors.WindowBrush);
        Set("GroupFill", "#FFFFFF", "#222830", SystemColors.WindowBrush);
        Set("Ink", "#142031", "#F3F7FA", SystemColors.WindowTextBrush);
        Set("Muted", "#485970", "#B6C2CC", SystemColors.WindowTextBrush);
        Set("Outline", "#DDE3E8", "#38424D", SystemColors.ActiveBorderBrush);
        Set("Mint", "#006551", "#80F1CD", SystemColors.HighlightBrush);
        Set("OnMint", "#FFFFFF", "#072F2A", SystemColors.HighlightTextBrush);
        Set("StopColor", "#983B43", "#9A3842", SystemColors.HighlightBrush);
        var handle = new WindowInteropHelper(this).Handle;
        int dark = light ? 0 : 1;
        if (handle != 0) DwmSetWindowAttribute(handle, 20, ref dark, sizeof(int));
        // Fluent control templates can change height after the first measure.
        Dispatcher.InvokeAsync(() =>
        {
            foreach (var page in new[] { GeneralPage, ModelsPage, ConnectionsPage })
            {
                foreach (UIElement section in page.Children) section.InvalidateMeasure();
                page.InvalidateMeasure();
            }
        }, System.Windows.Threading.DispatcherPriority.Loaded);
    }

    public bool Animate => Motion.IsChecked == true && SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast;

    public void Reveal(UIElement element)
    {
        if (!Animate) return;
        var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
        element.BeginAnimation(OpacityProperty, new DoubleAnimation(0.45, 1, TimeSpan.FromMilliseconds(130))
            { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (e.Key is not (Key.F11 or Key.Escape)) return;
        e.Handled = true;
        if (e.IsRepeat) return;
        if (beforeFullScreen != null) ExitFullScreen();
        else if (e.Key == Key.Escape) Close();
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
