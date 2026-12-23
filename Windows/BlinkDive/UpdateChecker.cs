using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace BlinkDive;

internal sealed record SemVer(int Major, int Minor, int Patch) : IComparable<SemVer>
{
    public int CompareTo(SemVer? other)
    {
        if (other is null) return 1;
        int c = Major.CompareTo(other.Major);
        if (c != 0) return c;
        c = Minor.CompareTo(other.Minor);
        return c != 0 ? c : Patch.CompareTo(other.Patch);
    }

    public override string ToString() => $"{Major}.{Minor}.{Patch}";

    /// <summary>
    /// Parses strict stable versions only (e.g. "0.2.2" or "v0.2.2").
    /// Rejects prerelease suffixes like -alpha, -beta, -rc, -preview.
    /// </summary>
    public static bool TryParseStable(string? raw, out SemVer? version)
    {
        version = null;
        if (string.IsNullOrWhiteSpace(raw)) return false;
        string trimmed = raw.Trim();
        if (trimmed.StartsWith('v') || trimmed.StartsWith('V'))
            trimmed = trimmed[1..];
        var match = Regex.Match(trimmed, @"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$");
        if (!match.Success) return false;
        if (!int.TryParse(match.Groups[1].Value, out int major) ||
            !int.TryParse(match.Groups[2].Value, out int minor) ||
            !int.TryParse(match.Groups[3].Value, out int patch))
            return false;
        version = new SemVer(major, minor, patch);
        return true;
    }
}

internal sealed record ReleaseAsset(string Name, string DownloadUrl, long SizeBytes);

internal sealed record ReleaseInfo(
    string TagName,
    SemVer Version,
    string Name,
    string Notes,
    string HtmlUrl,
    DateTimeOffset? PublishedAt,
    ReleaseAsset? PlatformAsset,
    ReleaseAsset? ChecksumAsset);

internal enum UpdateCheckStatus
{
    UpToDate,
    UpdateAvailable,
    Skipped,
    Error
}

internal sealed record UpdateCheckResult(UpdateCheckStatus Status, SemVer CurrentVersion, ReleaseInfo? Release, string? ErrorMessage = null);

/// <summary>
/// Checks GitHub Releases (strictly /releases/latest — NEVER /tags!) so legacy
/// internal preview tags/prereleases (such as v0.4.1 / v0.4.2) are never offered.
/// </summary>
internal static class UpdateChecker
{
    public const string Repository = "byte271/BlinkDive";
    public const string LatestReleaseApiUrl = $"https://api.github.com/repos/{Repository}/releases/latest";
    public const string ReleasesPageUrl = $"https://github.com/{Repository}/releases/latest";

    // Defensive blocklist against accidentally un-flagged legacy internal preview tags.
    private static readonly HashSet<string> LegacyPreviewTags = new(StringComparer.OrdinalIgnoreCase)
    {
        "v0.4.1",
        "0.4.1",
        "v0.4.2",
        "0.4.2"
    };

    private static readonly HashSet<string> AllowedHosts = new(StringComparer.OrdinalIgnoreCase)
    {
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com"
    };

    public static readonly HttpClient Http = CreateClient();

