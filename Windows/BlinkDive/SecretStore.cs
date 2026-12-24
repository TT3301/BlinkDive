using Microsoft.Win32;
using System.Security.Cryptography;
using System.Text;
using System.IO;

namespace BlinkDive;

internal static class SecretStore
{
    private const string RegistryKeyPath = @"HKEY_CURRENT_USER\Software\BlinkDive";
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("BlinkDive.Windows.Secrets");

    internal static string Load(string name)
    {
        if (!ChatGPTAccount.HasCodexCredentialConsent()) return "";
        return LoadProtected(name);
    }

    private static string LoadProtected(string name)
    {
        try
        {
            if (Registry.GetValue(RegistryKeyPath, name, null) is not string encoded || encoded.Length == 0)
                return "";
            byte[] protectedBytes = Convert.FromBase64String(encoded);
            byte[] plain = ProtectedData.Unprotect(protectedBytes, Entropy, DataProtectionScope.CurrentUser);
            return Encoding.UTF8.GetString(plain);
        }
        catch (Exception e) when (e is CryptographicException or FormatException or UnauthorizedAccessException or IOException)
        {
            return "";
        }
    }

    private static string ScopedName(ProviderInfo provider, string rawUrl)
    {
        var proto = provider.IsAnthropic ? ProviderProtocol.Anthropic : ProviderProtocol.OpenAI;
        string endpoint = ProviderCatalog.NormalizeEndpoint(rawUrl, proto);
        return "ExplicitProvider:" + provider.Id + ":" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(endpoint)));
    }

    internal static bool SaveExplicitProvider(ProviderInfo provider, string rawUrl, string value)
    {
        if (provider.IsChatGpt || provider.IsJev || string.IsNullOrWhiteSpace(value)) return false;
        string name = ScopedName(provider, rawUrl);
        Save(name, value);
        return LoadProtected(name) == value.Trim();
    }

    internal static string LoadExplicitProvider(ProviderInfo provider, string rawUrl)
    {
        if (provider.IsChatGpt || provider.IsJev) return "";
        try { return LoadProtected(ScopedName(provider, rawUrl)); }
        catch { return ""; }
    }

    internal static void DeleteExplicitProvider(ProviderInfo provider)
    {
        using var store = Registry.CurrentUser.OpenSubKey(@"Software\BlinkDive", writable:true);
        if (store == null) return;
        string prefix = "ExplicitProvider:" + provider.Id + ":";
        foreach (string name in store.GetValueNames().Where(n=>n.StartsWith(prefix,StringComparison.Ordinal)))
            store.DeleteValue(name,throwOnMissingValue:false);
    }

    internal static void Save(string name, string value)
    {
        try
        {
            string trimmed = value.Trim();
            if (trimmed.Length == 0)
            {
                Delete(name);
                return;
            }
            byte[] protectedBytes = ProtectedData.Protect(
                Encoding.UTF8.GetBytes(trimmed), Entropy, DataProtectionScope.CurrentUser);
            Registry.SetValue(RegistryKeyPath, name, Convert.ToBase64String(protectedBytes));
        }
        catch (Exception e) when (e is CryptographicException or UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
        }
    }

    internal static void Delete(string name)
    {
        try { Registry.CurrentUser.OpenSubKey(@"Software\BlinkDive", writable: true)?.DeleteValue(name, throwOnMissingValue: false); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
        }
    }
}
