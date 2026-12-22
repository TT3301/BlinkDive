using System.Net.NetworkInformation;

using System.Collections.Generic;
using System.Linq;

namespace BlinkDive;

internal static class InstaBoxTunnel
{
    internal static IReadOnlyList<int> ParseListeningPids(string netstat, int port)
    {
        var pids = new List<int>();
        if (string.IsNullOrWhiteSpace(netstat) || port is < 1 or > 65535) return pids;
        string needle = ":" + port;
        foreach (string raw in netstat.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            string line = raw.Trim();
            if (!line.Contains("LISTENING", StringComparison.OrdinalIgnoreCase)) continue;
            string[] parts = line.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length < 4) continue;
            string local = parts[1];
            if (!LocalPortMatches(local, needle)) continue;
            if (int.TryParse(parts[^1], out int pid) && pid > 0 && !pids.Contains(pid))
                pids.Add(pid);
        }
        return pids;
    }

    internal static bool LooksLikeBlinkDiveTunnel(string processName, string? commandLine, int port)
    {
        string name = (processName ?? "").Trim().ToLowerInvariant();
        if (name.EndsWith(".exe", StringComparison.Ordinal)) name = name[..^4];
        string cmd = commandLine ?? "";
        if (cmd.Contains("port-forward", StringComparison.OrdinalIgnoreCase)) return true;
        if (cmd.Contains("instabox", StringComparison.OrdinalIgnoreCase)) return true;
        string portText = port.ToString();
        if (name is "ssh" && (cmd.Contains(":" + portText, StringComparison.Ordinal) || cmd.Contains("-L", StringComparison.OrdinalIgnoreCase)))
            return true;
        return false;
    }

    internal static bool PortIsFree(int port)
    {
        try
        {
            return IPGlobalProperties.GetIPGlobalProperties()
                .GetActiveTcpListeners()
                .All(endpoint => endpoint.Port != port);
        }
        catch (NetworkInformationException)
        {
            return false;
        }
    }

    private static bool LocalPortMatches(string local, string needle)
    {
        int index = local.LastIndexOf(needle, StringComparison.Ordinal);
        if (index < 0) return false;
        int after = index + needle.Length;
        return after == local.Length || !char.IsDigit(local[after]);
    }
}
