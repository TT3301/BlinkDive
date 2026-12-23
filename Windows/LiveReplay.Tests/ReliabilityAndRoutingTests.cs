using BlinkDive;
using Xunit;

namespace LiveReplay.Tests;

public sealed class ReliabilityAndRoutingTests
{
    [Fact]
    public async Task AsrCoordinator_CoalescesOverflowAndNeverRunsParallelTranscriptions()
    {
        int active = 0;
        int maxActive = 0;
        var firstGate = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        var startedFirst = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var completed = new List<string>();
        var allDone = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var coord = new AsrCoordinator(
            transcribe: async (pcm, token, phase) =>
            {
                int cur = Interlocked.Increment(ref active);
                maxActive = Math.Max(maxActive, cur);
                try
                {
                    phase(AsrPhase.Transcribing, "GPU ASR", null);
                    if (pcm[0] == 1)
                    {
                        startedFirst.TrySetResult();
                        return await firstGate.Task.WaitAsync(token);
                    }
                    return $"seg-{pcm[0]}";
                }
                finally
                {
                    Interlocked.Decrement(ref active);
                }
            },
            onCompleted: text =>
            {
                lock (completed)
                {
                    completed.Add(text);
                    if (completed.Count == 2) allDone.TrySetResult();
                }
            });

        coord.Submit([1]);
        await startedFirst.Task.WaitAsync(TimeSpan.FromSeconds(2));

        // Submit 3 more segments while segment 1 is stuck: only the latest (segment 4) is kept.
        coord.Submit([2]);
        coord.Submit([3]);
        coord.Submit([4]);

        Assert.True(coord.IsBusy);
        Assert.Equal(1, coord.PendingCount);
        Assert.Equal(2, coord.DroppedCount);

        firstGate.SetResult("seg-1");
        await allDone.Task.WaitAsync(TimeSpan.FromSeconds(2));

        Assert.Equal(1, maxActive);
        Assert.Equal(["seg-1", "seg-4"], completed);
        Assert.False(coord.IsBusy);
        Assert.Equal(0, coord.PendingCount);
    }

    [Fact]
    public async Task AsrCoordinator_CancelAllAbortsInFlightAndSuppressesLateResult()
    {
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var cancelledCallback = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var phases = new List<AsrPhase>();
        string? lateCompleted = null;

        var coord = new AsrCoordinator(
            transcribe: async (_, token, phase) =>
            {
                phase(AsrPhase.Transcribing, "Whisper small", null);
                started.TrySetResult();
                await Task.Delay(TimeSpan.FromSeconds(10), token);
                return "should-not-emit";
            },
            onCompleted: text => lateCompleted = text,
            onStatus: snap => { lock (phases) phases.Add(snap.Phase); },
            onCancelled: () => cancelledCallback.TrySetResult());

        coord.Submit([1]);
        await started.Task.WaitAsync(TimeSpan.FromSeconds(2));
        Assert.True(coord.CancelAll());
        await cancelledCallback.Task.WaitAsync(TimeSpan.FromSeconds(2));

        Assert.Null(lateCompleted);
        Assert.False(coord.IsBusy);
        Assert.Contains(AsrPhase.Cancelling, phases);
    }

    [Fact]
    public async Task AsrCoordinator_SubmitDuringCancelUnwindNeverStrandsWorker()
    {
        var firstStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var releaseFirst = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var secondDone = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);

        var coord = new AsrCoordinator(
            transcribe: async (pcm, token, _) =>
            {
                if (pcm[0] == 1)
                {
                    firstStarted.TrySetResult();
                    await releaseFirst.Task;
                    token.ThrowIfCancellationRequested();
                    return "seg-1";
                }
                return $"seg-{pcm[0]}";
            },
            onCompleted: text => secondDone.TrySetResult(text));

        coord.Submit([1]);
        await firstStarted.Task.WaitAsync(TimeSpan.FromSeconds(2));

        // Cancel segment 1 while it has NOT unwound yet, then immediately submit segment 2.
        Assert.True(coord.CancelAll());
        coord.Submit([2]);
        releaseFirst.SetResult();

