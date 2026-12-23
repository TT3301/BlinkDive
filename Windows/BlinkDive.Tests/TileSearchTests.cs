using Xunit;

namespace BlinkDive.Tests;

public class TileSearchTests
{
    [Theory]
    [InlineData(0x1111, 0x22)]
    [InlineData(0x2211, 0x32)]
    [InlineData(0x1101, 0x12)]
    [InlineData(0x0211, 0x22)]
    [InlineData(0x1001, 0x02)]
    [InlineData(0x4321, 0x4321)]
    public void SlideMergesEachTileAtMostOnce(int input, int expected) =>
        Assert.Equal(expected, TileSearch.Slide(input));

    [Fact]
    public void InterruptedSearchDoesNotReturnAMove()
    {
        int[] grid = [1,2,3,4, 2,1,1,3, 2,0,1,0, 0,1,0,0];
        Assert.Throws<OperationCanceledException>(() => TileSearch.Choose(grid, null, new CancellationToken(true)));
    }

    [Fact]
    public void VerticalMovesUseColumns()
    {
        int[] grid = [1,2,3,4, 1,3,4,1, 2,1,3,2, 1,2,4,1];
        Assert.Equal("up", TileSearch.Choose(grid,"up",default));
        Assert.Equal("down", TileSearch.Choose(grid,"down",default));
        Assert.Contains(TileSearch.Choose(grid,null,default), new[] { "up", "down" });
    }

    [Fact]
    public void WaitForSpawnBeforeSendingNextKey()
    {
        var task = new TileBoard();
        int[] before = [1,1,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0];
        var next = new int[16];
        next[0] = 2;
        Assert.False(task.Advanced(before, "left", next));
        next[1] = 1;
        Assert.True(task.Advanced(before, "left", next));
        Assert.False(task.Advanced(before, "right", next));
        next[1] = 2;
        Assert.True(task.Advanced(before, "left", next));
        next[1] = 3;
        Assert.False(task.Advanced(before, "left", next));
    }

    [Fact]
    public void AdjacentYellowShadesAreResolvedFromVerifiedMerge()
    {
        var task = new TileBoard();
        int[] before = [8,8,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0];
        int[] next = [8,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,1];
        Assert.True(task.Advanced(before, "left", next));
        Assert.Equal(9, next[0]);
    }
}
