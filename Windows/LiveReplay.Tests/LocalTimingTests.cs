using BlinkDive;
using Xunit;

public sealed class LocalTimingTests
{
    [Fact]
    public void ReceiptHasOnlyAnonymousTurnFixedStageAndNumericTimestamp()
    {
        var round = new LocalTiming.Round();
        var a = round.Stamp(TimingStage.PreviewStart);
        var b = round.Stamp(TimingStage.InputSent);
        Assert.Equal(a.Turn, b.Turn);
        Assert.NotEqual(a.Turn, new LocalTiming.Round().Turn);
        Assert.True(b.Microseconds >= a.Microseconds && a.Microseconds >= 0);
        Assert.Matches("^[0-9a-f]{32}\tInputSent\t[0-9]+$", b.AsTsv());
    }
}
