using System.Windows;
using Xunit;

namespace BlinkDive.Tests;

public class TileBoardTests
{
    [Theory]
    [InlineData("Keep playing until the game ends.", true)]
    [InlineData("Continue!", true)]
    [InlineData("Stop playing.", false)]
    [InlineData("Keep playing music.", false)]
    public void RecognizesOnlyContinuationOfCurrentGame(string speech, bool expected) =>
        Assert.Equal(expected, TileBoard.ContinuesPlay(speech));

    [Theory]
    [InlineData("Play 2048 in Google Chrome.", true)]
    [InlineData("Play 20-48 with the arrow keys.", true)]
    [InlineData("Play 2048 only once", false)]
    [InlineData("Display 2048", false)]
    [InlineData("Show how to play 2048", false)]
    public void ContinuousPlayRequiresAPlayRequest(string goal, bool expected) =>
        Assert.Equal(expected, TileBoard.Requested(goal));

    [Fact]
    public void FullBoardRequiresAnAdjacentPair()
    {
        int[] cells = [1,2,1,2, 2,1,2,1, 1,2,1,2, 2,1,2,1];
        Assert.Null(TileSearch.Choose(cells, null, default));
        cells[0] = 3;
        cells[1] = 3;
        Assert.Contains(TileSearch.Choose(cells, "down", default), new[] { "left", "right" });
    }

    [Fact]
    public void PrefersMergesAcrossGapsAndRejectsBlockedMoves()
    {
        int[] cells = [1,0,1,0, 0,0,0,0, 0,0,0,0, 0,0,0,0];
        Assert.NotEqual("up", TileSearch.Choose(cells, "up", default));
        Assert.Equal("down", TileSearch.Choose(cells, "down", default));
        Assert.Equal("right", TileSearch.Choose(cells, "right", default));
    }

    [Fact]
    public void MissingOrObscuredGridDoesNotAuthorizeKeys()
    {
        byte[] pixels = new byte[410 * 410 * 4];
        var frame = new Vision.Frame(new Rect(0,0,410,410), pixels);
        Assert.Null(TileBoard.Read(frame));
        for (int y = 0; y < 410; y++)
        for (int x = 0; x < 410; x++)
        {
            int i = (410 * y + x) * 4;
            bool grid = x % 100 < 10 || y % 100 < 10;
            bool tile = y < 100 && x < 200;
            pixels[i] = (byte)(grid ? 121 : tile ? 216 : 151);
            pixels[i+1] = (byte)(grid ? 137 : tile ? 227 : 172);
            pixels[i+2] = (byte)(grid ? 153 : tile ? 235 : 185);
        }
        Assert.Equal(2, TileBoard.Read(frame)!.Count(v => v != 0));
        // Sampled from the 4,208 score frame. The 512 brightens the rim
        // and darkens the blue channel in the divider immediately below.
        void Sample(int x, int y, byte r, byte g, byte b)
        {
            int offset = 4 * (410 * y + x);
            pixels[offset] = b;
            pixels[offset + 1] = g;
            pixels[offset + 2] = r;
        }
        Sample(25, 25, 238, 213, 90);
        Sample(25, 74, 239, 201, 68);
        Sample(5, 74, 166, 149, 116);
        Sample(25, 105, 152, 135, 112);
        Assert.Equal(9, TileBoard.Read(frame)![0]);
        var task = new TileBoard();
        Sample(25, 74, 241, 197, 55);
        Assert.Null(task.Completion(TileBoard.Read(frame)!));
        // Winning frame has a brighter outer rim and may have no new tile.
        Sample(25, 5, 179, 156, 98);
        Sample(25, 305, 141, 127, 111);
        Sample(25, 74, 245, 185, 28);
        Assert.Equal("You won! Reached 2048.", task.Completion(TileBoard.Read(frame)!));
        Array.Clear(pixels, 4 * 410 * 150, 4 * 410 * 180);
        Assert.Null(TileBoard.Read(frame));
    }
}
