using BlinkDive;
using Xunit;

public sealed class NativeObservationLaneTests
{
    private static readonly TimeSpan Limit = TimeSpan.FromSeconds(5);

    [Fact]
    public async Task CancelledReadDoesNotAllowAnotherReadInTheSameAppUntilWorkerReturns()
    {
        var lane = new NativeObservationLane();
        using var cancel = new CancellationTokenSource();
        using var release = new ManualResetEventSlim();
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var abandoned = lane.ReadAsync(10, _ => { entered.SetResult(); release.Wait(Limit); return 1; }, Limit, cancel.Token);
        try
        {
            await entered.Task.WaitAsync(Limit);
            cancel.Cancel();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => abandoned);
            int sameCalls = 0;
            await Assert.ThrowsAsync<TimeoutException>(() =>
                lane.ReadAsync(10, _ => Interlocked.Increment(ref sameCalls), TimeSpan.FromMilliseconds(70), default));
            Assert.Equal(0, sameCalls);
            Assert.Equal(3, await lane.ReadAsync(11, _ => 3, Limit, default));
        }
        finally { release.Set(); }
        Assert.Equal(4, await lane.ReadAsync(10, _ => 4, Limit, default));
    }

    [Fact]
    public async Task NativeWorkerCeilingSurvivesMultipleAbandonedCalls()
    {
        var lane = new NativeObservationLane(2);
        using var release = new ManualResetEventSlim();
        using var cancel = new CancellationTokenSource();
        using var started = new CountdownEvent(2);
        int Block(CancellationToken _) { started.Signal(); release.Wait(Limit); return 0; }
        var first = lane.ReadAsync(1, Block, Limit, cancel.Token);
        var second = lane.ReadAsync(2, Block, Limit, cancel.Token);
        try
        {
            Assert.True(await Task.Run(() => started.Wait(Limit)));
            cancel.Cancel();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => first);
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => second);
            await Assert.ThrowsAsync<TimeoutException>(() =>
                lane.ReadAsync<int>(3, _ => throw new InvalidOperationException("third native worker launched"),
                                    TimeSpan.FromMilliseconds(80), default));
        }
        finally { release.Set(); }
        Assert.Equal(5, await lane.ReadAsync(3, _ => 5, Limit, default));
    }

    [Fact]
    public async Task ProviderFailureReleasesItsSlot()
    {
        var lane = new NativeObservationLane(1);
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            lane.ReadAsync<int>(10, _ => throw new InvalidOperationException(), Limit, default));
        Assert.Equal(7, await lane.ReadAsync(10, _ => 7, Limit, default));
    }
}
