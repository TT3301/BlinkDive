using System.IO;
using System.IO.Compression;
using Xunit;

namespace BlinkDive.Tests;

public class UpdaterTests
{
    [Theory]
    [InlineData("Public preview")]
    [InlineData("BlinkDive RC2")]
    [InlineData("測試版")]
    public void RejectsUnflaggedPreviewNames(string name)
    {
        Assert.Null(UpdateChecker.ParseLatestReleaseJson($$"""
            {"tag_name":"v1.0.0","draft":false,"prerelease":false,"name":"{{name}}","assets":[]}
            """));
    }

    [Fact]
    public void LatestReleaseRejectsDraftsPrereleasesAndLegacyPreviewTags()
    {
        Assert.Null(UpdateChecker.ParseLatestReleaseJson("""
            {"tag_name":"v0.2.2","draft":true,"prerelease":false,"name":"BlinkDive 0.2.2","assets":[]}
            """));
        Assert.Null(UpdateChecker.ParseLatestReleaseJson("""
            {"tag_name":"v0.2.2","draft":false,"prerelease":true,"name":"BlinkDive 0.2.2","assets":[]}
            """));
        Assert.Null(UpdateChecker.ParseLatestReleaseJson("""
            {"tag_name":"v0.2.2-beta.1","draft":false,"prerelease":false,"name":"beta","assets":[]}
            """));
        Assert.Null(UpdateChecker.ParseLatestReleaseJson("""
            {"tag_name":"v0.4.2","draft":false,"prerelease":false,"name":"BlinkDive 0.4.2 · First public preview","assets":[]}
            """));
        Assert.Null(UpdateChecker.ParseLatestReleaseJson("""
            {"tag_name":"0.4.1","draft":false,"prerelease":false,"name":"preview","assets":[]}
            """));

        var stable = UpdateChecker.ParseLatestReleaseJson("""
            {"tag_name":"v0.2.2","draft":false,"prerelease":false,"name":"BlinkDive 0.2.2","body":"Notes",
             "html_url":"https://github.com/byte271/BlinkDive/releases/tag/v0.2.2",
             "assets":[
               {"name":"SHA256SUMS","browser_download_url":"https://github.com/byte271/BlinkDive/releases/download/v0.2.2/SHA256SUMS","size":64},
               {"name":"BlinkDive-0.2.2-Windows-x64.zip","browser_download_url":"https://github.com/byte271/BlinkDive/releases/download/v0.2.2/BlinkDive-0.2.2-Windows-x64.zip","size":12345}
             ]}
            """);
        Assert.NotNull(stable);
        Assert.Equal("v0.2.2", stable!.TagName);
        Assert.Equal(new SemVer(0, 2, 2), stable.Version);
        Assert.Equal("BlinkDive-0.2.2-Windows-x64.zip", stable.PlatformAsset?.Name);
        Assert.Equal("SHA256SUMS", stable.ChecksumAsset?.Name);
    }

    [Fact]
    public void EvaluateOffersOnlyNewerStableVersionsAndHonoursSkip()
    {
        var release = new ReleaseInfo("v0.2.2", new SemVer(0, 2, 2), "BlinkDive 0.2.2", "",
            UpdateChecker.ReleasesPageUrl, null, null, null);
        Assert.Equal(UpdateCheckStatus.UpToDate, UpdateChecker.Evaluate(release, new SemVer(0, 2, 2)).Status);
        Assert.Equal(UpdateCheckStatus.UpToDate, UpdateChecker.Evaluate(release, new SemVer(0, 3, 0)).Status);
        Assert.Equal(UpdateCheckStatus.UpdateAvailable, UpdateChecker.Evaluate(release, new SemVer(0, 2, 1)).Status);
        Assert.Equal(UpdateCheckStatus.Skipped, UpdateChecker.Evaluate(release, new SemVer(0, 2, 1), "v0.2.2").Status);
        Assert.Equal(UpdateCheckStatus.UpdateAvailable, UpdateChecker.Evaluate(release, new SemVer(0, 2, 1), "v0.2.1").Status);
    }

