using BlinkDive;
using Xunit;

public sealed class ContinuousPcmQueueTests
{
    [Fact]
    public void OverflowDiscardsTheIncompleteUtteranceAndLatchesFailure()
    {
        var pcm = new ContinuousPcmQueue(2);
        Assert.True(pcm.Push([1, 2]));
        Assert.True(pcm.Push([3, 4]));
        Assert.False(pcm.Push([5, 6]));
        Assert.True(pcm.Failed);
        Assert.False(pcm.TryTake(out _));
        pcm.Clear();
        Assert.False(pcm.Push([7, 8]));
    }

    [Fact]
    public void ValidChunksStayOrderedAndMalformedPcmCannotBeResumed()
    {
        var pcm = new ContinuousPcmQueue(2);
        Assert.True(pcm.Push([1, 2]));
        Assert.True(pcm.Push([3, 4]));
        Assert.True(pcm.TryTake(out var first));
        Assert.Equal(new byte[] { 1, 2 }, first);
        Assert.True(pcm.TryTake(out var second));
        Assert.Equal(new byte[] { 3, 4 }, second);
        Assert.False(pcm.Push([1]));
        Assert.True(pcm.Failed);
    }
}
