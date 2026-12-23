using System;
using System.Globalization;

namespace BlinkDive;

/// <summary>
/// Pure UI locale resolver (no WPF dependencies) shared between the app and net10.0 unit tests.
/// 0 = Auto (System), 1 = English, 2 = 繁體中文, 3 = 简体中文.
/// </summary>
internal static class AppUiLocale
{
    public static int Resolve(int index)
    {
        if (index is >= 1 and <= 3) return index;
        var name = CultureInfo.CurrentUICulture.Name.ToLowerInvariant();
        if (name.StartsWith("zh", StringComparison.Ordinal))
        {
            if (name.Contains("hant", StringComparison.Ordinal) ||
                name.Contains("tw", StringComparison.Ordinal) ||
                name.Contains("hk", StringComparison.Ordinal) ||
                name.Contains("mo", StringComparison.Ordinal))
                return 2;
            return 3;
        }
        return 1;
    }

    public static string T(int index, string en, string zhHant, string zhHans) => Resolve(index) switch
    {
        2 => zhHant,
        3 => zhHans,
        _ => en
    };
}