    [Fact]
    public void Sha256SumsParsingUsesBasenamesAndIgnoresInvalidLines()
    {
        string hashA = new string('a', 64);
        string hashB = new string('b', 64);
        var sums = UpdateChecker.ParseSha256Sums(
            $"# comment\n{hashA}  ./dist/BlinkDive-0.2.2-Windows-x64.zip\n{hashB} *BlinkDive-0.2.2-macOS-arm64.zip\nnot-a-hash file.zip\n");
        Assert.Equal(hashA, sums["BlinkDive-0.2.2-Windows-x64.zip"]);
        Assert.Equal(hashB, sums["BlinkDive-0.2.2-macOS-arm64.zip"]);
        Assert.Equal(2, sums.Count);
        Assert.False(UpdateChecker.IsAllowedDownloadUrl("https://evil.example/BlinkDive.zip"));
        Assert.False(UpdateChecker.IsAllowedDownloadUrl("http://github.com/byte271/BlinkDive"));
        Assert.True(UpdateChecker.IsAllowedDownloadUrl("https://github.com/byte271/BlinkDive/releases/download/v0.2.2/a.zip"));
    }

    [Fact]
    public void ExtractZipSafelyBlocksTraversalAndRejectsAbsoluteEntries()
    {
        string root = Path.Combine(Path.GetTempPath(), $"blinkdive-zip-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        try
        {
            string traversalZip = Path.Combine(root, "traversal.zip");
            using (var archive = ZipFile.Open(traversalZip, ZipArchiveMode.Create))
            {
                var entry = archive.CreateEntry("../escape.txt");
                using var writer = new StreamWriter(entry.Open());
                writer.Write("nope");
            }
            string dest = Path.Combine(root, "dest");
            Assert.Throws<InvalidDataException>(() => UpdateChecker.ExtractZipSafely(traversalZip, dest));
            Assert.False(File.Exists(Path.Combine(root, "escape.txt")));

            string absoluteZip = Path.Combine(root, "absolute.zip");
            using (var archive = ZipFile.Open(absoluteZip, ZipArchiveMode.Create))
            {
                var entry = archive.CreateEntry("/absolute.txt");
                using var writer = new StreamWriter(entry.Open());
                writer.Write("nope");
            }
            Assert.Throws<InvalidDataException>(() => UpdateChecker.ExtractZipSafely(absoluteZip, Path.Combine(root, "dest2")));

            string safeZip = Path.Combine(root, "safe.zip");
            using (var archive = ZipFile.Open(safeZip, ZipArchiveMode.Create))
            {
                var entry = archive.CreateEntry("BlinkDive/app/BlinkDive.exe");
                using var writer = new StreamWriter(entry.Open());
                writer.Write("ok");
            }
            string safeDest = Path.Combine(root, "safe");
            UpdateChecker.ExtractZipSafely(safeZip, safeDest);
            Assert.Equal("ok", File.ReadAllText(Path.Combine(safeDest, "BlinkDive", "app", "BlinkDive.exe")));
        }
        finally
        {
            try { Directory.Delete(root, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void PauseActivityLogInjectsObservedChangesAndDropsSensitiveLabels()
    {
        var log = new PauseActivityLog();
        log.SeedInitialWindow("Safari", "Appearance test", ["Appearance", "Settings"]);
        Assert.False(log.RecordWindowAndScreen("Safari", "Appearance test", 0, ["Appearance", "Settings"]));

        int seedCount = log.Count;
        log.RecordWindowAndScreen("Finder", "Searching This Mac", 0, ["Documents", "Desktop"]);
        log.RecordWindowAndScreen("Finder", "Searching This Mac", 8, ["Documents", "Desktop", "Downloads"]);
        Assert.True(log.Count > seedCount);

        string summary = log.ConsumeForPlannerPrompt(out int count);
        Assert.True(count >= 1);
        Assert.Contains("[SYSTEM", summary);
        Assert.Contains("Switched to Finder", summary);
        Assert.Contains("Downloads", summary);
        Assert.Equal(0, log.Count);
        Assert.Equal("", log.ConsumeForPlannerPrompt(out int after));
        Assert.Equal(0, after);
    }
}
