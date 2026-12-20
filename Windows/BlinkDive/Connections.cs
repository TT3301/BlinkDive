using System.Net;
using System.Windows.Media.Imaging;
using QRCoder;

namespace BlinkDive;

public partial class Bar
{
    private readonly Preferences settings = new();
    private ModelClient? model;
    private int requestCount;
    private int unknownCount;
    private long inputTokens;
    private long outputTokens;
    private long cachedTokens;
    private int missingCache;
    private PhoneBridge? phone;
    private CommandReceipt? phoneReceipt;

    private void FinishPhoneCommand(CommandStatus status)
    {
        if (phoneReceipt == null) return;
        phoneReceipt.Status = status;
        phoneReceipt = null;
    }

    private void SetupPreferences()
    {
        settings.Connect.Click += ToggleCodex;
        settings.AddCodex.Click += ToggleCodex;
        settings.Models.SelectionChanged += SelectModel;
        settings.Pair.Click += TogglePhone;
        settings.Interfaces.SelectionChanged += ChangeAddress;
        settings.TrayIcon.SelectionChanged += (_, _) => UpdateTrayIcon();
        settings.IsVisibleChanged += (_, _) =>
        {
            if (!settings.IsVisible && running != null) Cancel();
        };
        var url = Environment.GetEnvironmentVariable("BLINKDIVE_CHAT_URL");
        var name = Environment.GetEnvironmentVariable("BLINKDIVE_MODEL");
        bool configured = Uri.TryCreate(url, UriKind.Absolute, out var uri) && !string.IsNullOrWhiteSpace(name);
        settings.UseApi.IsEnabled = configured;
        settings.SingleButton.IsEnabled = configured;
        settings.Endpoint.Text = configured ? $"{name} at {uri!.Host}" :
            "For another model, set BLINKDIVE_CHAT_URL and BLINKDIVE_MODEL, then reopen BlinkDive.";
        settings.UseApi.Click += (_, _) =>
        {
            Cancel();
            try
            {
                Connected(new ChatModel(url!, name!, settings.SingleButton.IsChecked == true));
                Report("Model connected.");
            }
            catch (InvalidOperationException error) { Report(error.Message); }
        };
        var environmentKey = Environment.GetEnvironmentVariable("TYPESAFE_API_KEY");
        string savedJevKey = SecretStore.Load("JevApiKey");
        settings.JevStatus.Text = JevModel.ValidKey(environmentKey) || JevModel.ValidKey(savedJevKey)
            ? "Leave blank to use the saved key or TYPESAFE_API_KEY, or enter a key for this connection."
            : "The key is stored with Windows DPAPI for this user account.";
        if (JevModel.ValidKey(savedJevKey) && model == null)
        {
            try { Connected(new JevModel(savedJevKey)); }
            catch (InvalidOperationException) { SecretStore.Delete("JevApiKey"); }
        }
        settings.UseJev.Click += (_, _) =>
        {
            string? key = settings.JevKey.Password;
            if (key.Length == 0) key = SecretStore.Load("JevApiKey");
            if (key.Length == 0) key = environmentKey;
            if (!JevModel.ValidKey(key))
            {
                Report("Enter a TypeSafe API key without spaces.");
                settings.JevKey.Focus();
                return;
            }
            Cancel();
            Connected(new JevModel(key!));
            SecretStore.Save("JevApiKey", key!);
            settings.JevKey.Clear();
            Report("Jev ready for single-control tasks.");
        };
        string savedGeminiKey = SecretStore.Load("GeminiApiKey");
        if (savedGeminiKey.Length > 0) settings.GeminiKey.Password = savedGeminiKey;
        settings.GeminiKey.PasswordChanged += (_, _) => SecretStore.Save("GeminiApiKey", settings.GeminiKey.Password);
        UpdateTrayIcon();
    }

    private void Connected(ModelClient client)
    {
        ForgetAnswer();
        model = client;
        settings.ShowProvider(client);
        requestCount = unknownCount = missingCache = 0;
        inputTokens = cachedTokens = outputTokens = 0;
        client.RequestFinished += usage => Dispatcher.InvokeAsync(() =>
        {
            if (model != client) return;
            requestCount++;
            if (usage == null) unknownCount++;
            else
            {
                inputTokens += usage.Input;
                outputTokens += usage.Output;
                cachedTokens += usage.Cached ?? 0;
                if (usage.Cached == null) missingCache++;
            }
            string cached = missingCache == 0 ? $"{cachedTokens:N0} cached" : "cache data incomplete";
            settings.Usage.Visibility = Visibility.Visible;
            settings.Usage.Text = $"{requestCount} requests · {inputTokens:N0} in ({cached}) · {outputTokens:N0} out" +
                (unknownCount == 0 ? "" : $" · {unknownCount} without usage");
        });
    }

    private void Options(object sender, RoutedEventArgs e) => OpenSettings();

    private void OpenSettings()
    {
        ForgetAnswer();
        Cancel();
        Hide();
        if (settings.WindowState == WindowState.Minimized) settings.WindowState = WindowState.Normal;
        settings.Show();
        settings.Activate();
        settings.Reveal(settings);
    }

    private void CloseSettings()
    {
        if (settings.IsVisible) settings.Close();
    }

