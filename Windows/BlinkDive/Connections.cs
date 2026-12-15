using System.Net;
using System.Windows.Media.Imaging;
using QRCoder;

namespace BlinkDive;

public partial class Bar
{
    private Codex? codex;
    private PhoneBridge? phone;

    private void Options(object sender, RoutedEventArgs e)
    {
        Cancel();
        ShowSettings(Settings.Visibility != Visibility.Visible);
    }

    private void ShowSettings(bool open)
    {
        Settings.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        if (open) Position();
        else Input.Focus();
    }

    private async void ToggleCodex(object sender, RoutedEventArgs e)
    {
        Cancel();
        if (codex != null)
        {
            Disconnect();
            Report("Codex disconnected.");
            return;
        }
        Connect.IsEnabled = false;
        Report("Checking local Codex login…");
        using var work = new CancellationTokenSource();
        running = work;
        try
        {
            var client = new Codex(Codex.Locate());
            var catalog = await client.ConnectAsync(work.Token);
            work.Token.ThrowIfCancellationRequested();
            codex = client;
            Models.ItemsSource = catalog;
            Models.SelectedIndex = 0;
            Models.Visibility = Visibility.Visible;
            Connect.Content = "Disconnect";
            running = null;
            Report("Connected to Codex CLI. Model availability depends on your account.");
        }
        catch (Exception error) { if (running == work) Cancel(Describe(error)); }
        finally { Connect.IsEnabled = true; }
    }

    private void Disconnect()
    {
        previous = null;
        codex?.Dispose();
        codex = null;
        Models.ItemsSource = null;
        Models.Visibility = Visibility.Collapsed;
        Connect.Content = "Connect Codex";
        StopPhone();
    }

    private void SelectModel(object sender, System.Windows.Controls.SelectionChangedEventArgs e)
    {
        if (codex == null || Models.SelectedItem is not string model) return;
        previous = null;
        codex.Model = model;
    }

    private void TogglePhone(object sender, RoutedEventArgs e)
    {
        if (Pairing.Visibility == Visibility.Visible)
        {
            StopPhone();
            Report("Pairing code revoked.");
            return;
        }
        var addresses = PhoneBridge.Addresses();
        if (addresses.Length == 0) { Report("Join a private Wi-Fi network first."); return; }
        Pairing.Visibility = Visibility.Visible;
        Pair.Content = "Disconnect";
        Interfaces.ItemsSource = addresses;
        Interfaces.SelectedIndex = 0;
    }

    private void StopPhone()
    {
        CloseServer();
        Interfaces.ItemsSource = null;
        Pair.Content = "Pair iPhone";
        Pairing.Visibility = Visibility.Collapsed;
    }

    private void CloseServer()
    {
        Code.Source = null;
        if (phone == null) return;
        _ = phone.DisposeAsync();
        phone = null;
    }

    private async void ChangeAddress(object sender, System.Windows.Controls.SelectionChangedEventArgs e)
    {
        CloseServer();
        if (Interfaces.SelectedItem is not IPAddress address) return;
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
            Code.Source = image;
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
        var client = await Dispatcher.InvokeAsync(() => codex);
        token.ThrowIfCancellationRequested();
        if (client == null) return null;
        return await client.AskAsync(question, prior, token);
    }

    private async Task<bool> OfferCommand(string command, CancellationToken token) =>
        await Dispatcher.InvokeAsync(() =>
        {
            token.ThrowIfCancellationRequested();
            if (running != null || review != null || listener != null ||
                (IsVisible && Input.Text.Length != 0 && Settings.Visibility != Visibility.Visible)) return false;
            Present();
            Fill(command);
            Report("From iPhone   ·   Review the command, then press Enter to preview.");
            return true;
        });
}
