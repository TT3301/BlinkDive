using System.IO.Compression;
using BlinkDive;
using Xunit;

namespace LiveReplay.Tests;

public sealed class SkydiveParityTests
{
    [Fact]
    public void UpdateChecker_UsesReleasesLatest_NeverTags()
    {
        Assert.EndsWith("/repos/byte271/BlinkDive/releases/latest", UpdateChecker.LatestReleaseApiUrl);
        Assert.DoesNotContain("/tags", UpdateChecker.LatestReleaseApiUrl, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void UpdateChecker_RejectsLegacyPreviewsDraftsAndPrereleases()
    {
        // Legacy v0.4.2 even if mistakenly marked stable
        string legacy042 = """
            {"tag_name":"v0.4.2","draft":false,"prerelease":false,"name":"v0.4.2 · First public preview","body":"old","html_url":"https://github.com/byte271/BlinkDive/releases/tag/v0.4.2","assets":[]}
            """;
        Assert.Null(UpdateChecker.ParseLatestReleaseJson(legacy042));

        // Legacy v0.4.1
        string legacy041 = """
            {"tag_name":"v0.4.1","draft":false,"prerelease":false,"name":"v0.4.1","assets":[]}
            """;
        Assert.Null(UpdateChecker.ParseLatestReleaseJson(legacy041));

        // Generic 0.4.x preview guard
        string preview045 = """
            {"tag_name":"v0.4.5","draft":false,"prerelease":false,"name":"Internal preview build","assets":[]}
            """;
        Assert.Null(UpdateChecker.ParseLatestReleaseJson(preview045));

        // Prerelease flag
        string pre = """
            {"tag_name":"v0.2.2","draft":false,"prerelease":true,"name":"v0.2.2","assets":[]}
            """;
        Assert.Null(UpdateChecker.ParseLatestReleaseJson(pre));

        // Draft flag
        string draft = """
            {"tag_name":"v0.2.2","draft":true,"prerelease":false,"name":"v0.2.2","assets":[]}
            """;
        Assert.Null(UpdateChecker.ParseLatestReleaseJson(draft));

        // Prerelease semver suffix
        string suffix = """
            {"tag_name":"v0.2.2-beta.1","draft":false,"prerelease":false,"name":"v0.2.2-beta.1","assets":[]}
            """;
        Assert.Null(UpdateChecker.ParseLatestReleaseJson(suffix));
    }

    [Fact]
    public void UpdateChecker_ParsesStableReleaseAndSelectsAssetsAndEvaluates()
    {
        string json = """
            {
              "tag_name": "v0.2.2",
              "draft": false,
              "prerelease": false,
              "name": "BlinkDive v0.2.2",
              "body": "Skydive UX polish",
              "html_url": "https://github.com/byte271/BlinkDive/releases/tag/v0.2.2",
              "published_at": "2026-12-22T12:00:00Z",
              "assets": [
                {"name": "BlinkDive-0.2.2-Windows-x64.zip", "browser_download_url": "https://github.com/byte271/BlinkDive/releases/download/v0.2.2/BlinkDive-0.2.2-Windows-x64.zip", "size": 91900000},
                {"name": "BlinkDive-0.2.2-macOS-arm64.zip", "browser_download_url": "https://github.com/byte271/BlinkDive/releases/download/v0.2.2/BlinkDive-0.2.2-macOS-arm64.zip", "size": 28700000},
                {"name": "SHA256SUMS", "browser_download_url": "https://github.com/byte271/BlinkDive/releases/download/v0.2.2/SHA256SUMS", "size": 363},
                {"name": "evil.zip", "browser_download_url": "https://evil.example/evil.zip", "size": 10}
              ]
            }
            """;
        var winRel = UpdateChecker.ParseLatestReleaseJson(json, forWindows: true);
        Assert.NotNull(winRel);
        Assert.Equal("v0.2.2", winRel!.TagName);
        Assert.Equal("BlinkDive-0.2.2-Windows-x64.zip", winRel.PlatformAsset?.Name);
        Assert.Equal("SHA256SUMS", winRel.ChecksumAsset?.Name);

        var macRel = UpdateChecker.ParseLatestReleaseJson(json, forWindows: false);
        Assert.Equal("BlinkDive-0.2.2-macOS-arm64.zip", macRel?.PlatformAsset?.Name);

        Assert.Equal(UpdateCheckStatus.UpdateAvailable, UpdateChecker.Evaluate(winRel, new SemVer(0, 2, 1)).Status);
        Assert.Equal(UpdateCheckStatus.UpToDate, UpdateChecker.Evaluate(winRel, new SemVer(0, 2, 2)).Status);
        Assert.Equal(UpdateCheckStatus.UpToDate, UpdateChecker.Evaluate(winRel, new SemVer(0, 3, 0)).Status);
        Assert.Equal(UpdateCheckStatus.Skipped, UpdateChecker.Evaluate(winRel, new SemVer(0, 2, 1), skippedTag: "v0.2.2").Status);
    }

    [Fact]
    public void UpdateChecker_ValidatesAllowedHttpsHosts()
    {
        Assert.True(UpdateChecker.IsAllowedDownloadUrl("https://api.github.com/repos/byte271/BlinkDive/releases/latest"));
        Assert.True(UpdateChecker.IsAllowedDownloadUrl("https://github.com/byte271/BlinkDive/releases/download/v0.2.1/a.zip"));
        Assert.True(UpdateChecker.IsAllowedDownloadUrl("https://objects.githubusercontent.com/abc"));
        Assert.True(UpdateChecker.IsAllowedDownloadUrl("https://release-assets.githubusercontent.com/abc"));
        Assert.False(UpdateChecker.IsAllowedDownloadUrl("http://github.com/byte271/BlinkDive/a.zip"));
        Assert.False(UpdateChecker.IsAllowedDownloadUrl("https://github.com.evil.test/a.zip"));
    }

    [Fact]
    public void UpdateChecker_ParsesAndVerifiesSha256AndBlocksZipSlip()
    {
        string sums = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  BlinkDive-0.2.2-Windows-x64.zip\n# comment\n";
        var parsed = UpdateChecker.ParseSha256Sums(sums);
        Assert.True(parsed.ContainsKey("BlinkDive-0.2.2-Windows-x64.zip"));
        Assert.Equal(64, parsed["BlinkDive-0.2.2-Windows-x64.zip"].Length);

        string tempDir = Path.Combine(Path.GetTempPath(), $"bd-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            string zipPath = Path.Combine(tempDir, "slip.zip");
            using (var fs = File.Create(zipPath))
            using (var zip = new ZipArchive(fs, ZipArchiveMode.Create))
            {
                var entry = zip.CreateEntry("../escape.txt");
                using var w = new StreamWriter(entry.Open());
                w.Write("bad");
            }
            Assert.Throws<InvalidDataException>(() => UpdateChecker.ExtractZipSafely(zipPath, Path.Combine(tempDir, "out")));

            string goodZip = Path.Combine(tempDir, "good.zip");
            using (var fs = File.Create(goodZip))
            using (var zip = new ZipArchive(fs, ZipArchiveMode.Create))
            {
                var entry = zip.CreateEntry("app/ok.txt");
                using var w = new StreamWriter(entry.Open());
                w.Write("ok");
            }
            UpdateChecker.ExtractZipSafely(goodZip, Path.Combine(tempDir, "good-out"));
            Assert.Equal("ok", File.ReadAllText(Path.Combine(tempDir, "good-out", "app", "ok.txt")));
            Assert.Equal(64, UpdateChecker.ComputeSha256Hex(goodZip).Length);
        }
        finally
        {
            if (Directory.Exists(tempDir)) Directory.Delete(tempDir, recursive: true);
        }
    }

    [Fact]
    public void ShortcutConfig_ParsesValidatesAndImportsJsonAndToml()
    {
        Assert.True(ShortcutConfig.TryParse("Ctrl + Shift + Space", "skydive", out var sky) && sky != null);
        Assert.Equal("Ctrl+Shift+Space", sky!.Serialize());
        Assert.Equal(ShortcutBinding.SkydiveDefault.Win32Modifiers, sky.Win32Modifiers);

        Assert.True(ShortcutConfig.TryParse("⌃⌥Space", "mac", out var mac) && mac != null);
        Assert.Equal("Ctrl+Alt+Space", mac!.Serialize());

        Assert.True(ShortcutConfig.TryParse("CommandOrControl+K", "electron", out var k) && k != null);
        Assert.Equal("Ctrl+K", k!.Serialize());

        // Disallowed / dangerous chords
        Assert.False(ShortcutConfig.TryParse("Space", "bad", out _));
        Assert.False(ShortcutConfig.TryParse("Ctrl+Escape", "bad", out _));
        Assert.False(ShortcutConfig.TryParse("Alt+F4", "bad", out _));
        Assert.False(ShortcutConfig.TryParse("Win+L", "bad", out _));
        Assert.False(ShortcutConfig.TryParse("Ctrl+Alt+Delete", "bad", out _));

        // JSON string and structured object
        var fromJson = ShortcutConfig.TryExtractFromJson("""{"settings":{"skydive":{"openSkydive":"Ctrl+Shift+K"}}}""");
        Assert.Equal("Ctrl+Shift+K", fromJson?.Serialize());

        var fromObj = ShortcutConfig.TryExtractFromJson("""{"companion":{"globalShortcut":{"modifiers":["ctrl","alt"],"key":"Space"}}}""");
        Assert.Equal("Ctrl+Alt+Space", fromObj?.Serialize());

        // TOML
        var fromToml = ShortcutConfig.TryExtractFromToml("[skydive]\ntoggle = \"Ctrl+Shift+Space\"\n");
        Assert.Equal("Ctrl+Shift+Space", fromToml?.Serialize());

        // Graceful fallback on missing files
        var missing = ShortcutConfig.TryImportFromChatGPT(1, [Path.Combine(Path.GetTempPath(), $"missing-{Guid.NewGuid():N}.json")]);
        Assert.False(missing.Found);
        Assert.Null(missing.Binding);
    }

    [Fact]
    public void CodexPrivacy_ContainsPurposeAndNeverUploadPromise_AndChecksExistenceOnly()
    {
        foreach (int lang in new[] { 1, 2, 3 })
        {
            Assert.Contains(".codex/auth.json", CodexPrivacy.CredentialSummary(lang));
            Assert.Contains("DPAPI", CodexPrivacy.CredentialSummary(lang));
            Assert.Contains("ChatGPT", CodexPrivacy.CredentialPurposes(lang));
            Assert.Contains("OpenAI", CodexPrivacy.CredentialPurposes(lang));
        }

        string tempHome = Path.Combine(Path.GetTempPath(), $"bd-home-{Guid.NewGuid():N}");
        try
        {
            Assert.False(CodexPrivacy.AuthFileExists(tempHome));
            Directory.CreateDirectory(Path.Combine(tempHome, ".codex"));
            File.WriteAllText(Path.Combine(tempHome, ".codex", "auth.json"), "not-even-json-because-never-read");
            Assert.True(CodexPrivacy.AuthFileExists(tempHome));
        }
        finally
        {
            if (Directory.Exists(tempHome)) Directory.Delete(tempHome, recursive: true);
        }
    }

    [Fact]
    public void AppUiLocale_ResolvesExplicitLanguages()
    {
        Assert.Equal("en", AppUiLocale.T(1, "en", "zhHant", "zhHans"));
        Assert.Equal("zhHant", AppUiLocale.T(2, "en", "zhHant", "zhHans"));
        Assert.Equal("zhHans", AppUiLocale.T(3, "en", "zhHant", "zhHans"));
    }

    [Fact]
    public void PauseKeyConfig_DefaultsToSpace_AndLocalizesHints()
    {
        Assert.Equal(PauseKeyOption.Space, PauseKeyConfig.Parse(0));
        Assert.Equal(PauseKeyOption.Space, PauseKeyConfig.Parse(99));
        Assert.Equal(PauseKeyOption.Pause, PauseKeyConfig.Parse(1));
        Assert.Equal(PauseKeyOption.F8, PauseKeyConfig.Parse(2));
        Assert.Equal(PauseKeyOption.F9, PauseKeyConfig.Parse(3));
        Assert.Equal(PauseKeyOption.F6, PauseKeyConfig.Parse(4));

        Assert.Equal(PauseKeyConfig.VkSpace, PauseKeyConfig.VirtualKey(PauseKeyOption.Space));
        Assert.Equal(PauseKeyConfig.VkPause, PauseKeyConfig.VirtualKey(PauseKeyOption.Pause));
        Assert.Equal("Space", PauseKeyConfig.Label(PauseKeyOption.Space));

        Assert.Contains("Space", PauseKeyConfig.ControllingHint(1, PauseKeyOption.Space));
        Assert.Contains("Esc", PauseKeyConfig.ControllingHint(1, PauseKeyOption.Space));
        Assert.Contains("暫停", PauseKeyConfig.ControllingHint(2, PauseKeyOption.Space));
        Assert.Contains("暂停", PauseKeyConfig.ControllingHint(3, PauseKeyOption.Space));
        Assert.Contains("F8", PauseKeyConfig.ControllingHint(3, PauseKeyOption.F8));
        Assert.Contains("Paused", PauseKeyConfig.PausedHint(1));
        Assert.Contains("3", PauseKeyConfig.ResumedStatus(3, 3));
    }

    [Fact]
    public void PauseActivityLog_TracksWindowSwitchDiffsTokensDedupCapAndClears()
    {
        var log = new PauseActivityLog();
        log.SeedInitialWindow("Chrome", "Inbox", ["Mail", "Search"]);

        // No change -> not logged
        Assert.False(log.RecordWindowAndScreen("Chrome", "Inbox", 1.2, ["Mail", "Search"]));
        Assert.Equal(0, log.Count);

        // Window switch -> logged
        Assert.True(log.RecordWindowAndScreen("Code", "Program.cs", 0.5, ["Editor", "Run"]));
        Assert.Equal(1, log.Count);

        // Duplicate note ignored
        Assert.True(log.RecordNote("Copied snippet"));
        Assert.False(log.RecordNote("Copied snippet"));
        Assert.Equal(2, log.Count);

        // Pixel diff >= 6% triggers update entry
        Assert.True(log.RecordWindowAndScreen("Code", "Program.cs", 14.3, ["Editor", "BuildOK"]));
        Assert.Equal(3, log.Count);

        // Two or more new visible tokens trigger update even with tiny pixel diff
        Assert.True(log.RecordWindowAndScreen("Code", "Program.cs", 0.1, ["Editor", "BuildOK", "Tests", "Passed"]));
        Assert.Equal(4, log.Count);

        // Rolling cap at 12
        for (int i = 0; i < 15; i++)
            Assert.True(log.RecordNote($"Step {i}"));
        Assert.Equal(12, log.Count);

        string prompt = log.ConsumeForPlannerPrompt(out int count);
        Assert.Equal(12, count);
        Assert.Equal(0, log.Count);
        Assert.Contains("Do NOT ask the user what they did", prompt);
        Assert.Contains("Step 14", prompt);
        Assert.DoesNotContain("Switched to Code", prompt);

        // Second consume is empty
        Assert.Equal("", log.ConsumeForPlannerPrompt(out int secondCount));
        Assert.Equal(0, secondCount);
    }
}
