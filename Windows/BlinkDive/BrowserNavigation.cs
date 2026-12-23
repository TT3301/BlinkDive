namespace BlinkDive;

internal static class BrowserNavigation
{
    // No typing into a page's editor and no treating a launch request as proof
    // of navigation. A failed/redirected address must not update session memory.
    internal static async Task<FrontWindow> NavigateAsync(string address, FrontWindow? submitted, CancellationToken token)
    {
        string url = Command.NormalizeUrl(address) ?? throw new InvalidOperationException("A valid HTTP(S) address is required.");
        token.ThrowIfCancellationRequested();
        FrontWindow? browser = submitted?.Refresh();
        if (browser != null && AppLauncher.IsBrowser(browser.ProcessName))
        {
            browser = await FrontWindow.ActivateWindowAsync(browser.Handle, token);
            if (BrowserNavigationReceipt.Matches(url,await browser.ReadBrowserAddressAsync(false,token),allowRootRedirect:false)) return browser;
            await browser.SendShortcutAsync(KeyShortcut.Parse("Ctrl+L"),token.ThrowIfCancellationRequested,token);
            await Task.Delay(100,token);
            if (await browser.ReadBrowserAddressAsync(true,token) == null)
                throw new InvalidOperationException("The browser address field could not be verified. Nothing was typed.");
            await browser.SendShortcutAsync(KeyShortcut.Parse("Ctrl+A"),token.ThrowIfCancellationRequested,token);
            await browser.TypeBrowserAddressAsync(url,token);
            if (!BrowserNavigationReceipt.Matches(url,await browser.ReadBrowserAddressAsync(true,token),allowRootRedirect:false))
                throw new InvalidOperationException("The requested address was not entered correctly. Navigation was not submitted.");
            await browser.SendShortcutAsync(KeyShortcut.Parse("Enter"),token.ThrowIfCancellationRequested,token);
        }
        else
        {
            token.ThrowIfCancellationRequested();
            AppLauncher.OpenUrlDefault(url);
            // Only verify the actual foreground browser, never inspect unrelated tabs.
            browser=null;
        }
        var clock=System.Diagnostics.Stopwatch.StartNew();
        while(clock.Elapsed<TimeSpan.FromSeconds(8))
        {
            token.ThrowIfCancellationRequested();
            var active=FrontWindow.Current();
            if(active!=null && AppLauncher.IsBrowser(active.ProcessName) &&
                (browser==null || browser.SameWindow(active)))
            {
                try
                {
                    if(BrowserNavigationReceipt.Matches(url,await active.ReadBrowserAddressAsync(false,token)))
                        return active;
                }
                catch(Exception) when(!token.IsCancellationRequested) { }
            }
            await Task.Delay(180,token);
        }
        throw new InvalidOperationException("Navigation was requested but the destination address could not be verified. I won't report it as opened.");
    }
}
