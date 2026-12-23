using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal sealed record RunningBlinkDiveInstance(
    int Pid,
    string ExecutablePath,
    Version Version,
    DateTime LastWriteUtc);

internal sealed record CodexMcpInspection(
    bool Found,
    string? ConfiguredPath,
    Version? ConfiguredVersion,
    bool IsStaleOrDifferent);

/// <summary>
/// Helps ensure the user launches the latest BlinkDive version instead of silently
/// surfacing an older tray-resident build or stale Codex MCP registration.
/// </summary>
internal static class InstanceLauncher
{
    internal const string QuitEventName = @"Local\BlinkDive.Windows.Quit";

    internal static bool ShouldReplaceExisting(
        Version currentVersion,
        DateTime currentWriteUtc,
        string currentPath,
        Version existingVersion,
        DateTime existingWriteUtc,
        string existingPath)
    {
        int cmp = NormalizeVersion(currentVersion).CompareTo(NormalizeVersion(existingVersion));
        if (cmp > 0) return true;
        if (cmp < 0) return false;
        if (string.Equals(Path.GetFullPath(currentPath), Path.GetFullPath(existingPath), StringComparison.OrdinalIgnoreCase))
            return false;
        // Same version number, different path: prefer a strictly newer build timestamp (>2s tolerance).
        return currentWriteUtc > existingWriteUtc.AddSeconds(2);
    }

    internal static Version NormalizeVersion(Version? v) =>
        v == null ? new Version(0, 0, 0) : new Version(Math.Max(0, v.Major), Math.Max(0, v.Minor), Math.Max(0, v.Build));

    internal static Version ReadAssemblyVersion() =>
        NormalizeVersion(typeof(InstanceLauncher).Assembly.GetName().Version);

    internal static Version? TryReadExeVersion(string exePath)
    {
        try
        {
            if (!File.Exists(exePath)) return null;
            var info = FileVersionInfo.GetVersionInfo(exePath);
            if (!string.IsNullOrWhiteSpace(info.FileVersion) && Version.TryParse(info.FileVersion.Split(' ')[0], out var fv))
                return NormalizeVersion(fv);
            return new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart);
        }
        catch (Exception)
        {
            return null;
        }
    }

    internal static List<RunningBlinkDiveInstance> FindOtherDesktopInstances(int selfPid)
    {
        var results = new List<RunningBlinkDiveInstance>();
        try
        {
            foreach (var proc in Process.GetProcessesByName("BlinkDive"))
            {
                try
                {
                    if (proc.Id == selfPid || proc.HasExited) continue;
                    string? path = null;
                    try { path = proc.MainModule?.FileName; } catch (Exception) { }
                    if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) continue;
                    // Exclude MCP stdio helpers (they have no main window handle and are owned by Codex/Claude).
                    string cmdLine = TryReadCommandLine(proc.Id);
                    if (cmdLine.Contains("--mcp", StringComparison.OrdinalIgnoreCase) ||
                        cmdLine.Contains("--cursor-watchdog", StringComparison.OrdinalIgnoreCase) ||
                        cmdLine.Contains("--smoke-test", StringComparison.OrdinalIgnoreCase))
                        continue;
                    var version = TryReadExeVersion(path) ?? new Version(0, 0, 0);
                    var writeUtc = File.GetLastWriteTimeUtc(path);
                    results.Add(new RunningBlinkDiveInstance(proc.Id, path, version, writeUtc));
                }
                catch (Exception) { }
                finally { proc.Dispose(); }
            }
        }
        catch (Exception) { }
        return results;
    }

    internal static CodexMcpInspection InspectCodexMcpPath(string configTomlPath, string currentExePath)
    {
        try
        {
            if (!File.Exists(configTomlPath))
                return new CodexMcpInspection(false, null, null, false);
            string text = File.ReadAllText(configTomlPath);
            return InspectCodexMcpContent(text, currentExePath);
        }
        catch (Exception)
        {
            return new CodexMcpInspection(false, null, null, false);
        }
    }

    internal static CodexMcpInspection InspectCodexMcpContent(string tomlContent, string currentExePath)
    {
        var match = Regex.Match(
            tomlContent ?? "",
            @"(?ms)^\[mcp_servers\.blinkdive\]\s*.*?\bcommand\s*=\s*(?:'([^']+)'|""([^""]+)"")");
        if (!match.Success)
            return new CodexMcpInspection(false, null, null, false);
        string configured = (match.Groups[1].Success ? match.Groups[1].Value : match.Groups[2].Value)
            .Replace(@"\\", @"\")
            .Trim();
        if (string.IsNullOrWhiteSpace(configured))
            return new CodexMcpInspection(false, null, null, false);
        bool samePath = false;
        try
        {
            samePath = string.Equals(
                Path.GetFullPath(configured),
                Path.GetFullPath(currentExePath),
                StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception) { }
        Version? cfgVer = TryReadExeVersion(configured);
        return new CodexMcpInspection(true, configured, cfgVer, !samePath);
    }

    private static string TryReadCommandLine(int pid)
    {
        try
        {
            using var start = Process.Start(new ProcessStartInfo("powershell.exe")
            {
                UseShellExecute = false,
                RedirectStandardOutput = true,
                CreateNoWindow = true,
                ArgumentList =
                {
                    "-NoProfile", "-Command",
                    $"(Get-CimInstance Win32_Process -Filter 'ProcessId = {pid}').CommandLine"
                }
            });
            if (start == null) return "";
            var readTask = start.StandardOutput.ReadToEndAsync();
            if (!readTask.Wait(1500))
            {
                try { if (!start.HasExited) start.Kill(entireProcessTree: true); } catch (Exception) { }
                return "";
            }
            start.WaitForExit(500);
            return readTask.Result ?? "";
        }
        catch (Exception)
        {
            return "";
        }
    }
}
