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
