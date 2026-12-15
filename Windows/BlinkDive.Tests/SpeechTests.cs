using Xunit;

namespace BlinkDive.Tests;

public class SpeechTests
{
    [Fact]
    public void PartialCorrectionRevokesTheEarlierTarget()
    {
        var turn = new SpeechTurn();
        Assert.Equal("Save", turn.Receive("Click Save")?.Text);
        Assert.Null(turn.Receive("Click Save, actually"));
        Assert.Null(turn.Receive("Open Save"));
        Assert.Equal("Print", turn.Receive("Click Save, actually click Print")?.Text);
        Assert.Null(turn.Receive("Click Save"));
        Assert.Equal("Save", turn.Receive("Click Save, actually Print, I mean Save")?.Text);
    }

    [Fact]
    public void QuestionsNeverTurnIntoClicksDuringRecognition()
    {
        var turn = new SpeechTurn();
        Assert.Null(turn.Receive("Ask"));
        Assert.Equal(Operation.Ask, turn.Receive("Ask how to click Save")?.Kind);
        Assert.Null(turn.Receive("Click Save"));
        Assert.Equal(Operation.Stop, turn.Receive("Stop")?.Kind);
    }

    [Fact]
    public void LiteralCommandsSurviveDictation()
    {
        Assert.Equal("actually stop", new SpeechTurn().Receive("Type actually stop")?.Text);
        Assert.Equal("Cancel", new SpeechTurn().Receive("Click Cancel")?.Text);
    }
}