        string result = await secondDone.Task.WaitAsync(TimeSpan.FromSeconds(2));
        Assert.Equal("seg-2", result);
        await Task.Delay(50);
        Assert.False(coord.IsBusy);
        Assert.Equal(0, coord.PendingCount);
    }

    [Fact]
    public void AsrCoordinator_CircuitBreakerOpensAfterTwoFailuresAndResets()
    {
        long clock = 1000;
        var coord = new AsrCoordinator(
            (_, _, _) => Task.FromResult(""),
            remoteCooldown: TimeSpan.FromSeconds(30),
            nowTicks: () => clock);

        Assert.False(coord.ShouldSkipRemoteAsr());
        coord.RecordRemoteFailure();
        Assert.False(coord.ShouldSkipRemoteAsr());
        coord.RecordRemoteFailure();
        Assert.True(coord.ShouldSkipRemoteAsr());

        clock += 29_000;
        Assert.True(coord.ShouldSkipRemoteAsr());
        clock += 2_000;
        Assert.False(coord.ShouldSkipRemoteAsr());

        coord.RecordRemoteFailure();
        coord.RecordRemoteFailure();
        Assert.True(coord.ShouldSkipRemoteAsr());
        coord.ResetRemoteCircuit();
        Assert.False(coord.ShouldSkipRemoteAsr());
    }

    [Fact]
    public void TargetClassifier_DistinguishesWebsitesAppsAndControls()
    {
        bool IsApp(string name) => name.ToLowerInvariant() is "chrome" or "google chrome" or "notepad" or "spotify";

        Assert.Equal(TargetEntityKind.Website, TargetClassifier.Classify("YouTube", IsApp));
        Assert.Equal(TargetEntityKind.Website, TargetClassifier.Classify("youtube.com", IsApp));
        Assert.Equal(TargetEntityKind.Website, TargetClassifier.Classify("github", IsApp));
        Assert.Equal(TargetEntityKind.Application, TargetClassifier.Classify("Chrome", IsApp));
        Assert.Equal(TargetEntityKind.Application, TargetClassifier.Classify("Notepad", IsApp));
        Assert.Equal(TargetEntityKind.Control, TargetClassifier.Classify("Cyinh", IsApp));
        Assert.Equal(TargetEntityKind.Control, TargetClassifier.Classify("Calendar", IsApp));

        // Website wins over a matching browser tab title predicate
        Assert.Equal(TargetEntityKind.Website, TargetClassifier.Classify("YouTube", _ => true));
        Assert.Equal(TargetEntityKind.Website, TargetClassifier.Classify("https://example.com/a", _ => true));

        // ChineseCommand routes websites to Open, apps to Launch, controls to Click
        Assert.Equal(new Command(Operation.Open, "https://www.youtube.com/"), Command.Parse("打開 Youtube"));
        Assert.Equal(new Command(Operation.Open, "https://www.youtube.com/"), Command.Parse("幫我打開 Youtube"));
        Assert.Equal(new Command(Operation.Open, "https://www.youtube.com/"), Command.Parse("Open YouTube"));
        Assert.Equal(new Command(Operation.Launch, "Chrome"), Command.Parse("打開 Chrome"));
        Assert.Equal(new Command(Operation.Launch, "Chrome"), Command.Parse("帮我打开Chrome浏览器。"));
        Assert.Equal(new Command(Operation.Launch, "Chrome"), Command.Parse("幫我打開Chrome瀏覽器。"));
        Assert.Equal(new Command(Operation.Launch, "谷歌浏览器"), Command.Parse("帮我打开谷歌浏览器。"));
        Assert.Equal(new Command(Operation.Launch, "Edge"), Command.Parse("打開 Edge 瀏覽器"));
        Assert.Equal(new Command(Operation.Launch, "火狐"), Command.Parse("打开火狐浏览器"));
        Assert.Equal(new Command(Operation.Launch, "Chrome"), Command.Parse("Open Chrome browser"));
        Assert.Equal(new Command(Operation.Launch, "浏览器"), Command.Parse("帮我打开浏览器"));
        Assert.Equal(new Command(Operation.Launch, "记事本"), Command.Parse("打开记事本应用"));
        Assert.Equal(new Command(Operation.Click, "Cyinh"), Command.Parse("選 Cyinh"));
        Assert.Equal(new Command(Operation.Click, "xxx"), Command.Parse("選xxx"));
        Assert.Equal(new Command(Operation.Click, "Calendar"), Command.Parse("Open Calendar"));

        // "谷歌浏览器" stays an Application (Chrome), never stripped down to bare "谷歌" (google.com Website)
        bool IsChromeAlias(string name) => name.ToLowerInvariant() is "chrome" or "谷歌浏览器" or "谷歌瀏覽器" or "edge" or "browser" or "火狐";
        Assert.Equal(TargetEntityKind.Application, TargetClassifier.Classify("Chrome浏览器", IsChromeAlias));
        Assert.Equal(TargetEntityKind.Application, TargetClassifier.Classify("谷歌浏览器", IsChromeAlias));
        Assert.Equal(TargetEntityKind.Website, TargetClassifier.Classify("谷歌", IsChromeAlias));
        Assert.Equal("谷歌浏览器", TargetClassifier.CleanAppTarget("谷歌浏览器"));
        Assert.Equal("谷歌浏览器", TargetClassifier.CleanAppTarget("谷歌浏览器应用"));
        Assert.Equal("Chrome", TargetClassifier.CleanAppTarget("Chrome浏览器"));
        Assert.Equal("browser", TargetClassifier.CleanAppTarget("浏览器"));
    }

    [Fact]
    public void TargetClassifier_DecomposesUserProfileYouTubeSearchAndOpenRepro()
    {
        bool IsApp(string name) => name.ToLowerInvariant() is "chrome" or "google chrome" or "edge";

        var steps = TargetClassifier.TryDecompose(
            "選xxx 然後幫我打開Youtube 搜索Openai Skydive發佈視頻打開",
            IsApp);

        Assert.NotNull(steps);
        Assert.Equal(4, steps!.Count);
        Assert.Equal(CompoundStepKind.ClickControl, steps[0].Kind);
        Assert.Equal("xxx", steps[0].Value);
        Assert.Equal(CompoundStepKind.OpenWebsite, steps[1].Kind);
        Assert.Equal("youtube", steps[1].SiteKey);
        Assert.Equal(CompoundStepKind.SearchSite, steps[2].Kind);
        Assert.Equal("youtube", steps[2].SiteKey);
        Assert.Equal("Openai Skydive發佈視頻", steps[2].Query);
        Assert.Equal(CompoundStepKind.OpenSearchResult, steps[3].Kind);
        Assert.Equal("Openai Skydive發佈視頻", steps[3].Query);

        string? searchUrl = TargetClassifier.BuildSearchUrl(steps[2].SiteKey, null, steps[2].Query!);
        Assert.NotNull(searchUrl);
        Assert.StartsWith("https://www.youtube.com/results?search_query=", searchUrl);

        // Verified single-window click chains stay untouched for Review.cs
        Assert.Null(TargetClassifier.TryDecompose("Open Settings then choose Dark then verify Dark mode enabled", IsApp));

        // Search result scoring favors relevant video links over YouTube nav chrome
        Assert.Equal(0, TargetClassifier.ScoreSearchResultTitle("Home", "OpenAI Skydive", "Hyperlink"));
        Assert.Equal(0, TargetClassifier.ScoreSearchResultTitle("OpenAI Skydive", "OpenAI Skydive", "Edit"));
        int goodScore = TargetClassifier.ScoreSearchResultTitle("Introducing OpenAI Skydive launch video", "Openai Skydive發佈視頻", "Hyperlink");
        int weakScore = TargetClassifier.ScoreSearchResultTitle("Random cooking clip", "Openai Skydive發佈視頻", "Hyperlink");
        Assert.True(goodScore > 30);
        Assert.Equal(0, weakScore);
    }

    [Fact]
    public void InstanceLauncher_DetectsOlderVersionAndStaleCodexMcpPath()
    {
        var t1 = new DateTime(2026, 12, 20, 12, 0, 0, DateTimeKind.Utc);
        var t2 = new DateTime(2026, 12, 22, 12, 0, 0, DateTimeKind.Utc);

        Assert.True(InstanceLauncher.ShouldReplaceExisting(
            new Version(0, 2, 2), t2, @"C:\new\BlinkDive.exe",
            new Version(0, 2, 1), t1, @"C:\old\BlinkDive.exe"));
        Assert.False(InstanceLauncher.ShouldReplaceExisting(
            new Version(0, 2, 1), t1, @"C:\old\BlinkDive.exe",
            new Version(0, 2, 2), t2, @"C:\new\BlinkDive.exe"));
        Assert.False(InstanceLauncher.ShouldReplaceExisting(
            new Version(0, 2, 2), t2, @"C:\same\BlinkDive.exe",
            new Version(0, 2, 2), t2, @"C:\same\BlinkDive.exe"));
        Assert.True(InstanceLauncher.ShouldReplaceExisting(
            new Version(0, 2, 2), t2, @"C:\new\BlinkDive.exe",
            new Version(0, 2, 2), t1, @"C:\old\BlinkDive.exe"));

        const string toml = """
            [mcp_servers.blinkdive]
            command = 'C:\Users\Test\dist\windows-0.1.0-v8\release\BlinkDive\BlinkDive.exe'
            args = ["--mcp"]
            """;
        var stale = InstanceLauncher.InspectCodexMcpContent(toml, @"C:\Users\Test\latest\BlinkDive.exe");
        Assert.True(stale.Found);
        Assert.True(stale.IsStaleOrDifferent);
        Assert.Contains("0.1.0-v8", stale.ConfiguredPath);

        var fresh = InstanceLauncher.InspectCodexMcpContent(
            toml, @"C:\Users\Test\dist\windows-0.1.0-v8\release\BlinkDive\BlinkDive.exe");
        Assert.True(fresh.Found);
        Assert.False(fresh.IsStaleOrDifferent);
    }

    [Fact]
    public void SessionContext_ReplaysRealVoiceLogWithFuzzyAsrAndNoMissingAppErrors()
    {
        var now = new DateTimeOffset(2026, 12, 23, 4, 0, 0, TimeSpan.Zero);
        var ctx = new SessionContext(() => now);
        bool IsApp(string name) => name.ToLowerInvariant() is "chrome" or "google chrome" or "edge" or "notepad";
        string? FuzzyApp(string name) => name.Equals("Crumb", StringComparison.OrdinalIgnoreCase) ? "Chrome" : null;

        // Turn 1: "Hello, open Chrome." (greeting prefix must not block Chrome launch)
        var t1 = ctx.ResolveContextualAction("Hello, open Chrome.", null, null, IsApp, FuzzyApp);
        Assert.NotNull(t1);
        Assert.Equal(ContextualActionKind.LaunchApp, t1!.Kind);
        Assert.Equal("Chrome", t1.Value);
        ctx.RecordLaunchApp("chrome");

        // Turn 2: "And open YouTube." (already in Chrome -> website, never app)
        var t2 = ctx.ResolveContextualAction("And open YouTube.", "chrome", "New Tab - Google Chrome", IsApp, FuzzyApp);
        Assert.NotNull(t2);
        Assert.Equal(ContextualActionKind.OpenWebsite, t2!.Kind);
        Assert.Equal("youtube", t2.Site!.Key);
        ctx.RecordOpenSite("youtube", "chrome");

        // Fuzzy ASR website recovery: "Open YuTube" / "Open U Tube"
        var fuzzySite1 = ctx.ResolveContextualAction("Open YuTube.", "chrome", "New Tab - Google Chrome", IsApp, FuzzyApp);
        Assert.Equal(ContextualActionKind.OpenWebsite, fuzzySite1?.Kind);
        Assert.Equal("youtube", fuzzySite1?.Site?.Key);
        var fuzzySite2 = ctx.ResolveContextualAction("Open U Tube", "chrome", "New Tab - Google Chrome", IsApp, FuzzyApp);
        Assert.Equal(ContextualActionKind.OpenWebsite, fuzzySite2?.Kind);
        Assert.Equal("youtube", fuzzySite2?.Site?.Key);
        // Fuzzy ASR app recovery: "Open Crumb"
        var fuzzyApp = ctx.ResolveContextualAction("Open Crumb", null, null, IsApp, FuzzyApp);
        Assert.Equal(ContextualActionKind.LaunchApp, fuzzyApp?.Kind);
        Assert.Equal("Chrome", fuzzyApp?.Value);

        // Turn 3: "Also I want see OpenAI SkyDive." -> records topic & searches YouTube
        var t3 = ctx.ResolveContextualAction("Also I want see OpenAI SkyDive.", "chrome", "YouTube - Google Chrome", IsApp, FuzzyApp);
        Assert.NotNull(t3);
        Assert.Equal(ContextualActionKind.SearchSite, t3!.Kind);
        Assert.Equal("OpenAI SkyDive", t3.Query);
        Assert.Equal("youtube", t3.Site!.Key);

        // Turn 4: "Search this one." -> resolves pronoun to OpenAI SkyDive
        var t4 = ctx.ResolveContextualAction("Search this one.", "chrome", "YouTube - Google Chrome", IsApp, FuzzyApp);
        Assert.NotNull(t4);
        Assert.Equal(ContextualActionKind.SearchSite, t4!.Kind);
        Assert.Equal("OpenAI SkyDive", t4.Query);

        // Turn 5: "Search about OpenAI SkyDrive." -> strips "about" and aligns SkyDrive -> SkyDive using context
        var t5 = ctx.ResolveContextualAction("Search about OpenAI SkyDrive.", "chrome", "YouTube - Google Chrome", IsApp, FuzzyApp);
        Assert.NotNull(t5);
        Assert.Equal(ContextualActionKind.SearchSite, t5!.Kind);
        Assert.Equal("OpenAI SkyDive", t5.Query);
        ctx.RecordSearch("youtube", t5.Query!, "chrome");

        // Turn 6: "Uh, check, uh, first one." -> opens non-sponsored result #1
        var t6 = ctx.ResolveContextualAction("Uh, check, uh, first one.", "chrome", "(2) about OpenAI SkyDrive - Yo", IsApp, FuzzyApp);
        Assert.NotNull(t6);
        Assert.Equal(ContextualActionKind.OpenResultOrdinal, t6!.Kind);
        Assert.Equal(1, t6.Ordinal);

        // Turn 7: "Open one video." -> opens non-sponsored result #1 instead of "app 'one video' not found"
        var t7 = ctx.ResolveContextualAction("Open one video.", "chrome", "(2) about OpenAI SkyDrive - Yo", IsApp, FuzzyApp);
        Assert.NotNull(t7);
        Assert.Equal(ContextualActionKind.OpenResultOrdinal, t7!.Kind);
        Assert.Equal(1, t7.Ordinal);

        // Ordinal #2 ("open the second one")
        var t8 = ctx.ResolveContextualAction("open the second one", "chrome", "(2) about OpenAI SkyDrive - Yo", IsApp, FuzzyApp);
        Assert.Equal(ContextualActionKind.OpenResultOrdinal, t8?.Kind);
        Assert.Equal(2, t8?.Ordinal);

        // Fuzzy title scoring matches "Skydive" even when ASR heard "SkyDrive", and skips Sponsored ads
        int skydiveScore = TargetClassifier.ScoreSearchResultTitle(
            "Introducing Skydive in ChatGPT: Use your computer at the speed of thought",
            "about OpenAI SkyDrive",
            "Hyperlink");
        int adScore = TargetClassifier.ScoreSearchResultTitle("Sponsored · Microsoft Copilot", "OpenAI SkyDrive", "Text");
        Assert.True(skydiveScore >= 18);
        Assert.Equal(0, adScore);

        // Context expires cleanly after TTL
        now = now.AddMinutes(11);
        Assert.Equal("", ctx.FormatHint());
        Assert.Null(ctx.LastSearchQuery);

        // "Open Calendar" must not be hijacked as a missing app or wrong site
        Assert.Null(ctx.ResolveContextualAction("Open Calendar", "explorer", "Downloads", IsApp, FuzzyApp));
    }

    [Fact]
    public void LiveYouTubeCardGrouping_ExcludesSidebarAndAdsAndMatchesAllUserVideoRequests()
    {
        // Exact coordinates & labels captured read-only from the user's live Chrome YouTube UIA tree.
        SearchCardNode[] nodes =
        [
            new("Home", "Hyperlink", 12, 155, 216, 195, 0),
            new("MrBeast. New content available.", "Hyperlink", 29, 449, 216, 489, 1),
            new("Midwest Safety. New content available.", "Hyperlink", 29, 491, 216, 531, 2),
            new("Web Dev Simplified", "Hyperlink", 29, 575, 216, 615, 3),
            new("Introducing Skydive in ChatGPT: Use your computer at the speed of thought 23 minutes", "Hyperlink", 963, 193, 1565, 220, 4),
            new("3.7M", "Text", 963, 221, 991, 236, 5),
            new("Streamed 8d ago", "Text", 1002, 221, 1094, 236, 6),
            new("Go to channel OpenAI", "Hyperlink", 963, 249, 996, 277, 7),
            new("OpenAI", "Hyperlink", 995, 253, 1035, 272, 8),
            new("Sam Altman, Ari Weinstein, Ryan Hileman, Luke Miles, Hanson Wang, and Tomer introduce and demo Skydive.", "Text", 963, 290, 1545, 305, 9),
            new("OpenAI introduces Skydive, a new feature allowing users to interact with their computer through natural language.", "Button", 1057, 337, 1654, 356, 10),
            new("Meet Skydive in ChatGPT 2 minutes, 20 seconds", "Hyperlink", 963, 489, 1165, 516, 11),
            new("2.2M", "Text", 963, 517, 991, 532, 12),
            new("OpenAI", "Hyperlink", 995, 550, 1035, 569, 13),
            new("You speak. Skydive does. Introducing Skydive in ChatGPT.", "Text", 963, 586, 1657, 601, 14),
            new("To those who serve: You belong at USAA.", "Hyperlink", 963, 788, 1293, 811, 15),
            new("USAA membership is open to all ranks, branches, Guard, Reserve & vets", "Hyperlink", 963, 818, 1343, 833, 16),
            new("Sponsored", "Text", 995, 847, 1054, 862, 17),
            new("Watch", "Hyperlink", 963, 878, 1141, 919, 18),
            new("Learn more", "Hyperlink", 1153, 878, 1331, 919, 19),
        ];

        var cards = TargetClassifier.BuildSearchResultCards(nodes, viewportLeft: 0, viewportTop: 0, viewportWidth: 1920);
        Assert.Equal(3, cards.Count);
        Assert.Equal(4, cards[0].Primary.SourceIndex);
        Assert.False(cards[0].IsSponsored);
        Assert.Contains("OpenAI", cards[0].MetadataText);
        Assert.Equal(11, cards[1].Primary.SourceIndex);
        Assert.False(cards[1].IsSponsored);
        Assert.Equal(15, cards[2].Primary.SourceIndex);
        Assert.True(cards[2].IsSponsored);

        var nonAds = cards.Where(c => !c.IsSponsored).ToList();
        Assert.Equal(2, nonAds.Count);

        // Verify all 4 utterances from startup.log (04:07:59 - 04:08:30) resolve and select the real video!
        var ctx = new SessionContext();
        ctx.RecordOpenSite("youtube", "chrome");

        var a1 = ctx.ResolveContextualAction("打开视频。", "chrome", "(2) about OpenAI SkyDrive - YouTube - Google Chrome");
        Assert.Equal(ContextualActionKind.OpenResultOrdinal, a1?.Kind);
        Assert.Equal(1, a1?.Ordinal);

        var a2 = ctx.ResolveContextualAction("打开由OpenAI发布的视频。", "chrome", "(2) about OpenAI SkyDrive - YouTube - Google Chrome");
        Assert.Equal(ContextualActionKind.OpenResultQuery, a2?.Kind);
        var best2 = nonAds.OrderByDescending(c => TargetClassifier.ScoreSearchResultCard(c, a2!.Query!)).First();
        Assert.Equal(4, best2.Primary.SourceIndex);
        Assert.True(TargetClassifier.ScoreSearchResultCard(best2, a2!.Query!) >= 14);
        Assert.Equal(0, TargetClassifier.ScoreSearchResultCard(cards[2], a2!.Query!)); // Ad strictly zero

        var a3 = ctx.ResolveContextualAction("打开OpenAI它刚发布的这个新产品的视频。", "chrome", "(2) about OpenAI SkyDrive - YouTube - Google Chrome");
        Assert.Equal(ContextualActionKind.OpenResultQuery, a3?.Kind);
        var best3 = nonAds.OrderByDescending(c => TargetClassifier.ScoreSearchResultCard(c, a3!.Query!)).First();
        Assert.Equal(4, best3.Primary.SourceIndex);

        // Non-command vocalizations are recognized as noise
        Assert.True(SessionContext.IsNoiseUtterance("Oh."));
        Assert.True(SessionContext.IsNoiseUtterance("嗯。"));
        Assert.False(SessionContext.IsNoiseUtterance("打开视频。"));
    }
}
