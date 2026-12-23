using System;

namespace BlinkDive;

internal static class BrowserNavigationReceipt
{
    // An address-bar observation verifies the destination, not page loading.
    // Never report a different host, a credential-bearing address, or a
    // different requested non-root path as successful.
    internal static bool Matches(string expected,string? observed,bool allowRootRedirect=true)
    {
        if (string.IsNullOrWhiteSpace(observed) ||
            Command.NormalizeUrl(expected) is not { } expectedUrl ||
            Command.NormalizeUrl(observed.Trim()) is not { } actualUrl ||
            !Uri.TryCreate(expectedUrl,UriKind.Absolute,out var e) ||
            !Uri.TryCreate(actualUrl,UriKind.Absolute,out var a))return false;
        static string Host(Uri u)=>u.IdnHost.StartsWith("www.",StringComparison.OrdinalIgnoreCase)?u.IdnHost[4..]:u.IdnHost;
        if(!Host(e).Equals(Host(a),StringComparison.OrdinalIgnoreCase))return false;
        if(e.Port!=a.Port && !(e.IsDefaultPort&&a.IsDefaultPort))return false;
        if(e.Scheme=="https"&&a.Scheme!="https")return false;
        if(allowRootRedirect&&e.AbsolutePath=="/"&&e.Query.Length==0)return true;
        return e.GetComponents(UriComponents.PathAndQuery,UriFormat.SafeUnescaped)
            .Equals(a.GetComponents(UriComponents.PathAndQuery,UriFormat.SafeUnescaped),StringComparison.Ordinal);
    }
}
