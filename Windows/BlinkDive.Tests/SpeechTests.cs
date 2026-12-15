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
    public void CorrectionsFollowTheLastExplicitVerb()
    {
        Assert.Equal(new Command(Operation.Find, "Export"),
            new SpeechTurn().Receive("Click Save actually find Print I mean Export"));
        Assert.Equal(new Command(Operation.Click, "Export"),
            new SpeechTurn().Receive("Find Save actually click Print I mean Export"));
        Assert.Null(new SpeechTurn().Receive("actually"));
    }

    [Fact]
    public void ARevisedQuestionCannotBecomeAnAction()
    {
        var turn = new SpeechTurn();
        Assert.Equal(new Command(Operation.Ask, "what happens then should I click Print"),
            turn.Receive("Click Save actually ask what happens then should I click Print"));
        Assert.Null(turn.Receive("Click Print"));
        Assert.Equal(new Command(Operation.Ask, "what happens"),
            new SpeechTurn().Receive("Click Save actually ask why I mean what happens"));
    }

    [Fact]
    public void LowConfidenceRequiresTranscriptReview()
    {
        Assert.True(SpeechTurn.RequiresReview(0.39f));
        Assert.True(SpeechTurn.RequiresReview(float.NaN));
        Assert.False(SpeechTurn.RequiresReview(0.4f));
        Assert.False(SpeechTurn.RequiresReview(1));
    }

    [Fact]
    public void OnlyTheLatestUnambiguousRejectedTargetCanBeSuggested()
    {
        Target calendar = new("Calendar", new(10, 10, 40, 20), "Button");
        var turn = new SpeechTurn();
        Assert.Equal("Open Calendar", turn.ReviewSuggestion("Open Calendar", "open calendar", [calendar]));
        const string qualified = "Click Calendar button";
        Assert.Equal(qualified, turn.ReviewSuggestion(qualified, qualified, [calendar]));
        Assert.Null(turn.ReviewSuggestion(qualified, qualified, [calendar with { Role = "Hyperlink" }]));
        Assert.Null(turn.ReviewSuggestion("Open Calendar", "Open Calculator", [calendar]));
        Assert.Null(turn.ReviewSuggestion("Open Calendar", "Open Calendar", []));
        Assert.Null(turn.ReviewSuggestion("Type Calendar", "Type Calendar", [calendar]));
        Assert.Throws<InvalidOperationException>(() =>
            turn.ReviewSuggestion("Open Calendar", "Open Calendar", [calendar, calendar]));
        turn.Receive("Click Calendar actually");
        Assert.Null(turn.ReviewSuggestion("Open Calendar", "Open Calendar", [calendar]));
        turn.Receive("Ask how to open Calendar");
        Assert.Null(turn.ReviewSuggestion("Click Calendar", "Click Calendar", [calendar]));
    }

    [Fact]
    public void CheckWeakWordsAndDistinctNumberSequencesEvenWithHighPhraseConfidence()
    {
        Assert.True(SpeechTurn.RequiresReview(.92f, [.04f, .87f], "Open Calendar", []));
        Assert.True(SpeechTurn.RequiresReview(.92f, [.93f, .30f], "Click Help", []));
        Assert.True(SpeechTurn.RequiresReview(.92f, [.9f], "Click Project 12", ["Click Project 1 2"]));
        Assert.False(SpeechTurn.RequiresReview(.92f, [.9f], "Click Project 12", ["click project 12."]));
    }

    [Fact]
    public void LiteralCommandsSurviveDictation()
    {
        Assert.Equal("I mean", new SpeechTurn().Receive("Type I mean")?.Text);
        Assert.Equal(Operation.Stop, new SpeechTurn().Receive("Cancel")?.Kind);
        Assert.Equal("actually stop", new SpeechTurn().Receive("Type actually stop")?.Text);
        Assert.Equal("Cancel", new SpeechTurn().Receive("Click Cancel")?.Text);
    }
}