    private void UpdateTrayIcon()
    {
        var old = tray.Icon;
        if (settings.TrayIcon.SelectedIndex == 1)
        {
            using var resource = Application.GetResourceStream(new Uri("/BlinkDive;component/Focus.ico", UriKind.Relative)).Stream;
            using var icon = new System.Drawing.Icon(resource, 32, 32);
            tray.Icon = (System.Drawing.Icon)icon.Clone();
        }
        else tray.Icon = System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!);
        old?.Dispose();
    }

    private async void ToggleCodex(object sender, RoutedEventArgs e)
    {
        bool register = sender == settings.AddCodex;
        if (running != null)
        {
            Cancel("Cancelled.");
            return;
        }
        if (!register && model != null)
        {
            Disconnect();
            Report("Model disconnected.");
            return;
        }
        settings.Connect.IsEnabled = !register;
        settings.AddCodex.IsEnabled = register;
        settings.ModelSetup.IsEnabled = false;
        var button = register ? settings.AddCodex : settings.Connect;
        var original = button.Content;
        button.Content = "Cancel";
        Report(register ? "Adding BlinkDive to Codex…" : "Connecting to Codex…");
        using var work = new CancellationTokenSource();
        running = work;
        Codex? client = null;
        try
        {
            client = new Codex(Codex.Locate());
            if (register)
            {
                await client.RegisterAsync(Environment.ProcessPath!, work.Token);
                work.Token.ThrowIfCancellationRequested();
                Report("Added to Codex. Start a new Codex session.");
                return;
            }
            var catalog = await client.ConnectAsync(work.Token, () => Report("Sign in to Codex in your browser."));
            work.Token.ThrowIfCancellationRequested();
            Connected(client);
            settings.Models.ItemsSource = catalog;
            settings.Models.SelectedIndex = 0;
            settings.Models.Visibility = Visibility.Visible;
            Report("Codex connected.");
        }
        catch (Exception error) { if (running == work) Report(Describe(error)); }
        finally
        {
            if (client != model) client?.Dispose();
            if (running == work) running = null;
            if (button.Content as string == "Cancel") button.Content = original;
            settings.Connect.IsEnabled = settings.AddCodex.IsEnabled = true;
            settings.ModelSetup.IsEnabled = true;
        }
    }

    private void Disconnect()
    {
        ForgetAnswer();
        if (model is JevModel) SecretStore.Delete("JevApiKey");
        model?.Dispose();
        model = null;
        settings.ShowProvider(null);
        settings.Usage.Visibility = Visibility.Collapsed;
        settings.Usage.Text = "";
        settings.Models.ItemsSource = null;
        settings.Models.Visibility = Visibility.Collapsed;
        StopPhone();
    }

    private void SelectModel(object sender, System.Windows.Controls.SelectionChangedEventArgs e)
    {
        if (model is not Codex codex || settings.Models.SelectedItem is not string selected) return;
        ForgetAnswer();
        codex.Model = selected;
    }

    private void TogglePhone(object sender, RoutedEventArgs e)
    {
        if (settings.Pairing.Visibility == Visibility.Visible)
        {
            StopPhone();
            Report("Pairing code revoked.");
            return;
        }
        var addresses = PhoneBridge.Addresses();
        if (addresses.Length == 0) { Report("Join a private Wi-Fi network first."); return; }
        settings.Pairing.Visibility = Visibility.Visible;
        settings.Pair.Content = "Disconnect";
        settings.Interfaces.ItemsSource = addresses;
        settings.Interfaces.SelectedIndex = 0;
    }

    private void StopPhone()
    {
        CloseServer();
        settings.Interfaces.ItemsSource = null;
        settings.Pair.Content = "Pair iPhone";
        settings.Pairing.Visibility = Visibility.Collapsed;
    }

    private void CloseServer()
    {
        settings.Code.Source = null;
        if (phone == null) return;
        if (phoneReceipt != null) Cancel("Phone disconnected. Preview cancelled.");
        _ = phone.DisposeAsync();
        phone = null;
    }

    private async void ChangeAddress(object sender, System.Windows.Controls.SelectionChangedEventArgs e)
    {
        CloseServer();
        if (settings.Interfaces.SelectedItem is not IPAddress address) return;
        PhoneBridge? server = null;
        try
        {
            server = new PhoneBridge(address, AskFromPhone, OfferCommand);
            phone = server;
            await server.StartAsync();
            if (server != phone) return;
            using var stream = new MemoryStream(PngByteQRCodeHelper.GetQRCode(server.PairingCode, QRCodeGenerator.ECCLevel.M, 6));
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.StreamSource = stream;
            image.EndInit();
            settings.Code.Source = image;
            Report("Pairing available for 24 hours on this network.");
        }
        catch (Exception)
        {
            if (server != phone) return;
            StopPhone();
            Report("Could not start pairing. Check the network and try again.");
        }
    }

    private async Task<string?> AskFromPhone(string question, Exchange? prior, CancellationToken token)
    {
        var client = await Dispatcher.InvokeAsync(() => model);
        token.ThrowIfCancellationRequested();
        if (client is not Codex) return null;
        return await client.AskAsync(question, prior, token);
    }

    private async Task<bool> OfferCommand(string command, CommandReceipt receipt, CancellationToken token) =>
        await Dispatcher.InvokeAsync(() =>
        {
            token.ThrowIfCancellationRequested();
            if (phoneReceipt != null || running != null || review != null || listener != null || settings.IsVisible ||
                speaker != null || gemini != null || previous != null ||
                (IsVisible && Input.Text.Length != 0)) return false;
            Present();
            Fill(command, requireReview: true);
            phoneReceipt = receipt;
            Report("From iPhone   ·   Review the command, then press Enter to preview.");
            return true;
        });
}