    private static HttpClient CreateClient()
    {
        var client = new HttpClient
        {
            Timeout = TimeSpan.FromSeconds(25)
        };
        client.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("BlinkDive-Updater", CurrentVersion().ToString()));
        client.DefaultRequestHeaders.Accept.Add(new MediaTypeWithQualityHeaderValue("application/vnd.github+json"));
        return client;
    }

    public static SemVer CurrentVersion()
    {
        var v = typeof(UpdateChecker).Assembly.GetName().Version;
        if (v != null && (v.Major > 0 || v.Minor > 0 || v.Build > 0))
            return new SemVer(Math.Max(0, v.Major), Math.Max(0, v.Minor), Math.Max(0, v.Build));
        return new SemVer(0, 2, 2);
    }

    public static bool IsAllowedDownloadUrl(string? rawUrl)
    {
        if (!Uri.TryCreate(rawUrl, UriKind.Absolute, out var uri)) return false;
        if (!uri.Scheme.Equals("https", StringComparison.OrdinalIgnoreCase)) return false;
        return AllowedHosts.Contains(uri.Host);
    }

    public static bool IsLegacyBlockedTag(string? tag) =>
        !string.IsNullOrWhiteSpace(tag) && LegacyPreviewTags.Contains(tag.Trim());

    /// <summary>
    /// Parses a single GitHub /releases/latest JSON payload and validates that it is
    /// a stable, non-draft, non-prerelease release (never a raw tag or internal preview).
    /// </summary>
    public static ReleaseInfo? ParseLatestReleaseJson(string json, bool forWindows = true)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        using var doc = JsonDocument.Parse(json);
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object) return null;

        bool draft = root.TryGetProperty("draft", out var d) && d.ValueKind == JsonValueKind.True;
        bool prerelease = root.TryGetProperty("prerelease", out var p) && p.ValueKind == JsonValueKind.True;
        if (draft || prerelease) return null;

        string tag = root.TryGetProperty("tag_name", out var t) && t.ValueKind == JsonValueKind.String
            ? t.GetString()!.Trim() : "";
        if (tag.Length == 0 || IsLegacyBlockedTag(tag)) return null;
        if (!SemVer.TryParseStable(tag, out var semver) || semver == null) return null;

        string name = root.TryGetProperty("name", out var n) && n.ValueKind == JsonValueKind.String
            ? n.GetString()!.Trim() : tag;
        // Guard against an un-flagged internal preview release.
        if (System.Text.RegularExpressions.Regex.IsMatch(name, @"(?i)(preview|pre[- ]?release|alpha|beta|nightly|release candidate|\brc\d*\b|預覽|预览|預發|预发|測試版|测试版)"))
            return null;

        string notes = root.TryGetProperty("body", out var b) && b.ValueKind == JsonValueKind.String
            ? b.GetString()!.Trim() : "";
        string htmlUrl = root.TryGetProperty("html_url", out var h) && h.ValueKind == JsonValueKind.String
            ? h.GetString()!.Trim() : ReleasesPageUrl;
        if (!IsAllowedDownloadUrl(htmlUrl)) htmlUrl = ReleasesPageUrl;

        DateTimeOffset? publishedAt = null;
        if (root.TryGetProperty("published_at", out var pub) && pub.ValueKind == JsonValueKind.String &&
            DateTimeOffset.TryParse(pub.GetString(), out var parsedDate))
        {
            publishedAt = parsedDate;
        }

        ReleaseAsset? platformAsset = null;
        ReleaseAsset? checksumAsset = null;
        if (root.TryGetProperty("assets", out var assets) && assets.ValueKind == JsonValueKind.Array)
        {
            foreach (var asset in assets.EnumerateArray())
            {
                if (asset.ValueKind != JsonValueKind.Object) continue;
                string assetName = asset.TryGetProperty("name", out var an) && an.ValueKind == JsonValueKind.String
                    ? an.GetString()!.Trim() : "";
                string url = asset.TryGetProperty("browser_download_url", out var au) && au.ValueKind == JsonValueKind.String
                    ? au.GetString()!.Trim() : "";
                long size = asset.TryGetProperty("size", out var sz) && sz.TryGetInt64(out long s) ? s : 0;
                if (assetName.Length == 0 || !IsAllowedDownloadUrl(url)) continue;

                if (assetName.Equals("SHA256SUMS", StringComparison.OrdinalIgnoreCase))
                {
                    checksumAsset = new ReleaseAsset(assetName, url, size);
                    continue;
                }

                if (forWindows &&
                    assetName.Contains("Windows", StringComparison.OrdinalIgnoreCase) &&
                    assetName.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
                {
                    if (platformAsset == null || assetName.Contains("x64", StringComparison.OrdinalIgnoreCase))
                        platformAsset = new ReleaseAsset(assetName, url, size);
                }
                else if (!forWindows &&
                         assetName.Contains("macOS", StringComparison.OrdinalIgnoreCase) &&
                         assetName.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
                {
                    if (platformAsset == null || assetName.Contains("arm64", StringComparison.OrdinalIgnoreCase))
                        platformAsset = new ReleaseAsset(assetName, url, size);
                }
            }
        }

        return new ReleaseInfo(tag, semver, name, notes, htmlUrl, publishedAt, platformAsset, checksumAsset);
    }

    public static UpdateCheckResult Evaluate(ReleaseInfo? latest, SemVer current, string? skippedTag = null)
    {
        if (latest == null)
            return new UpdateCheckResult(UpdateCheckStatus.UpToDate, current, null);
        if (latest.Version.CompareTo(current) <= 0)
            return new UpdateCheckResult(UpdateCheckStatus.UpToDate, current, latest);
        if (!string.IsNullOrWhiteSpace(skippedTag) &&
            string.Equals(skippedTag.Trim(), latest.TagName.Trim(), StringComparison.OrdinalIgnoreCase))
        {
            return new UpdateCheckResult(UpdateCheckStatus.Skipped, current, latest);
        }
        return new UpdateCheckResult(UpdateCheckStatus.UpdateAvailable, current, latest);
    }

    public static async Task<UpdateCheckResult> CheckLatestAsync(
        SemVer? current = null,
        string? skippedTag = null,
        bool forWindows = true,
        CancellationToken token = default)
    {
        var cur = current ?? CurrentVersion();
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, LatestReleaseApiUrl);
            using var resp = await Http.SendAsync(req, token).ConfigureAwait(false);
            if (!resp.IsSuccessStatusCode)
            {
                return new UpdateCheckResult(
                    UpdateCheckStatus.Error,
                    cur,
                    null,
                    $"GitHub returned HTTP {(int)resp.StatusCode}.");
            }
            string json = await resp.Content.ReadAsStringAsync(token).ConfigureAwait(false);
            var release = ParseLatestReleaseJson(json, forWindows);
            return Evaluate(release, cur, skippedTag);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception err)
        {
            return new UpdateCheckResult(UpdateCheckStatus.Error, cur, null, err.Message);
        }
    }

    public static Dictionary<string, string> ParseSha256Sums(string content)
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (string.IsNullOrWhiteSpace(content)) return map;
        foreach (string rawLine in content.Split('\n'))
        {
            string line = rawLine.Trim();
            if (line.Length == 0 || line.StartsWith('#')) continue;
            var match = Regex.Match(line, @"^([0-9a-fA-F]{64})\s+[*]?(.+)$");
            if (!match.Success) continue;
            string hash = match.Groups[1].Value.ToLowerInvariant();
            string file = Path.GetFileName(match.Groups[2].Value.Trim());
            if (file.Length > 0) map[file] = hash;
        }
        return map;
    }

    public static string ComputeSha256Hex(string filePath)
    {
        using var fs = File.OpenRead(filePath);
        byte[] hash = SHA256.HashData(fs);
        return Convert.ToHexString(hash).ToLowerInvariant();
    }

    public static void ExtractZipSafely(string zipPath, string destinationDir)
    {
        string fullDest = Path.GetFullPath(destinationDir);
        if (!fullDest.EndsWith(Path.DirectorySeparatorChar))
            fullDest += Path.DirectorySeparatorChar;
        Directory.CreateDirectory(fullDest);

        using var archive = ZipFile.OpenRead(zipPath);
        foreach (var entry in archive.Entries)
        {
            if (string.IsNullOrEmpty(entry.FullName) || Path.IsPathRooted(entry.FullName) ||
                entry.FullName.Contains('\0'))
                throw new InvalidDataException($"Blocked unsafe zip entry: {entry.FullName}");
            string targetPath = Path.GetFullPath(Path.Combine(fullDest, entry.FullName));
            if (!targetPath.StartsWith(fullDest, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException($"Blocked unsafe zip entry: {entry.FullName}");

            if (string.IsNullOrEmpty(entry.Name))
            {
                Directory.CreateDirectory(targetPath);
                continue;
            }
            Directory.CreateDirectory(Path.GetDirectoryName(targetPath)!);
            entry.ExtractToFile(targetPath, overwrite: true);
        }
    }

    public static async Task DownloadFileAsync(
        string url,
        string destinationPath,
        IProgress<(long BytesRead, long TotalBytes)>? progress,
        CancellationToken token)
    {
        if (!IsAllowedDownloadUrl(url))
            throw new InvalidOperationException("Blocked download URL from unexpected host.");

        Directory.CreateDirectory(Path.GetDirectoryName(destinationPath)!);
        using var resp = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token).ConfigureAwait(false);
        resp.EnsureSuccessStatusCode();

        // Guard against unexpected redirect target hosts
        var finalUri = resp.RequestMessage?.RequestUri;
        if (finalUri != null && !IsAllowedDownloadUrl(finalUri.AbsoluteUri))
            throw new InvalidOperationException("Blocked redirected download URL from unexpected host.");

        long total = resp.Content.Headers.ContentLength ?? -1;
        await using var input = await resp.Content.ReadAsStreamAsync(token).ConfigureAwait(false);
        await using var output = new FileStream(destinationPath, FileMode.Create, FileAccess.Write, FileShare.None, 81920, true);
        byte[] buffer = new byte[81920];
        long readTotal = 0;
        int read;
        while ((read = await input.ReadAsync(buffer, token).ConfigureAwait(false)) > 0)
        {
            await output.WriteAsync(buffer.AsMemory(0, read), token).ConfigureAwait(false);
            readTotal += read;
            progress?.Report((readTotal, total));
        }
    }

    public static string FormatBytes(long bytes)
    {
        if (bytes <= 0) return "—";
        if (bytes < 1024) return $"{bytes} B";
        if (bytes < 1024 * 1024) return $"{bytes / 1024.0:0.#} KB";
        return $"{bytes / (1024.0 * 1024.0):0.#} MB";
    }
}
