using BlinkDive;
using Xunit;

public sealed class TransitionCadenceTests
{
    [Theory]
    [InlineData(0, 0, 4_000, 50)]
    [InlineData(100, 120, 4_000, 30)]
    [InlineData(100, 151, 4_000, 0)]
    [InlineData(100, 220, 4_000, 0)]
    [InlineData(3_990, 3_992, 4_000, 8)]
    [InlineData(3_990, 4_001, 4_000, 0)]
    public void SlowObservationDoesNotAddAnotherFixedSleep(int start, int now, int deadline, int expected) =>
        Assert.Equal(Ms(expected), TransitionCadence.WaitAfter(Ms(start), Ms(now), Ms(deadline)));

    private static TimeSpan Ms(int value) => TimeSpan.FromMilliseconds(value);
}
