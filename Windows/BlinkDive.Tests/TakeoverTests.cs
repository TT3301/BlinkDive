using Xunit;

namespace BlinkDive.Tests;

public class TakeoverTests
{
    [Theory]
    [InlineData(0, "Space")]
    [InlineData(1, "Pause")]
    [InlineData(2, "F8")]
    [InlineData(3, "F9")]
    [InlineData(4, "F6")]
    public void MoveHintOffersPauseFirstAndSeparateExit(int setting, string key)
    {
        foreach (int language in new[] { 1, 2, 3 })
        {
            var hint = PauseKeyConfig.ControllingHint(language, PauseKeyConfig.Parse(setting));
            Assert.Contains(key, hint);
            Assert.Contains("Esc", hint);
            Assert.True(hint.IndexOf(key, StringComparison.Ordinal) < hint.IndexOf("Esc", StringComparison.Ordinal));
            Assert.DoesNotContain("+", hint);
        }
    }

    [Fact]
    public void GuideNeverArmsOrPauses()
    {
        UserTakeover.Begin(isGuideMode: true);
        UserTakeover.BeginPause();
        Assert.Equal(ControlSessionState.Idle, UserTakeover.State);
        Assert.False(SystemCursorGuard.IsHidden);
    }

    [Fact]
    public async Task InterruptedSnapshotCannotStartRequest()
    {
        using var interval = UserTakeover.PlanningInterval(default);
        interval.Cancel();
        bool started = false;
        var reply = await UserTakeover.PlanAsync(interval, default, _ =>
        {
            started = true;
            return Task.FromResult("old");
        });
        Assert.False(started);
        Assert.Null(reply);
    }

    [Fact]
    public async Task LatePlannerResponseIsDiscardedEvenWhenProviderIgnoresCancellation()
    {
        using var interval = UserTakeover.PlanningInterval(default);
        Assert.Null(await UserTakeover.PlanAsync(interval, default, _ =>
        {
            interval.Cancel();
            return Task.FromResult("stale click");
        }));
    }

    [Fact]
    public async Task ExitCancelsRatherThanRetrying()
    {
        using var run = new CancellationTokenSource();
        using var interval = UserTakeover.PlanningInterval(run.Token);
        run.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            UserTakeover.PlanAsync(interval, run.Token, _ => Task.FromResult("old")));
    }

    [Fact]
    public void PauseLogRejectsSensitiveLabelsAndKeepsSingleVisibleChange()
    {
        var log = new PauseActivityLog();
        log.SeedInitialWindow("browser", "window 1", ["Settings"]);
        Assert.False(log.RecordWindowAndScreen("browser", "window 1", 0,
            ["Settings", "Password", "密碼", "验证码", "Secret", "API KEY", "person@example.com", "123456"]));
        Assert.True(log.RecordWindowAndScreen("browser", "window 1", 0, ["Settings", "Dark"]));
        Assert.True(log.RecordWindowAndScreen("browser", "window 2", 0, ["Settings", "Dark"]));
        var changes = log.ConsumeAll();
        Assert.Equal(2, changes.Length);
        Assert.Contains("Dark", changes[0]);
        Assert.Contains("window 2", changes[1]);
    }
}
